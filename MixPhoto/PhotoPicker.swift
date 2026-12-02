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
    let onFinish: ([PHPickerResult]) -> Void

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
    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {
        context.coordinator.parent = self
    }

    static func dismantleUIViewController(_ uiViewController: PHPickerViewController, coordinator: Coordinator) {
        coordinator.hasFinished = true
    }

    @MainActor
    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        var parent: PhotoPicker
        var hasFinished = false
        init(parent: PhotoPicker) { self.parent = parent }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard !hasFinished else { return }
            hasFinished = true
            // Only the SwiftUI sheet owner dismisses this system-owned controller.
            parent.onFinish(results)
        }
    }
}

@MainActor
final class PhotoSelectionLoader: ObservableObject {
    @Published private(set) var isLoading = false
    @Published private(set) var message = ""
    private var task: Task<Void, Never>?
    private var progress: Progress?
    private var observation: NSKeyValueObservation?
    private var ownedFiles = Set<URL>()

    // Called only after PHPicker's sheet has finished dismissing.
    func load(_ results: [PHPickerResult], count: Int, completion: @escaping (Result<[PhotoInput], Error>) -> Void) {
        cancel()
        guard results.count == count else {
            completion(.failure(MixError("这个模板需要恰好 \(count) 张图片，请重新选择。")))
            return
        }
        isLoading = true
        task = Task { @MainActor in
            do {
                var photos: [PhotoInput] = []
                for (index, result) in results.enumerated() {
                    try Task.checkCancellation()
                    message = "正在读取第 \(index + 1) / \(results.count) 张…\niCloud 图片可能需要下载。"
                    let url = try await copyFile(provider: result.itemProvider, index: index, total: results.count)
                    // A provider can finish after cancellation or a new selection has started.
                    guard !Task.isCancelled else {
                        try? FileManager.default.removeItem(at: url)
                        throw CancellationError()
                    }
                    ownedFiles.insert(url)
                    let photo = try await Task.detached(priority: .userInitiated) {
                        try PhotoLoader.load(url: url, assetIdentifier: result.assetIdentifier)
                    }.value
                    photos.append(photo)
                }
                try Task.checkCancellation()
                ownedFiles.removeAll() // Transfer source ownership to the editor.
                cancel()
                completion(.success(photos))
            } catch {
                // cancel() already cleaned this session. A late callback must not affect a newer one.
                guard !Task.isCancelled else { return }
                cancel()
                completion(.failure(error))
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        observation = nil
        progress?.cancel()
        progress = nil
        for url in ownedFiles { try? FileManager.default.removeItem(at: url) }
        ownedFiles.removeAll()
        isLoading = false
        message = ""
    }

    private func copyFile(provider: NSItemProvider, index: Int, total: Int) async throws -> URL {
        guard let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) else {
            throw MixError("所选内容未提供可读取的静态图片。")
        }
        let gate = PhotoFileCallbackGate()
        var requestProgress: Progress?
        defer {
            // Do not cancel completed PhotoKit requests: cancellation can invoke their callback again.
            // A cancelled older request must also leave a newer session's progress alone.
            if progress === requestProgress {
                observation = nil
                progress = nil
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            let operation = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                guard gate.claim() else { return }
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
            requestProgress = operation
            progress = operation
            observation = operation.observe(\.fractionCompleted, options: [.new]) { [weak self] progress, _ in
                let percent = Int(progress.fractionCompleted * 100)
                Task { @MainActor [weak self] in
                    guard let self, self.isLoading, self.progress === progress else { return }
                    self.message = "第 \(index + 1) / \(total) 张：\(percent)%\n正在读取；iCloud 图片可能需要下载。"
                }
            }
        }
    }
}

// PhotoKit may deliver both a file callback and a cancellation callback on background queues.
private final class PhotoFileCallbackGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !claimed else { return false }
        claimed = true
        return true
    }
}
