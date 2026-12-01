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

    static func dimensions(for draft: CollageDraft) throws -> (size: CGSize, upscaled: Bool) {
        guard draft.ratio.isFinite, draft.ratio > 0,
              draft.template.cells.count == draft.placements.count, !draft.placements.isEmpty else {
            throw MixError("拼图布局与照片不匹配。")
        }
        let unit = draft.ratio >= 1
            ? CGSize(width: 1, height: 1 / draft.ratio)
            : CGSize(width: draft.ratio, height: 1)
        var nativeLongEdge = CGFloat.greatestFiniteMagnitude
        for (cell, placement) in zip(draft.template.cells, draft.placements) {
            guard cell.count == 4, cell.allSatisfy({ $0.isFinite }), cell[2] > 0, cell[3] > 0,
                  placement.photo.pixelSize.width > 0, placement.photo.pixelSize.height > 0 else {
                throw MixError("照片尺寸或模板格子无效。")
            }
            let box = CGSize(width: cell[2] * unit.width, height: cell[3] * unit.height)
            let geometry = CollageGeometry.placement(source: placement.photo.pixelSize, cell: box,
                                                      transform: placement.transform)
            nativeLongEdge = min(nativeLongEdge,
                                 placement.photo.pixelSize.width / geometry.imageSize.width,
                                 placement.photo.pixelSize.height / geometry.imageSize.height)
        }
        let edge = min(4096, max(1024, nativeLongEdge)).rounded(.down)
        let size = CGSize(width: max(1, (unit.width * edge).rounded()),
                          height: max(1, (unit.height * edge).rounded()))
        return (size, edge > nativeLongEdge + 0.5)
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
        context.setFillColor(UIColor.white.cgColor)
        context.fill(CGRect(origin: .zero, size: dimensions.size))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        for (cell, placement) in zip(draft.template.cells, draft.placements) {
            try Task.checkCancellation()
            try autoreleasepool {
                // Round shared normalized edges, not widths, so adjacent cells cannot acquire seams.
                let left = (cell[0] * Double(width)).rounded()
                let top = (cell[1] * Double(height)).rounded()
                let right = ((cell[0] + cell[2]) * Double(width)).rounded()
                let bottom = ((cell[1] + cell[3]) * Double(height)).rounded()
                let rect = CGRect(x: left, y: top, width: right - left, height: bottom - top)
                let geometry = CollageGeometry.placement(source: placement.photo.pixelSize,
                                                          cell: rect.size, transform: placement.transform)
                let requiredPixels = max(geometry.imageSize.width, geometry.imageSize.height)
                let sourcePixels = max(placement.photo.pixelSize.width, placement.photo.pixelSize.height)
                let image = try PhotoLoader.thumbnail(url: placement.photo.url,
                                                      maxPixel: max(1, Int(min(requiredPixels, sourcePixels).rounded(.up))))
                context.saveGState()
                defer { context.restoreGState() }
                context.clip(to: rect)
                context.translateBy(x: rect.midX + geometry.offset.width,
                                    y: rect.midY + geometry.offset.height)
                context.rotate(by: geometry.angle)
                context.translateBy(x: -geometry.imageSize.width / 2, y: geometry.imageSize.height / 2)
                context.scaleBy(x: 1, y: -1)
                context.draw(image, in: CGRect(origin: .zero, size: geometry.imageSize))
            }
        }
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
                            upscaled: dimensions.upscaled, directory: directory)
    }

    private static func properties(draft: CollageDraft, choice: MetadataChoice) -> [CFString: Any] {
        var output: [CFString: Any] = [kCGImagePropertyOrientation: 1]
        guard draft.placements.indices.contains(choice.sourceIndex) else { return output }
        let source = draft.placements[choice.sourceIndex].photo
        if choice.includeDate, let date = source.captureDate {
            output[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: date]
        }
        if choice.includeGPS, let gps = source.gps {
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
