import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import ImageIO

enum PhotoLoader {
    static func thumbnail(url: URL, maxPixel: Int) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw MixError("无法解码这张图片，请选择另一张。") }
        return image
    }

    static func load(url: URL, assetIdentifier: String?) throws -> PhotoInput {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let width = properties[kCGImagePropertyPixelWidth as String] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight as String] as? NSNumber,
              width.doubleValue > 0, height.doubleValue > 0 else { throw MixError("无法读取图片尺寸。") }
        let orientation = (properties[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1
        let rotated = (5...8).contains(orientation)
        let size = CGSize(width: rotated ? height.doubleValue : width.doubleValue,
                          height: rotated ? width.doubleValue : height.doubleValue)
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let rawGPS = properties[kCGImagePropertyGPSDictionary as String] as? [String: Any]
        var gps: [String: Any]?
        if let rawGPS,
           let latitude = rawGPS[kCGImagePropertyGPSLatitude as String] as? NSNumber,
           let longitude = rawGPS[kCGImagePropertyGPSLongitude as String] as? NSNumber,
           let latRef = rawGPS[kCGImagePropertyGPSLatitudeRef as String] as? String,
           let lonRef = rawGPS[kCGImagePropertyGPSLongitudeRef as String] as? String,
           latitude.doubleValue.isFinite, longitude.doubleValue.isFinite,
           (0...90).contains(latitude.doubleValue), (0...180).contains(longitude.doubleValue),
           ["N", "S"].contains(latRef), ["E", "W"].contains(lonRef) {
            gps = [kCGImagePropertyGPSLatitude as String: latitude,
                   kCGImagePropertyGPSLongitude as String: longitude,
                   kCGImagePropertyGPSLatitudeRef as String: latRef,
                   kCGImagePropertyGPSLongitudeRef as String: lonRef]
        }
        return PhotoInput(id: UUID(), url: url, assetIdentifier: assetIdentifier, pixelSize: size,
                          thumbnail: UIImage(cgImage: try thumbnail(url: url, maxPixel: 1200)),
                          captureDate: exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String, gps: gps)
    }
}

struct PhotoPicker: UIViewControllerRepresentable {
    let count: Int
    let completion: ([PhotoInput]) -> Void
    let failure: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .images
        configuration.selectionLimit = count
        configuration.selection = .ordered
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: PhotoPicker
        private var task: Task<Void, Never>?
        private var progress: Progress?
        private var observation: NSKeyValueObservation?
        init(parent: PhotoPicker) { self.parent = parent }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard !results.isEmpty else { parent.dismiss(); return }
            guard results.count == parent.count else {
                parent.dismiss()
                parent.failure("这个模板需要恰好 \(parent.count) 张图片，请重新选择。")
                return
            }
            let alert = UIAlertController(title: "正在读取所选图片", message: "iCloud 图片可能需要下载。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { [weak self] _ in
                self?.task?.cancel()
                self?.progress?.cancel()
            })
            picker.present(alert, animated: true)
            task = Task { @MainActor in
                var files: [URL] = []
                do {
                    var photos: [PhotoInput] = []
                    for (index, result) in results.enumerated() {
                        try Task.checkCancellation()
                        alert.message = "正在读取第 \(index + 1) / \(results.count) 张…"
                        let url = try await copyFile(provider: result.itemProvider, alert: alert, index: index, total: results.count)
                        files.append(url)
                        let photo = try await Task.detached(priority: .userInitiated) {
                            try PhotoLoader.load(url: url, assetIdentifier: result.assetIdentifier)
                        }.value
                        photos.append(photo)
                    }
                    try Task.checkCancellation()
                    alert.dismiss(animated: false)
                    parent.dismiss()
                    parent.completion(photos)
                } catch {
                    files.forEach { try? FileManager.default.removeItem(at: $0) }
                    alert.dismiss(animated: false)
                    parent.dismiss()
                    if !Task.isCancelled { parent.failure(error.localizedDescription) }
                }
                observation = nil
                progress = nil
            }
        }

        @MainActor
        private func copyFile(provider: NSItemProvider, alert: UIAlertController, index: Int, total: Int) async throws -> URL {
            guard let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) else {
                throw MixError("所选内容未提供可读取的静态图片。")
            }
            return try await withCheckedThrowingContinuation { continuation in
                progress = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                    do {
                        if let error { throw error }
                        guard let url else { throw MixError("图片下载失败，请检查网络后重试。") }
                        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MixPhotoSources", isDirectory: true)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        let copy = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(url.pathExtension)
                        // NSItemProvider's URL expires when this callback returns.
                        try FileManager.default.copyItem(at: url, to: copy)
                        continuation.resume(returning: copy)
                    } catch { continuation.resume(throwing: error) }
                }
                observation = progress?.observe(\.fractionCompleted, options: [.new]) { progress, _ in
                    let percent = Int(progress.fractionCompleted * 100)
                    Task { @MainActor in alert.message = "第 \(index + 1) / \(total) 张：\(percent)%\n正在读取或从 iCloud 下载…" }
                }
            }
        }
    }
}
