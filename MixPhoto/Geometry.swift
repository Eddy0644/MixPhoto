import CoreGraphics
import Foundation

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
        let cosine = CGFloat(cos(angle))
        let sine = CGFloat(sin(angle))
        // Inverse-rotate the cell corners into image axes. These are their extrema.
        let requiredWidth = abs(cosine) * cell.width + abs(sine) * cell.height
        let requiredHeight = abs(sine) * cell.width + abs(cosine) * cell.height
        let minimumScale = max(requiredWidth / source.width, requiredHeight / source.height)
        let zoom = CGFloat(transform.zoom.isFinite ? min(8, max(1, transform.zoom)) : 1)
        let size = CGSize(width: source.width * minimumScale * zoom,
                          height: source.height * minimumScale * zoom)
        let availableX = max(0, (size.width - requiredWidth) / 2)
        let availableY = max(0, (size.height - requiredHeight) / 2)
        let proposedX = transform.offset.width.isFinite ? transform.offset.width * cell.width : 0
        let proposedY = transform.offset.height.isFinite ? transform.offset.height * cell.height : 0
        let x = min(availableX, max(-availableX, proposedX))
        let y = min(availableY, max(-availableY, proposedY))
        return PlacementGeometry(imageSize: size,
                                 offset: CGSize(width: cosine * x - sine * y,
                                                height: sine * x + cosine * y),
                                 angle: angle)
    }
}
