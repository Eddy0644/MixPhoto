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
    var ratio: Double { aspect[0] / aspect[1] }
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
    var zoom: Double = 1 // relative to rotated minimum coverage
    var offset: CGSize = .zero // image-axis offset normalized by cell width/height
}

struct PhotoPlacement: Identifiable {
    var id: UUID { photo.id }
    var photo: PhotoInput
    var transform = PhotoTransform()
}

struct CollageDraft {
    var template: CollageTemplate
    var ratio: Double
    var placements: [PhotoPlacement]
}

struct MetadataChoice {
    var sourceIndex = 0
    var includeDate = false
    var includeGPS = false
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
    let upscaled: Bool
    let directory: URL
}

enum Preferences {
    static let askDelete = "askDelete"
    static let askMetadata = "askMetadata"
}
