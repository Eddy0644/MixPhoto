import Foundation
import CoreGraphics

struct DraftSummary: Codable, Identifiable {
    let id: UUID
    let title: String
    let updatedAt: Date
}

actor DraftStore {
    static let shared = DraftStore(root: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MixPhoto", isDirectory: true)
        .appendingPathComponent("drafts", isDirectory: true))

    private let root: URL
    private let files = FileManager.default

    init(root: URL) { self.root = root }

    func save(_ draft: CollageDraft) async throws {
        try Task.checkCancellation()
        let directory = draftDirectory(draft.id)
        let assetsDirectory = assetsURL(in: directory)
        let previous = try readManifest(draft.id)
        let savedAssets = try assetIndex(previous?.assets ?? [])
        var newFiles: [URL] = []
        var committed = false
        defer {
            if !committed {
                if previous == nil {
                    try? files.removeItem(at: directory)
                } else {
                    for url in newFiles { try? files.removeItem(at: url) }
                }
            }
        }

        try files.createDirectory(at: assetsDirectory, withIntermediateDirectories: true)
        var assets: [Asset] = []
        var seen = Set<UUID>()
        func savePhoto(_ photo: PhotoInput) throws {
            guard seen.insert(photo.id).inserted else { return }
            try Task.checkCancellation()
            if let saved = savedAssets[photo.id], isRegularFile(saved.url(in: assetsDirectory)) {
                assets.append(Asset(id: photo.id, fileID: saved.fileID, assetIdentifier: photo.assetIdentifier))
            } else {
                guard isRegularFile(photo.url) else { throw MixError("草稿的原始图片文件已丢失或无法读取。") }
                // New paths are staging files until the manifest commits. Existing assets
                // stay immutable, so an auto-save need not copy unchanged originals.
                let asset = Asset(id: photo.id, fileID: UUID(), assetIdentifier: photo.assetIdentifier)
                let destination = asset.url(in: assetsDirectory)
                newFiles.append(destination)
                try files.copyItem(at: photo.url, to: destination)
                assets.append(asset)
            }
        }

        for photo in draft.photos { try savePhoto(photo) }
        for cell in draft.cells { if let photo = cell.photo { try savePhoto(photo) } }
        for layer in draft.imageLayers { try savePhoto(layer.photo) }
        if let photo = draft.background.photo { try savePhoto(photo) }

        let manifest = Manifest(version: 1, summary: DraftSummary(id: draft.id, title: draft.title, updatedAt: Date()),
                                assets: assets, content: StoredDraft(draft))
        let data = try JSONEncoder().encode(manifest)
        try Task.checkCancellation()
        try data.write(to: manifestURL(in: directory), options: .atomic)
        committed = true

        // This also collects unreferenced files left by an interrupted earlier transaction.
        let retained = Set(assets.lazy.map(\.fileID))
        if let names = try? files.contentsOfDirectory(atPath: assetsDirectory.path) {
            for name in names {
                if let fileID = UUID(uuidString: name), !retained.contains(fileID) {
                    try? files.removeItem(at: assetsDirectory.appendingPathComponent(name))
                }
            }
        }
    }

    func load(_ id: UUID) async throws -> CollageDraft {
        try Task.checkCancellation()
        guard let manifest = try readManifest(id) else { throw MixError("这份草稿不存在或已删除。") }
        let assetsDirectory = assetsURL(in: draftDirectory(id))
        let temporaryDirectory = files.temporaryDirectory.appendingPathComponent("MixPhotoSources", isDirectory: true)
        var restoredPhotos: [UUID: PhotoInput] = [:]
        var seenFiles = Set<UUID>()
        var temporaryFiles: [URL] = []
        var restored = false
        defer {
            if !restored {
                for url in temporaryFiles { try? files.removeItem(at: url) }
            }
        }
        if !manifest.assets.isEmpty {
            try files.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        }
        for asset in manifest.assets {
            try Task.checkCancellation()
            guard restoredPhotos[asset.id] == nil, seenFiles.insert(asset.fileID).inserted else {
                throw MixError("草稿内的图片标识重复。")
            }
            let source = asset.url(in: assetsDirectory)
            guard isRegularFile(source) else { throw MixError("这份草稿的图片文件已丢失或无法读取。") }
            let copy = temporaryDirectory.appendingPathComponent(UUID().uuidString)
            temporaryFiles.append(copy)
            try files.copyItem(at: source, to: copy)
            let decoded = try PhotoLoader.load(url: copy, assetIdentifier: asset.assetIdentifier)
            restoredPhotos[asset.id] = PhotoInput(id: asset.id, url: copy, assetIdentifier: decoded.assetIdentifier,
                                                  pixelSize: decoded.pixelSize, thumbnail: decoded.thumbnail,
                                                  captureDate: decoded.captureDate, gps: decoded.gps)
        }
        let draft = try manifest.content.restore(summary: manifest.summary, photos: restoredPhotos)
        try Task.checkCancellation()
        restored = true // The editor now owns these copies, never the persistent originals.
        return draft
    }

    func list() throws -> [DraftSummary] {
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let decoder = JSONDecoder()
        var summaries: [DraftSummary] = []
        for directory in try files.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) {
            guard let id = UUID(uuidString: directory.lastPathComponent), id.uuidString == directory.lastPathComponent else { continue }
            let values = try directory.resourceValues(forKeys: keys)
            guard values.isDirectory == true, values.isSymbolicLink != true,
                  let data = try manifestData(in: directory) else { continue }
            let summary = try decoder.decode(Header.self, from: data).summary
            guard summary.id == id else { throw MixError("草稿标识与文件不匹配。") }
            summaries.append(summary)
        }
        summaries.sort {
            $0.updatedAt == $1.updatedAt ? $0.id.uuidString < $1.id.uuidString : $0.updatedAt > $1.updatedAt
        }
        return summaries
    }

    func delete(_ id: UUID) throws {
        // Rename first; an interruption during removal cannot leave a partially visible draft.
        let discarded = root.appendingPathComponent(".deleted-\(UUID().uuidString)", isDirectory: true)
        try files.moveItem(at: draftDirectory(id), to: discarded)
        try? files.removeItem(at: discarded)
    }

    private func draftDirectory(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    private func assetsURL(in directory: URL) -> URL { directory.appendingPathComponent("assets", isDirectory: true) }
    private func manifestURL(in directory: URL) -> URL { directory.appendingPathComponent("manifest.json") }

    private func isRegularFile(_ url: URL) -> Bool {
        guard url.isFileURL,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    private func manifestData(in directory: URL) throws -> Data? {
        do {
            return try Data(contentsOf: manifestURL(in: directory))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    private func readManifest(_ id: UUID) throws -> Manifest? {
        guard let data = try manifestData(in: draftDirectory(id)) else { return nil }
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        guard manifest.version == 1 else { throw MixError("当前版本无法打开这份草稿。") }
        guard manifest.summary.id == id else { throw MixError("草稿标识与文件不匹配。") }
        return manifest
    }

    private func assetIndex(_ assets: [Asset]) throws -> [UUID: Asset] {
        var photos: [UUID: Asset] = [:]
        var files = Set<UUID>()
        for asset in assets {
            guard photos.updateValue(asset, forKey: asset.id) == nil, files.insert(asset.fileID).inserted else {
                throw MixError("草稿内的图片标识重复。")
            }
        }
        return photos
    }

    private struct Header: Decodable {
        let summary: DraftSummary
    }

    private struct Manifest: Codable {
        let version: Int
        let summary: DraftSummary
        let assets: [Asset]
        let content: StoredDraft
    }

    private struct Asset: Codable {
        let id: UUID
        let fileID: UUID
        let assetIdentifier: String?

        func url(in directory: URL) -> URL { directory.appendingPathComponent(fileID.uuidString) }
    }

    private struct StoredCell: Codable {
        let id: UUID
        let rect: CGRect
        let shape: MaskShape
        let photoID: UUID?
        let transform: PhotoTransform
        let angle: Double
        let border: MaskBorder

        init(_ cell: CollageCell) {
            id = cell.id
            rect = cell.rect
            shape = cell.shape
            photoID = cell.photo?.id
            transform = cell.transform
            angle = cell.angle
            border = cell.border
        }
    }

    private struct StoredImage: Codable {
        let id: UUID
        let photoID: UUID
        let center: CGPoint
        let size: CGSize
        let angle: Double

        init(_ layer: CollageImageLayer) {
            id = layer.id
            photoID = layer.photo.id
            center = layer.center
            size = layer.size
            angle = layer.angle
        }
    }

    private struct StoredDraft: Codable {
        let canvasSize: CGSize
        let cells: [StoredCell]
        let photoIDs: [UUID]
        let targetCount: Int
        let gap: CGFloat
        let backgroundColor: CanvasColor
        let backgroundPhotoID: UUID?
        let backgroundTransform: PhotoTransform
        let textLayers: [CollageTextLayer]
        let imageLayers: [StoredImage]
        let layerOrder: [UUID]

        init(_ draft: CollageDraft) {
            canvasSize = draft.canvasSize
            cells = draft.cells.map(StoredCell.init)
            photoIDs = draft.photos.map(\.id)
            targetCount = draft.targetCount
            gap = draft.gap
            backgroundColor = draft.background.color
            backgroundPhotoID = draft.background.photo?.id
            backgroundTransform = draft.background.transform
            textLayers = draft.textLayers
            imageLayers = draft.imageLayers.map(StoredImage.init)
            layerOrder = draft.layerOrder
        }

        func restore(summary: DraftSummary, photos: [UUID: PhotoInput]) throws -> CollageDraft {
            func photo(_ id: UUID) throws -> PhotoInput {
                guard let value = photos[id] else { throw MixError("草稿引用的图片不存在。") }
                return value
            }
            let restoredCells = try cells.map { entry in
                var cell = CollageCell(rect: entry.rect, shape: entry.shape, photo: try entry.photoID.map(photo),
                                       transform: entry.transform)
                cell.id = entry.id
                cell.angle = entry.angle
                cell.border = entry.border
                return cell
            }
            var draft = CollageDraft(title: summary.title, canvasSize: canvasSize, cells: restoredCells,
                                     photos: try photoIDs.map(photo), targetCount: targetCount)
            draft.id = summary.id
            draft.gap = gap
            draft.background = CanvasBackground(color: backgroundColor, photo: try backgroundPhotoID.map(photo),
                                                transform: backgroundTransform)
            draft.textLayers = textLayers
            draft.imageLayers = try imageLayers.map { entry in
                var layer = CollageImageLayer(photo: try photo(entry.photoID), size: entry.size)
                layer.id = entry.id
                layer.center = entry.center
                layer.angle = entry.angle
                return layer
            }
            draft.layerOrder = layerOrder
            return draft
        }
    }
}
