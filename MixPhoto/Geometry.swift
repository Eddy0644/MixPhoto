import SwiftUI

struct PlacementGeometry {
    let imageSize: CGSize
    let offset: CGSize
    let angle: Double
}

enum CollageGeometry {
    static let zoomRange = 0.1...8.0
    static let maskSizeRange: ClosedRange<CGFloat> = 0.04...2
    private static let gapEdgeTolerance: CGFloat = 0.000001

    /// Keep a real patch of the photo inside the *visible shape*, not merely its bounding box.
    /// The same normalized transform is used unchanged by the preview and JPEG renderer.
    /// `visibleRect` is the entire canvas translated into the mask frame's coordinate system,
    /// not the intersection with the unrotated frame. `maskAngle` rotates about that frame's center.
    static func boundedTransform(_ transform: PhotoTransform, source: CGSize, cell: CGSize,
                                 shape: MaskShape = .rectangle, visibleRect: CGRect? = nil,
                                 maskAngle: Double = 0) -> PhotoTransform {
        var result = transform
        result.zoom = min(zoomRange.upperBound, max(zoomRange.lowerBound, result.zoom.isFinite ? result.zoom : 1))
        result.angle = result.angle.isFinite ? atan2(sin(result.angle), cos(result.angle)) : 0
        guard cell.width > 0, cell.height > 0 else { result.offset = .zero; return result }
        let frame = CGRect(origin: .zero, size: cell)
        let outline = polygon(shape: shape, rect: frame)
        let mask: [CGPoint]
        if let visibleRect, !visibleRect.contains(frame) || maskAngle != 0 {
            let rotation = rotation(around: CGPoint(x: frame.midX, y: frame.midY), by: maskAngle)
            if rotation.isIdentity {
                mask = clipped(outline, to: visibleRect)
            } else {
                let inverse = rotation.inverted()
                mask = clipped(outline.map { $0.applying(rotation) }, to: visibleRect).map { $0.applying(inverse) }
            }
        } else {
            mask = outline
        }
        guard let anchor = interiorPoint(mask) else { result.offset = .zero; return result }
        let image = placement(source: source, cell: cell, transform: result).imageSize
        guard image.width > 0, image.height > 0 else { result.offset = .zero; return result }
        let desired = CGPoint(x: cell.width / 2 + min(8, max(-8, result.offset.width.isFinite ? result.offset.width : 0)) * cell.width,
                              y: cell.height / 2 + min(8, max(-8, result.offset.height.isFinite ? result.offset.height : 0)) * cell.height)
        let cosine = CGFloat(cos(result.angle)), sine = CGFloat(sin(result.angle))
        func overlap(_ center: CGPoint) -> CGFloat {
            let local = mask.map { point -> CGPoint in
                let x = point.x - center.x, y = point.y - center.y
                return CGPoint(x: x * cosine + y * sine, y: -x * sine + y * cosine)
            }
            return area(clipped(local, to: CGRect(x: -image.width / 2, y: -image.height / 2,
                                                  width: image.width, height: image.height)))
        }
        let required = min(min(area(mask), image.width * image.height) * 0.12, overlap(anchor) * 0.9)
        let center = recoverablePoint(desired, anchor: anchor) { overlap($0) >= required }
        result.offset = CGSize(width: (center.x - cell.width / 2) / cell.width,
                               height: (center.y - cell.height / 2) / cell.height)
        return result
    }

    static func applyingGesture(to transform: PhotoTransform, previous: CGPoint, current: CGPoint,
                                scale: Double, rotation: Double, cell: CGSize) -> PhotoTransform {
        guard cell.width > 0, cell.height > 0, transform.zoom.isFinite, transform.zoom > 0,
              scale.isFinite, scale > 0, rotation.isFinite else { return transform }
        var result = transform
        result.zoom = min(zoomRange.upperBound, max(zoomRange.lowerBound, transform.zoom * scale))
        let appliedScale = CGFloat(result.zoom / transform.zoom)
        let cosine = CGFloat(cos(rotation)), sine = CGFloat(sin(rotation))
        let x = cell.width / 2 + transform.offset.width * cell.width - previous.x
        let y = cell.height / 2 + transform.offset.height * cell.height - previous.y
        result.angle += rotation
        result.offset = CGSize(width: (current.x + appliedScale * (x * cosine - y * sine) - cell.width / 2) / cell.width,
                               height: (current.y + appliedScale * (x * sine + y * cosine) - cell.height / 2) / cell.height)
        return result
    }

