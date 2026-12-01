import Photos

enum PhotosService {
    static func save(url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw MixError("没有添加照片的权限。请在系统设置中允许 MixPhoto 添加照片，然后重试。")
        }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, fileURL: url, options: nil)
        }
    }

    static func candidateIdentifiers(_ identifiers: [String?], accessible: Set<String>) -> [String] {
        var seen = Set<String>()
        return identifiers.compactMap { $0 }.filter { !$0.isEmpty && accessible.contains($0) && seen.insert($0).inserted }
    }

    static func deletionCandidates(photos: [PhotoInput]) async throws -> [PHAsset] {
        let ids = Array(Set(photos.compactMap(\.assetIdentifier)))
        guard !ids.isEmpty else { throw MixError("系统未提供这些原图的照片标识，无法安全删除。请在照片 App 中手动处理。") }
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            throw MixError("未获得读取和删除权限。成品已保存，原图保持不变。您可以在照片 App 中手动删除。")
        }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var assets: [String: PHAsset] = [:]
        fetched.enumerateObjects { asset, _, _ in assets[asset.localIdentifier] = asset }
        let selected = candidateIdentifiers(photos.map(\.assetIdentifier), accessible: Set(assets.keys))
        let result = selected.compactMap { assets[$0] }
        guard !result.isEmpty else { throw MixError("本次原图不在获准访问范围中。成品已保存；请在系统照片中删除原图，或调整有限访问范围。") }
        return result
    }

    static func delete(assets: [PHAsset]) async throws {
        guard !assets.isEmpty else { return }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(assets as NSArray)
        }
    }
}
