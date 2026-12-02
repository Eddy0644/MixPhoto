import Foundation
import CoreGraphics

enum AdaptiveLayout {
    static func custom(count: Int) -> CollageDraft {
        CollageDraft(title: "自定义 · \(count) 张", canvasSize: CGSize(width: 3600, height: 3600),
                     cells: [], photos: [], targetCount: count)
    }

    static func makeDraft(template: CollageTemplate, photos: [PhotoInput]) -> CollageDraft {
        let baseWidth = photos.map(\.pixelSize.width).min() ?? 1080
        let baseHeight = photos.map(\.pixelSize.height).min() ?? 1080
        let gap = max(8, min(baseWidth, baseHeight) * 0.02).rounded()
        var size: CGSize
        var frames: [CGRect]
        let inferredAxis = uniformAxis(template.cells)
        let axis = template.layoutAxis ?? inferredAxis
        let bands = template.bands ?? (inferredAxis == nil ? nil : [template.cells.count])
        if let bands, let axis {
            let result = bandLayout(bands, width: axis == "columns" ? baseHeight : baseWidth,
                                    height: axis == "columns" ? baseWidth : baseHeight, gap: gap)
            if axis == "columns" {
                size = CGSize(width: result.size.height, height: result.size.width)
                frames = result.frames.map { CGRect(x: $0.minY, y: $0.minX, width: $0.height, height: $0.width) }
            } else {
                size = result.size
                frames = result.frames
            }
        } else {
            // Keep freeform geometry; adapt rectangular collages to the source aspect rather than a screen ratio.
            let hasSpecialShape = template.shapes?.contains { $0.kind == .ellipse || $0.kind == .polygon } ?? false
            let ratio = hasSpecialShape ? template.ratio : template.ratio * baseWidth / baseHeight
            let largestCellHeight = template.cells.map { $0[3] }.max() ?? 1
            let height = baseHeight / largestCellHeight
            size = CGSize(width: max(1, (height * ratio).rounded()), height: max(1, height.rounded()))
            frames = template.cells.map { CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) }
        }
        let cells = frames.enumerated().map { index, frame in
            CollageCell(rect: frame, shape: template.shapes?[index] ?? .rectangle,
                        photo: photos.indices.contains(index) ? photos[index] : nil)
        }
        return CollageDraft(title: template.name, canvasSize: size, cells: cells,
                            photos: photos, targetCount: template.cells.count, gap: gap)
    }

    private static func uniformAxis(_ cells: [[Double]]) -> String? {
        guard !cells.isEmpty else { return nil }
        let fraction = 1 / Double(cells.count)
        func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-8 }
        if cells.enumerated().allSatisfy({ index, c in
            c.count == 4 && close(c[0], Double(index) * fraction) && close(c[1], 0) && close(c[2], fraction) && close(c[3], 1)
        }) { return "rows" }
        if cells.enumerated().allSatisfy({ index, c in
            c.count == 4 && close(c[0], 0) && close(c[1], Double(index) * fraction) && close(c[2], 1) && close(c[3], fraction)
        }) { return "columns" }
        return nil
    }

    private static func bandLayout(_ bands: [Int], width: CGFloat, height: CGFloat, gap: CGFloat) -> (size: CGSize, frames: [CGRect]) {
        let columns = bands.max() ?? 1
        let canvasWidth = CGFloat(columns) * width + CGFloat(columns - 1) * gap
        let rowHeights = bands.map { (canvasWidth - CGFloat($0 - 1) * gap) / CGFloat($0) * height / width }
        let canvasHeight = rowHeights.reduce(0, +) + CGFloat(bands.count - 1) * gap
        var y: CGFloat = 0
        var frames: [CGRect] = []
        for (row, count) in bands.enumerated() {
            let cellWidth = (canvasWidth - CGFloat(count - 1) * gap) / CGFloat(count)
            let top = y - (row > 0 ? gap / 2 : 0)
            let bottom = y + rowHeights[row] + (row < bands.count - 1 ? gap / 2 : 0)
            for column in 0..<count {
                let x = CGFloat(column) * (cellWidth + gap)
                let left = x - (column > 0 ? gap / 2 : 0)
                let right = x + cellWidth + (column < count - 1 ? gap / 2 : 0)
                frames.append(CGRect(x: left / canvasWidth, y: top / canvasHeight,
                                     width: (right - left) / canvasWidth, height: (bottom - top) / canvasHeight))
            }
            y += rowHeights[row] + gap
        }
        return (CGSize(width: canvasWidth, height: canvasHeight), frames)
    }
}
