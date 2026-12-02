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
    enum Outcome {
        case selected([PhotoInput])
        case cancelled
        case failed(String)
    }

    let count: Int
    let onFinish: (Outcome) -> Void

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
        coordinator.invalidate()
    }

    @MainActor
    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private enum Phase { case selecting, loading, finished }
        var parent: PhotoPicker
        private var phase = Phase.selecting
        private var task: Task<Void, Never>?
        private var progress: Progress?
        private var observation: NSKeyValueObservation?
        private var ownedFiles = Set<URL>()
        private weak var pickerController: PHPickerViewController?
        private var loadingView: UIView?
        private var progressLabel: UILabel?
        init(parent: PhotoPicker) { self.parent = parent }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            // PHPicker may call its delegate again if Add is tapped while a load is pending.
            guard phase == .selecting else { return }
            guard !results.isEmpty else { finish(.cancelled); return }
            guard results.count == parent.count else {
                finish(.failed("这个模板需要恰好 \(parent.count) 张图片，请重新选择。"))
                return
            }
            phase = .loading
            showLoading(in: picker)
            task = Task { @MainActor in
                do {
                    var photos: [PhotoInput] = []
                    for (index, result) in results.enumerated() {
                        try Task.checkCancellation()
                        progressLabel?.text = "正在读取第 \(index + 1) / \(results.count) 张…\niCloud 图片可能需要下载。"
                        let url = try await copyFile(provider: result.itemProvider, index: index, total: results.count)
                        // A provider can finish after cancellation. Never hand its late file to a new session.
                        guard !Task.isCancelled, phase == .loading else {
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
                    finish(.selected(photos))
                } catch {
                    if phase != .finished {
                        finish(Task.isCancelled ? .cancelled : .failed(error.localizedDescription))
                    }
                }
            }
        }

        private func finish(_ outcome: Outcome) {
            guard phase != .finished else { return }
            phase = .finished
            if case .selected = outcome {
                // The editor now owns these source files.
                ownedFiles.removeAll()
            } else {
                removeOwnedFiles()
            }
            stopLoading()
            // The sheet owner stores the outcome, then clears its presentation binding.
            // No environment dismissal or nested UIKit modal transition is involved.
            parent.onFinish(outcome)
        }

        func invalidate() {
            phase = .finished
            stopLoading()
            removeOwnedFiles()
        }

        @objc private func cancelLoading() { finish(.cancelled) }

        private func stopLoading() {
            task?.cancel()
            task = nil
            observation = nil
            progress?.cancel()
            progress = nil
            loadingView?.removeFromSuperview()
            loadingView = nil
            progressLabel = nil
            pickerController?.isModalInPresentation = false
        }

        private func removeOwnedFiles() {
            for url in ownedFiles { try? FileManager.default.removeItem(at: url) }
            ownedFiles.removeAll()
        }

        private func showLoading(in picker: PHPickerViewController) {
            pickerController = picker
            picker.isModalInPresentation = true
            // A blocking child view leaves a single presented controller, including on iOS 15.
            let cover = UIView()
            cover.translatesAutoresizingMaskIntoConstraints = false
            cover.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.97)
            cover.accessibilityViewIsModal = true
            cover.accessibilityIdentifier = "picker-loading"
            let title = UILabel()
            title.text = "正在读取所选图片"
            title.font = .preferredFont(forTextStyle: .headline)
            title.textAlignment = .center
            let message = UILabel()
            message.font = .preferredFont(forTextStyle: .body)
            message.textAlignment = .center
            message.numberOfLines = 0
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            let cancel = UIButton(type: .system)
            cancel.setTitle("取消读取", for: .normal)
            cancel.titleLabel?.font = .preferredFont(forTextStyle: .body)
            cancel.accessibilityIdentifier = "picker-cancel-loading"
            cancel.addTarget(self, action: #selector(cancelLoading), for: .touchUpInside)
            cancel.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            let stack = UIStackView(arrangedSubviews: [title, spinner, message, cancel])
            stack.axis = .vertical
            stack.spacing = 20
            stack.translatesAutoresizingMaskIntoConstraints = false
            cover.addSubview(stack)
            picker.view.addSubview(cover)
            NSLayoutConstraint.activate([
                cover.leadingAnchor.constraint(equalTo: picker.view.leadingAnchor),
                cover.trailingAnchor.constraint(equalTo: picker.view.trailingAnchor),
                cover.topAnchor.constraint(equalTo: picker.view.topAnchor),
                cover.bottomAnchor.constraint(equalTo: picker.view.bottomAnchor),
                stack.leadingAnchor.constraint(equalTo: cover.leadingAnchor, constant: 24),
                stack.trailingAnchor.constraint(equalTo: cover.trailingAnchor, constant: -24),
                stack.centerYAnchor.constraint(equalTo: cover.centerYAnchor)
            ])
            loadingView = cover
            progressLabel = message
            UIAccessibility.post(notification: .screenChanged, argument: title)
        }

        private func copyFile(provider: NSItemProvider, index: Int, total: Int) async throws -> URL {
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
                observation = progress?.observe(\.fractionCompleted, options: [.new]) { [weak self] progress, _ in
                    let percent = Int(progress.fractionCompleted * 100)
                    Task { @MainActor [weak self] in
                        guard let self, self.phase == .loading, self.progress === progress else { return }
                        self.progressLabel?.text = "第 \(index + 1) / \(total) 张：\(percent)%\n正在读取；iCloud 图片可能需要下载。"
                    }
                }
            }
        }
    }
}
