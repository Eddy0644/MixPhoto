import SwiftUI
import ImageIO

struct MixError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct CollageTemplate: Codable, Identifiable, Hashable {
    var version: Int = 1
    var id: String
    var name: String
    var aspect: [Double]
    var cells: [[Double]]
    var shapes: [MaskShape]?
    var allowsOverlap: Bool?
    var layoutAxis: String?
    var bands: [Int]?
    var ratio: Double { aspect[0] / aspect[1] }
}

enum MaskKind: String, Codable, CaseIterable {
    case rectangle, rounded, ellipse, polygon
}

struct MaskShape: Codable, Hashable {
    var kind: MaskKind = .rectangle
    var points: [[Double]]?
    static let rectangle = MaskShape()
    static let rounded = MaskShape(kind: .rounded)
    static let ellipse = MaskShape(kind: .ellipse)
}

struct PhotoInput: Identifiable {
    let id: UUID
    let url: URL
    let assetIdentifier: String?
    let pixelSize: CGSize
    let thumbnail: UIImage
    let captureDate: String?
    let gps: [String: Any]?
}

struct PhotoTransform: Equatable {
    var angle: Double = 0 // radians, clockwise in UIKit coordinates
    var zoom: Double = 1 // relative to fit; never recomputed when rotating
    var offset: CGSize = .zero // canvas-axis displacement normalized by mask width/height
    var fit: PhotoFit = .contain
}

enum PhotoFit: String, CaseIterable { case contain, cover }

struct CollageCell: Identifiable {
    var id = UUID()
    var rect: CGRect // normalized canvas coordinates; may extend beyond the canvas
    var shape: MaskShape = .rectangle
    var photo: PhotoInput?
    var transform = PhotoTransform()
}

struct CanvasColor: Equatable {
    var red: Double = 1
    var green: Double = 1
    var blue: Double = 1
    var uiColor: UIColor { UIColor(red: red, green: green, blue: blue, alpha: 1) }
    var color: Color { Color(uiColor: uiColor) }
    init(red: Double = 1, green: Double = 1, blue: Double = 1) {
        self.red = red; self.green = green; self.blue = blue
    }
    init(color: Color) {
        var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        red = r; green = g; blue = b
    }
}

struct CanvasBackground {
    var color = CanvasColor()
    var photo: PhotoInput?
    var transform = PhotoTransform(fit: .cover)
}

struct CollageDraft {
    var title: String
    var canvasSize: CGSize
    var cells: [CollageCell]
    var photos: [PhotoInput]
    var targetCount: Int
    var gap: CGFloat = 0 // native canvas pixels
    var background = CanvasBackground()
    var ratio: Double { canvasSize.width / canvasSize.height }
    var metadataPhotos: [PhotoInput] {
        var result = photos
        if let photo = background.photo, !result.contains(where: { $0.id == photo.id }) { result.append(photo) }
        return result
    }
    var usedPhotos: [PhotoInput] {
        var seen = Set<UUID>()
        return (cells.compactMap(\.photo) + [background.photo].compactMap { $0 }).filter { seen.insert($0.id).inserted }
    }
}

struct MetadataChoice {
    var dateSourceID: UUID?
    var gpsSourceID: UUID?
}

struct ExportCandidate: Identifiable {
    let id: Int
    let name: String
    let url: URL
    let bytes: Int64
}

struct ExportResult {
    let candidates: [ExportCandidate]
    let pixelSize: CGSize
    let downscaled: Bool
    let directory: URL
}

enum Preferences {
    static let askDelete = "askDelete"
    static let askMetadata = "askMetadata"
}
