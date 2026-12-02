import SwiftUI

struct PlacementGeometry {
    let imageSize: CGSize
    let offset: CGSize
    let angle: Double
}

enum CollageGeometry {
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
        let r = CGRect(x: cell.rect.minX * canvas.width, y: cell.rect.minY * canvas.height,
                       width: cell.rect.width * canvas.width, height: cell.rect.height * canvas.height)
        let half = max(0, min(gap / 2, min(r.width, r.height) * 0.45))
        let left = cell.rect.minX > 0.000001 ? half : 0
        let top = cell.rect.minY > 0.000001 ? half : 0
        let right = cell.rect.maxX < 0.999999 ? half : 0
        let bottom = cell.rect.maxY < 0.999999 ? half : 0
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