    static func boundedMaskRect(_ rect: CGRect, shape: MaskShape, canvas: CGSize = CGSize(width: 1, height: 1),
                                gap: CGFloat = 0, angle: Double = 0) -> CGRect {
        var result = rect
        // CGRect.width/height standardize negative dimensions. Resizing past the fixed origin
        // must stop at the minimum size, not flip the rectangle or grow it on the opposite side.
        result.size.width = min(maskSizeRange.upperBound, max(maskSizeRange.lowerBound, rect.size.width.isFinite ? rect.size.width : 0.5))
        result.size.height = min(maskSizeRange.upperBound, max(maskSizeRange.lowerBound, rect.size.height.isFinite ? rect.size.height : 0.5))
        let canvasRect = CGRect(origin: .zero, size: canvas)
        let local = polygon(shape: shape, rect: CGRect(x: 0, y: 0, width: result.width * canvas.width,
                                                      height: result.height * canvas.height), angle: angle)
        guard let inside = interiorPoint(local) else { return CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5) }
        var anchor = CGPoint(x: 0.5 - inside.x / canvas.width, y: 0.5 - inside.y / canvas.height)
        let desired = CGPoint(x: rect.origin.x.isFinite ? rect.origin.x : anchor.x,
                              y: rect.origin.y.isFinite ? rect.origin.y : anchor.y)
        func outline(at origin: CGPoint) -> [CGPoint] {
            let rendered = frame(rect: CGRect(origin: origin, size: result.size), canvas: canvas, gap: gap)
            return polygon(shape: shape, rect: rendered, angle: angle)
        }
        func overlap(_ origin: CGPoint) -> CGFloat { area(clipped(outline(at: origin), to: canvasRect)) }
        var anchorArea = overlap(anchor)
        if anchorArea <= 0 && gap > 0 {
            // Within each edge-gap regime the rendered polygon only translates. Recenter it
            // there, rather than using the inset from a different side of an edge transition.
            let vertical = gapRegions(length: result.height)
            for x in gapRegions(length: result.width) {
                for y in vertical {
                    let sample = CGPoint(x: x.sample, y: y.sample)
                    guard let inside = interiorPoint(outline(at: sample)) else { continue }
                    let candidate = CGPoint(
                        x: min(x.range.upperBound, max(x.range.lowerBound, sample.x + 0.5 - inside.x / canvas.width)),
                        y: min(y.range.upperBound, max(y.range.lowerBound, sample.y + 0.5 - inside.y / canvas.height)))
                    let candidateArea = overlap(candidate)
                    if candidateArea > anchorArea { anchor = candidate; anchorArea = candidateArea }
                }
            }
        }
        let required = min(min(area(local), canvas.width * canvas.height) * 0.12, anchorArea * 0.9)
        result.origin = recoverablePoint(desired, anchor: anchor) {
            let visible = overlap($0)
            return visible > 0 && visible >= required
        }
        return result
    }

    private static func gapRegions(length: CGFloat) -> [(sample: CGFloat, range: ClosedRange<CGFloat>)] {
        let otherEdge = 1 - gapEdgeTolerance - length
        let lower = min(gapEdgeTolerance, otherEdge), upper = max(gapEdgeTolerance, otherEdge)
        return [(lower - 1, (-CGFloat.infinity)...lower.nextDown),
                ((lower + upper) / 2, lower...upper),
                (upper + 1, upper.nextUp...CGFloat.infinity)]
    }

    static func rotation(around center: CGPoint, by angle: Double) -> CGAffineTransform {
        guard angle.isFinite, angle != 0 else { return .identity }
        let cosine = CGFloat(cos(angle)), sine = CGFloat(sin(angle))
        return CGAffineTransform(a: cosine, b: sine, c: -sine, d: cosine,
                                 tx: center.x - center.x * cosine + center.y * sine,
                                 ty: center.y - center.x * sine - center.y * cosine)
    }

    private static func recoverablePoint(_ desired: CGPoint, anchor: CGPoint, accepts: (CGPoint) -> Bool) -> CGPoint {
        guard desired.x.isFinite, desired.y.isFinite else { return anchor }
        if accepts(desired) { return desired }
        var lower: CGFloat = 0, upper: CGFloat = 1
        // A rejected gesture is rebased by the input surface on every event, so reversal is immediate.
        for _ in 0..<24 {
            let middle = (lower + upper) / 2
            let point = CGPoint(x: anchor.x + (desired.x - anchor.x) * middle,
                                y: anchor.y + (desired.y - anchor.y) * middle)
            if accepts(point) { lower = middle } else { upper = middle }
        }
        return CGPoint(x: anchor.x + (desired.x - anchor.x) * lower,
                       y: anchor.y + (desired.y - anchor.y) * lower)
    }

    private static func polygon(shape: MaskShape, rect: CGRect, angle: Double) -> [CGPoint] {
        let transform = rotation(around: CGPoint(x: rect.midX, y: rect.midY), by: angle)
        let points = polygon(shape: shape, rect: rect)
        return transform.isIdentity ? points : points.map { $0.applying(transform) }
    }

    private static func polygon(shape: MaskShape, rect: CGRect) -> [CGPoint] {
        switch shape.kind {
        case .rectangle:
            return [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                    CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
        case .polygon:
            return (shape.points ?? []).compactMap { point in
                guard point.count == 2 else { return nil }
                return CGPoint(x: rect.minX + point[0] * rect.width, y: rect.minY + point[1] * rect.height)
            }
        case .ellipse:
            // Inscribed approximation: accepted overlap always lies inside the actual clipping path.
            return (0..<48).map { index in
                let angle = CGFloat(index) * .pi / 24
                return CGPoint(x: rect.midX + cos(angle) * rect.width / 2,
                               y: rect.midY + sin(angle) * rect.height / 2)
            }
        case .rounded:
            let radius = min(rect.width, rect.height) * 0.08
            let centers = [CGPoint(x: rect.maxX - radius, y: rect.maxY - radius),
                           CGPoint(x: rect.minX + radius, y: rect.maxY - radius),
                           CGPoint(x: rect.minX + radius, y: rect.minY + radius),
                           CGPoint(x: rect.maxX - radius, y: rect.minY + radius)]
            return centers.enumerated().flatMap { corner, center in
                (0...8).map { step in
                    let angle = CGFloat(corner) * .pi / 2 + CGFloat(step) * .pi / 16
                    return CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
                }
            }
        }
    }

    private static func clipped(_ polygon: [CGPoint], to rect: CGRect) -> [CGPoint] {
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { return [] }
        var output = polygon
        for edge in 0..<4 {
            let input = output
            output = []
            guard var previous = input.last else { break }
            func distance(_ p: CGPoint) -> CGFloat {
                switch edge {
                case 0: return p.x - rect.minX
                case 1: return rect.maxX - p.x
                case 2: return p.y - rect.minY
                default: return rect.maxY - p.y
                }
            }
            var before = distance(previous)
            for point in input {
                let after = distance(point)
                if (before >= 0) != (after >= 0) {
                    let t = before / (before - after)
                    output.append(CGPoint(x: previous.x + (point.x - previous.x) * t,
                                          y: previous.y + (point.y - previous.y) * t))
                }
                if after >= 0 { output.append(point) }
                previous = point
                before = after
            }
        }
        return output
    }

    private static func area(_ polygon: [CGPoint]) -> CGFloat {
        guard var previous = polygon.last else { return 0 }
        var sum: CGFloat = 0
        for point in polygon {
            sum += previous.x * point.y - point.x * previous.y
            previous = point
        }
        return abs(sum) / 2
    }

    private static func interiorPoint(_ polygon: [CGPoint]) -> CGPoint? {
        guard polygon.count >= 3 else { return nil }
        let levels = Array(Set(polygon.map(\.y))).sorted()
        var best: CGPoint?, widest: CGFloat = 0
        for (lower, upper) in zip(levels, levels.dropFirst()) where upper > lower {
            let y = (lower + upper) / 2
            var crossings: [CGFloat] = []
            var previous = polygon.last!
            for point in polygon {
                if (previous.y > y) != (point.y > y) {
                    crossings.append(previous.x + (point.x - previous.x) * (y - previous.y) / (point.y - previous.y))
                }
                previous = point
            }
            crossings.sort()
            for index in stride(from: 0, to: crossings.count - 1, by: 2) {
                let width = crossings[index + 1] - crossings[index]
                if width > widest {
                    widest = width
                    best = CGPoint(x: (crossings[index] + crossings[index + 1]) / 2, y: y)
                }
            }
        }
        return best
    }

    static func placement(source: CGSize, cell: CGSize, transform: PhotoTransform) -> PlacementGeometry {
        guard source.width > 0, source.height > 0, cell.width > 0, cell.height > 0 else {
            return PlacementGeometry(imageSize: .zero, offset: .zero, angle: 0)
        }
        let angle = transform.angle.isFinite ? transform.angle : 0
        let minimumScale = transform.fit == .contain
            ? min(cell.width / source.width, cell.height / source.height)
            : max(cell.width / source.width, cell.height / source.height)
        let zoom = CGFloat(transform.zoom.isFinite && transform.zoom > 0 ? transform.zoom : 1)
        let size = CGSize(width: source.width * minimumScale * zoom,
                          height: source.height * minimumScale * zoom)
        return PlacementGeometry(imageSize: size,
                                 offset: CGSize(width: transform.offset.width.isFinite ? transform.offset.width * cell.width : 0,
                                                height: transform.offset.height.isFinite ? transform.offset.height * cell.height : 0),
                                 angle: angle)
    }

    /// Gap is in this rendering's units. Outer edges have no implicit margin.
    static func frame(cell: CollageCell, canvas: CGSize, gap: CGFloat) -> CGRect {
        frame(rect: cell.rect, canvas: canvas, gap: gap)
    }

    private static func frame(rect: CGRect, canvas: CGSize, gap: CGFloat) -> CGRect {
        let r = CGRect(x: rect.minX * canvas.width, y: rect.minY * canvas.height,
                       width: rect.width * canvas.width, height: rect.height * canvas.height)
        let half = max(0, min(gap / 2, min(r.width, r.height) * 0.45))
        let left = rect.minX > gapEdgeTolerance ? half : 0
        let top = rect.minY > gapEdgeTolerance ? half : 0
        let right = rect.maxX < 1 - gapEdgeTolerance ? half : 0
        let bottom = rect.maxY < 1 - gapEdgeTolerance ? half : 0
        return CGRect(x: r.minX + left, y: r.minY + top,
                      width: max(0.000001, r.width - left - right), height: max(0.000001, r.height - top - bottom))
    }
}

extension MaskShape {
    func path(in rect: CGRect) -> CGPath {
        switch kind {
        case .rectangle: return CGPath(rect: rect, transform: nil)
        case .rounded:
            let radius = min(rect.width, rect.height) * 0.08
            return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        case .ellipse: return CGPath(ellipseIn: rect, transform: nil)
        case .polygon:
            let path = CGMutablePath()
            guard let points, let first = points.first, first.count == 2 else { return path }
            path.move(to: CGPoint(x: rect.minX + first[0] * rect.width, y: rect.minY + first[1] * rect.height))
            for point in points.dropFirst() where point.count == 2 {
                path.addLine(to: CGPoint(x: rect.minX + point[0] * rect.width, y: rect.minY + point[1] * rect.height))
            }
            path.closeSubpath()
            return path
        }
    }
}

struct MaskOutline: Shape {
    var shape: MaskShape
    func path(in rect: CGRect) -> Path { Path(shape.path(in: rect)) }
}
