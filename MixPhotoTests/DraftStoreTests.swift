import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import MixPhoto

final class DraftStoreTests: XCTestCase {
    func testRoundTripPreservesMixedLayersAndCopiesEachSourceOncePerSession() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("drafts", isDirectory: true)
        let store = DraftStore(root: root)
        let reused = try fixture(in: directory, name: "reused", orientation: 6, includeMetadata: true)
        let importOnly = try fixture(in: directory, name: "unused", red: 0.1)
        let floatingOnly = try fixture(in: directory, name: "floating", red: 0.3)
        let sources = [reused, importOnly, floatingOnly]
        let sourceBytes = try sources.map { try Data(contentsOf: $0.url) }
        XCTAssertEqual(reused.pixelSize, CGSize(width: 16, height: 24))
        XCTAssertEqual(reused.captureDate, "2024:08:12 15:23:16")
        XCTAssertNotNil(reused.gps)

        var mask = CollageCell(rect: CGRect(x: -0.12, y: 0.12, width: 0.92, height: 0.7),
                               shape: MaskShape(kind: .polygon, points: [[0.5, 0], [1, 0.5], [0.5, 1], [0, 0.5]]),
                               photo: reused,
                               transform: PhotoTransform(angle: 0.55, zoom: 1.5, offset: CGSize(width: 0.1, height: -0.23), fit: .cover))
        mask.angle = -0.2
        mask.border = MaskBorder(width: 5.5, color: CanvasColor(red: 0.1, green: 0.6, blue: 0.3))
        let emptyMask = CollageCell(rect: CGRect(x: 0.7, y: 0.25, width: 0.3, height: 0.4), shape: .ellipse)
        var text = CollageTextLayer()
        text.text = "草稿\n第二行"
        text.style = .serif
        text.isBold = true
        text.center = CGPoint(x: 0.25, y: 0.87)
        text.fontSize = 29.5
        text.color = CanvasColor(red: 0.2, green: 0.3, blue: 0.8)
        text.angle = -0.35
        text.scale = 1.25
        var floating = CollageImageLayer(photo: floatingOnly, size: CGSize(width: 271.4, height: 181.2))
        floating.center = CGPoint(x: -0.05, y: 0.4)
        floating.angle = 1.1
        let floatingReused = CollageImageLayer(photo: reused, size: CGSize(width: 97, height: 145.5))
        var draft = CollageDraft(title: "混合图层草稿", canvasSize: CGSize(width: 853.25, height: 620),
                                 cells: [mask, emptyMask], photos: [importOnly, reused], targetCount: 4)
        draft.gap = 7.5
        draft.background = CanvasBackground(color: CanvasColor(red: 0.7, green: 0.2, blue: 0.4), photo: reused,
                                            transform: PhotoTransform(angle: 0.17, zoom: 0.82, offset: CGSize(width: -0.3, height: 0.6)))
        draft.textLayers = [text]
        draft.imageLayers = [floating, floatingReused]
        draft.layerOrder = [floatingReused.id, text.id, mask.id, floating.id, emptyMask.id]

        try await store.save(draft)
        XCTAssertEqual(try assetFiles(root: root, id: draft.id).count, sources.count)
        for photo in sources { try FileManager.default.removeItem(at: photo.url) }

