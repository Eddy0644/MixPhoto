import Foundation
import UIKit
import ImageIO
import UniformTypeIdentifiers

enum CollageExporter {
    /// Each result owns one temporary directory. Its consumer must remove it after use.
    static func render(draft: CollageDraft, metadata: MetadataChoice) async throws -> ExportResult {
        let worker = Task.detached(priority: .userInitiated) {
            try renderSynchronously(draft: draft, metadata: metadata)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    static func dimensions(for draft: CollageDraft) throws -> (size: CGSize, downscaled: Bool) {
        let canvas = draft.canvasSize
        guard canvas.width.isFinite, canvas.height.isFinite, canvas.width > 0, canvas.height > 0,
              draft.gap.isFinite, draft.gap >= 0,
              draft.textLayers.allSatisfy({ layer in
                  layer.center.x.isFinite && layer.center.y.isFinite
                      && layer.fontSize.isFinite && layer.fontSize > 0
              }),
              draft.cells.allSatisfy({ cell in
                  let r = cell.rect
                  return r.origin.x.isFinite && r.origin.y.isFinite && r.width.isFinite && r.height.isFinite
                      && r.width > 0 && r.height > 0
              }) else { throw MixError("画布尺寸或蒙版无效。") }
        let longestEdge = max(canvas.width, canvas.height)
        let scale = min(1, 4096 / longestEdge)
        let size = CGSize(width: max(1, (canvas.width * scale).rounded()),
                          height: max(1, (canvas.height * scale).rounded()))
        return (size, longestEdge > 4096)
    }

    private static func renderSynchronously(draft: CollageDraft, metadata: MetadataChoice) throws -> ExportResult {
        try Task.checkCancellation()
        let dimensions = try dimensions(for: draft)
        let width = Int(dimensions.size.width)
        let height = Int(dimensions.size.height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw MixError("无法创建导出画布，请释放设备空间后重试。")
        }
        let canvasRect = CGRect(origin: .zero, size: dimensions.size)
        context.setFillColor(draft.background.color.uiColor.cgColor)
        context.fill(canvasRect)
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        if let photo = draft.background.photo {
            try draw(photo: photo, transform: draft.background.transform, rect: canvasRect,
                     shape: .rectangle, context: context)
        }
        let gap = draft.gap * (dimensions.size.width / draft.canvasSize.width)
        for cell in draft.cells {
            try Task.checkCancellation()
            guard let photo = cell.photo else { continue }
            let rect = CollageGeometry.frame(cell: cell, canvas: dimensions.size, gap: gap)
            guard rect.intersects(canvasRect) else { continue }
            try draw(photo: photo, transform: cell.transform, rect: rect, shape: cell.shape, context: context)
        }
        try Task.checkCancellation()
        CollageTextRenderer.draw(draft.textLayers, canvasSize: draft.canvasSize,
                                 outputSize: dimensions.size, context: context)
        guard let image = context.makeImage() else { throw MixError("无法生成拼图。") }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MixPhoto-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var completed = false
        defer { if !completed { try? FileManager.default.removeItem(at: directory) } }
        let qualities: [(String, Double)] = [("精简", 0.55), ("均衡", 0.80), ("高清", 0.95)]
        let metadataProperties = properties(draft: draft, choice: metadata)
        var candidates: [ExportCandidate] = []
        for (index, quality) in qualities.enumerated() {
            try Task.checkCancellation()
            let url = directory.appendingPathComponent("\(index).jpg")
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL,
                                                                    UTType.jpeg.identifier as CFString, 1, nil) else {
                throw MixError("无法写入 JPEG，请检查设备可用空间。")
            }
            var properties = metadataProperties
            properties[kCGImageDestinationLossyCompressionQuality] = quality.1
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
            guard CGImageDestinationFinalize(destination) else {
                throw MixError("JPEG 写入失败，请检查设备可用空间后重试。")
            }
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard let bytes = (attributes[.size] as? NSNumber)?.int64Value, bytes > 0 else {
                throw MixError("无法读取导出文件大小。")
            }
            candidates.append(ExportCandidate(id: index, name: quality.0, url: url, bytes: bytes))
        }
        try Task.checkCancellation()
        completed = true
        return ExportResult(candidates: candidates, pixelSize: dimensions.size,
                            downscaled: dimensions.downscaled, directory: directory)
    }

    private static func draw(photo: PhotoInput, transform: PhotoTransform, rect: CGRect,
                             shape: MaskShape, context: CGContext) throws {
        try Task.checkCancellation()
        try autoreleasepool {
            guard photo.pixelSize.width.isFinite, photo.pixelSize.height.isFinite,
                  photo.pixelSize.width > 0, photo.pixelSize.height > 0 else {
                throw MixError("照片尺寸无效。")
            }
            let geometry = CollageGeometry.placement(source: photo.pixelSize, cell: rect.size, transform: transform)
            guard geometry.imageSize.width.isFinite, geometry.imageSize.height.isFinite,
                  geometry.offset.width.isFinite, geometry.offset.height.isFinite else {
                throw MixError("照片变换超出可绘制范围。")
            }
            // Decode only the displayed resolution, never an unbounded full-size source at extreme zoom.
            let requiredPixels = max(geometry.imageSize.width, geometry.imageSize.height)
            let sourcePixels = max(photo.pixelSize.width, photo.pixelSize.height)
            let maxPixel = max(1, Int(min(4096, requiredPixels, sourcePixels).rounded(.up)))
            let image = try PhotoLoader.thumbnail(url: photo.url, maxPixel: maxPixel)
            context.saveGState()
            defer { context.restoreGState() }
            context.addPath(shape.path(in: rect))
            context.clip()
            context.translateBy(x: rect.midX + geometry.offset.width, y: rect.midY + geometry.offset.height)
            context.rotate(by: geometry.angle)
            context.translateBy(x: -geometry.imageSize.width / 2, y: geometry.imageSize.height / 2)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: geometry.imageSize))
        }
    }

    private static func properties(draft: CollageDraft, choice: MetadataChoice) -> [CFString: Any] {
        var output: [CFString: Any] = [kCGImagePropertyOrientation: 1]
        let photos = draft.metadataPhotos
        if let source = photos.first(where: { $0.id == choice.dateSourceID }),
           let date = source.captureDate {
            output[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: date]
        }
        if let source = photos.first(where: { $0.id == choice.gpsSourceID }), let gps = source.gps {
            // Never copy the original dictionary: it can contain identifying vendor extensions.
            let keys = [kCGImagePropertyGPSLatitude, kCGImagePropertyGPSLatitudeRef,
                        kCGImagePropertyGPSLongitude, kCGImagePropertyGPSLongitudeRef,
                        kCGImagePropertyGPSAltitude, kCGImagePropertyGPSAltitudeRef]
            var selected: [String: Any] = [:]
            for key in keys {
                if let value = gps[key as String] { selected[key as String] = value }
            }
            if !selected.isEmpty { output[kCGImagePropertyGPSDictionary] = selected }
        }
        return output
    }
}