        let reopenedStore = DraftStore(root: root)
        let summaries = try await reopenedStore.list()
        XCTAssertEqual(summaries.map(\.id), [draft.id])
        XCTAssertEqual(summaries.map(\.title), [draft.title])
        let firstSession: Set<URL>
        do {
            let saved = try await reopenedStore.load(draft.id)
            defer { removeSessionSources(saved) }
            XCTAssertEqual(saved.id, draft.id)
            XCTAssertEqual(saved.title, draft.title)
            XCTAssertEqual(saved.canvasSize, draft.canvasSize)
            XCTAssertEqual(saved.targetCount, draft.targetCount)
            XCTAssertEqual(saved.gap, draft.gap)
            XCTAssertEqual(saved.layerOrder, draft.layerOrder)
            XCTAssertEqual(saved.orderedLayerIDs, draft.layerOrder)
            XCTAssertEqual(saved.photos.map(\.id), draft.photos.map(\.id))
            XCTAssertEqual(saved.textLayers, draft.textLayers)
            XCTAssertEqual(saved.cells.map(\.id), draft.cells.map(\.id))
            for (actual, expected) in zip(saved.cells, draft.cells) {
                XCTAssertEqual(actual.rect, expected.rect)
                XCTAssertEqual(actual.shape, expected.shape)
                XCTAssertEqual(actual.photo?.id, expected.photo?.id)
                XCTAssertEqual(actual.transform, expected.transform)
                XCTAssertEqual(actual.angle, expected.angle)
                XCTAssertEqual(actual.border.width, expected.border.width)
                XCTAssertEqual(actual.border.color, expected.border.color)
            }
            XCTAssertEqual(saved.imageLayers.map(\.id), draft.imageLayers.map(\.id))
            for (actual, expected) in zip(saved.imageLayers, draft.imageLayers) {
                XCTAssertEqual(actual.photo.id, expected.photo.id)
                XCTAssertEqual(actual.center, expected.center)
                XCTAssertEqual(actual.size, expected.size)
                XCTAssertEqual(actual.angle, expected.angle)
            }
            XCTAssertEqual(saved.background.color, draft.background.color)
            XCTAssertEqual(saved.background.transform, draft.background.transform)
            XCTAssertEqual(saved.background.photo?.id, reused.id)
            let restoredReused = try XCTUnwrap(saved.background.photo)
            XCTAssertEqual(restoredReused.url, saved.cells[0].photo?.url)
            XCTAssertEqual(restoredReused.url, saved.imageLayers[1].photo.url)
            XCTAssertEqual(restoredReused.url, saved.photos[1].url)
            for (expected, bytes) in zip(sources, sourceBytes) {
                let actual = try XCTUnwrap(saved.metadataPhotos.first { $0.id == expected.id })
                XCTAssertNotEqual(actual.url, expected.url)
                XCTAssertEqual(actual.assetIdentifier, expected.assetIdentifier)
                XCTAssertEqual(actual.pixelSize, expected.pixelSize)
                XCTAssertEqual(actual.captureDate, expected.captureDate)
                XCTAssertEqual(actual.gps as? [String: AnyHashable], expected.gps as? [String: AnyHashable])
                XCTAssertEqual(try Data(contentsOf: actual.url), bytes)
            }
            firstSession = Set(saved.metadataPhotos.map(\.url))
            XCTAssertEqual(firstSession.count, sources.count)
        }

        let second = try await reopenedStore.load(draft.id)
        defer { removeSessionSources(second) }
        XCTAssertTrue(firstSession.isDisjoint(with: second.metadataPhotos.map(\.url)))
        try await reopenedStore.delete(draft.id)
        let afterDelete = try await reopenedStore.list()
        XCTAssertTrue(afterDelete.isEmpty)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(second.background.photo).url), sourceBytes[0])
    }

    func testFailedUpdateLeavesPriorManifestAndAssetsUntouched() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("drafts", isDirectory: true)
        let store = DraftStore(root: root)
        let original = try fixture(in: directory, name: "original")
        let replacement = try fixture(in: directory, name: "replacement", red: 0.1)
        let missing = try fixture(in: directory, name: "missing")
        var draft = CollageDraft(title: "已保存", canvasSize: CGSize(width: 360, height: 600),
                                 cells: [CollageCell(rect: CGRect(x: 0, y: 0, width: 1, height: 1), photo: original)],
                                 photos: [original], targetCount: 2)
        try await store.save(draft)
        let before = try await store.list()
        let beforeAssets = try assetFiles(root: root, id: draft.id)
        XCTAssertEqual(beforeAssets.count, 1)

        draft.title = "未能保存"
        draft.photos = [replacement, missing]
        draft.cells[0].photo = replacement
        try FileManager.default.removeItem(at: missing.url)
        do {
            try await store.save(draft)
            XCTFail("Saving without a source must fail")
        } catch {
            XCTAssertTrue(error is MixError)
        }

        let reopened = DraftStore(root: root)
        let after = try await reopened.list()
        XCTAssertEqual(after.map(\.id), [draft.id])
        XCTAssertEqual(after.map(\.title), before.map(\.title))
        XCTAssertEqual(after.map(\.updatedAt), before.map(\.updatedAt))
        XCTAssertEqual(try assetFiles(root: root, id: draft.id), beforeAssets)
        let stillSaved = try await reopened.load(draft.id)
        defer { removeSessionSources(stillSaved) }
        XCTAssertEqual(stillSaved.photos.map(\.id), [original.id])
        XCTAssertEqual(stillSaved.cells[0].photo?.id, original.id)
        let originalData = try Data(contentsOf: original.url)
        XCTAssertEqual(try Data(contentsOf: stillSaved.photos[0].url), originalData)

        draft.title = "更新成功"
        draft.photos = [replacement]
        try await reopened.save(draft)
        let updated = try await reopened.list()
        XCTAssertEqual(updated.map(\.id), [draft.id])
        XCTAssertEqual(updated.map(\.title), [draft.title])
        let updatedAssets = try assetFiles(root: root, id: draft.id)
        XCTAssertEqual(updatedAssets.count, 1)
        XCTAssertTrue(updatedAssets.isDisjoint(with: beforeAssets))
        draft.gap = 4
        try await reopened.save(draft)
        XCTAssertEqual(try assetFiles(root: root, id: draft.id), updatedAssets)
        XCTAssertEqual(try Data(contentsOf: stillSaved.photos[0].url), originalData)
    }

    func testMissingSavedSourceReportsOpeningErrorWithoutHidingDraft() async throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("drafts", isDirectory: true)
        let store = DraftStore(root: root)
        let photo = try fixture(in: directory, name: "source")
        let draft = CollageDraft(title: "缺失图片", canvasSize: CGSize(width: 64, height: 64),
                                 cells: [], photos: [photo], targetCount: 2)
        try await store.save(draft)
        let savedFile = try XCTUnwrap(assetFiles(root: root, id: draft.id).first)
        try FileManager.default.removeItem(at: savedFile)
        let summaries = try await store.list()
        XCTAssertEqual(summaries.map(\.id), [draft.id])
        do {
            let unexpected = try await store.load(draft.id)
            removeSessionSources(unexpected)
            XCTFail("An incomplete draft must not open")
        } catch {
            XCTAssertEqual(error.localizedDescription, "这份草稿的图片文件已丢失或无法读取。")
        }
        try await store.delete(draft.id)
        let afterDelete = try await store.list()
        XCTAssertTrue(afterDelete.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: photo.url.path))
    }

    private func testDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func fixture(in directory: URL, name: String, red: CGFloat = 0.7, orientation: Int = 1,
                         includeMetadata: Bool = false) throws -> PhotoInput {
        let context = try XCTUnwrap(CGContext(data: nil, width: 24, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: red, green: 0.2, blue: 0.3, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 24, height: 16))
        let image = try XCTUnwrap(context.makeImage())
        let url = directory.appendingPathComponent("\(name).jpg")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        var properties: [CFString: Any] = [kCGImagePropertyOrientation: orientation]
        if includeMetadata {
            properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: "2024:08:12 15:23:16"]
            properties[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 10.0, kCGImagePropertyGPSLatitudeRef: "N",
                                                          kCGImagePropertyGPSLongitude: 22.0, kCGImagePropertyGPSLongitudeRef: "E"]
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return try PhotoLoader.load(url: url, assetIdentifier: includeMetadata ? "fixture/\(name)" : nil)
    }

    private func assetFiles(root: URL, id: UUID) throws -> Set<URL> {
        let directory = root.appendingPathComponent(id.uuidString, isDirectory: true).appendingPathComponent("assets", isDirectory: true)
        return Set(try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil))
    }

    private func removeSessionSources(_ draft: CollageDraft) {
        for url in Set((draft.metadataPhotos + draft.usedPhotos).map(\.url)) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
