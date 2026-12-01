import XCTest
import UIKit
import ImageIO
import UniformTypeIdentifiers
@testable import MixPhoto

final class ImagingTests: XCTestCase {
    private struct RGB {
        let r: Double
        let g: Double
        let b: Double
        static let red = RGB(r: 1, g: 0, b: 0)
        static let green = RGB(r: 0, g: 1, b: 0)
        static let blue = RGB(r: 0, g: 0, b: 1)
        static let yellow = RGB(r: 1, g: 1, b: 0)
        static let cyan = RGB(r: 0, g: 1, b: 1)
    }

    func testInverseRotatedCornersStayCoveredAndOffsetsClamp() {
        let source = CGSize(width: 160, height: 90)
        let cell = CGSize(width: 200, height: 310)
        for angle in [0.0, 0.23, .pi / 2, -.pi / 3, .pi] {
            for zoom in [1.0, 2.0, 8.0] {
                let transform = PhotoTransform(angle: angle, zoom: zoom,
                                               offset: CGSize(width: 100, height: -100))
                let geometry = CollageGeometry.placement(source: source, cell: cell, transform: transform)
                let c = CGFloat(cos(angle))
                let s = CGFloat(sin(angle))
                for x in [-cell.width / 2, cell.width / 2] {
                    for y in [-cell.height / 2, cell.height / 2] {
                        let dx = x - geometry.offset.width
                        let dy = y - geometry.offset.height
                        let imageX = c * dx + s * dy
                        let imageY = -s * dx + c * dy
                        XCTAssertLessThanOrEqual(abs(imageX), geometry.imageSize.width / 2 + 0.0001)
                        XCTAssertLessThanOrEqual(abs(imageY), geometry.imageSize.height / 2 + 0.0001)
                    }
                }
                // Persisting the displayed clamp must be idempotent, as the editor does at gesture end.
                let normalized = CGSize(width: (c * geometry.offset.width + s * geometry.offset.height) / cell.width,
                                        height: (-s * geometry.offset.width + c * geometry.offset.height) / cell.height)
                let repeated = CollageGeometry.placement(source: source, cell: cell,
                    transform: PhotoTransform(angle: angle, zoom: zoom, offset: normalized))
                XCTAssertEqual(repeated.offset.width, geometry.offset.width, accuracy: 0.0001)
                XCTAssertEqual(repeated.offset.height, geometry.offset.height, accuracy: 0.0001)
            }
        }
    }

    func testOrientedFourColorPixelsSwapZoomRotationAndSharedCellEdge() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let oriented = try fixture(directory: directory, name: "oriented", orientation: 6)
        let cyan = try fixture(directory: directory, name: "cyan", solid: .cyan)
        XCTAssertEqual(oriented.pixelSize.width, 100)
        XCTAssertEqual(oriented.pixelSize.height, 160)
        var draft = makeDraft([oriented, cyan])
        let initial = try await CollageExporter.render(draft: draft, metadata: MetadataChoice())
        defer { try? FileManager.default.removeItem(at: initial.directory) }
        let first = try decode(initial.candidates[1].url)
        assertPixel(first, x: 0.125, y: 0.25, equals: .blue)
        assertPixel(first, x: 0.375, y: 0.25, equals: .red)
        assertPixel(first, x: 0.125, y: 0.75, equals: .yellow)
        assertPixel(first, x: 0.375, y: 0.75, equals: .green)
        assertPixel(first, x: 0.75, y: 0.5, equals: .cyan)

        draft.placements.swapAt(0, 1)
        draft.placements[1].transform = PhotoTransform(angle: .pi / 2, zoom: 2)
        let changed = try await CollageExporter.render(draft: draft, metadata: MetadataChoice())
        defer { try? FileManager.default.removeItem(at: changed.directory) }
        for candidate in changed.candidates {
            let pixels = try decode(candidate.url)
            assertPixel(pixels, x: 0.25, y: 0.5, equals: .cyan)
            assertPixel(pixels, x: 0.625, y: 0.25, equals: .yellow)
            assertPixel(pixels, x: 0.875, y: 0.25, equals: .blue)
            assertPixel(pixels, x: 0.625, y: 0.75, equals: .green)
            assertPixel(pixels, x: 0.875, y: 0.75, equals: .red)
            // The shared edge and outer edges must not reveal the white canvas, even after rotation.
            for y in stride(from: 0.05, through: 0.95, by: 0.1) {
                for x in [0.001, 0.499, 0.5, 0.501, 0.999] {
                    let color = pixel(pixels, x: x, y: y)
                    // JPEG chroma subsampling can mix two saturated neighbors into a pastel.
                    XCTAssertLessThan(min(color.r, color.g, color.b), 0.85, "White seam at \(x), \(y)")
                }
            }
        }
    }

    func testAllCandidatesHaveActualByteCountsAndExplicitMetadataWhitelist() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try fixture(directory: directory, name: "source", orientation: 6)
        let other = try fixture(directory: directory, name: "other", solid: .cyan,
                                captureDate: "2024:06:07 08:09:10", latitude: 42.1, longitude: 13.4)
        let draft = makeDraft([source, other])
        let choices = [MetadataChoice(),
                       MetadataChoice(sourceIndex: 0, includeDate: true, includeGPS: false),
                       MetadataChoice(sourceIndex: 0, includeDate: false, includeGPS: true),
                       MetadataChoice(sourceIndex: 0, includeDate: true, includeGPS: true),
                       MetadataChoice(sourceIndex: 1, includeDate: true, includeGPS: true)]
        for choice in choices {
            let result = try await CollageExporter.render(draft: draft, metadata: choice)
            defer { try? FileManager.default.removeItem(at: result.directory) }
            XCTAssertEqual(result.candidates.map(\.name), ["精简", "均衡", "高清"])
            XCTAssertEqual(result.candidates.count, 3)
            XCTAssertTrue(result.upscaled)
            XCTAssertEqual(max(result.pixelSize.width, result.pixelSize.height), 1024)
            for candidate in result.candidates {
                let data = try Data(contentsOf: candidate.url)
                XCTAssertEqual(candidate.bytes, Int64(data.count))
                let imageSource = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
                let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [String: Any])
                XCTAssertEqual((properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue, Int(result.pixelSize.width))
                XCTAssertEqual((properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue, Int(result.pixelSize.height))
                XCTAssertEqual((properties[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1, 1)
                let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any]
                let date = exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String
                let expectedDate = choice.sourceIndex == 0 ? "2025:02:03 04:05:06" : "2024:06:07 08:09:10"
                XCTAssertEqual(date, choice.includeDate ? expectedDate : nil)
                XCTAssertNil(exif?[kCGImagePropertyExifUserComment as String])
                let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
                XCTAssertNil(tiff?[kCGImagePropertyTIFFMake as String])
                XCTAssertNil(tiff?[kCGImagePropertyTIFFModel as String])
                let gps = properties[kCGImagePropertyGPSDictionary as String] as? [String: Any]
                if choice.includeGPS {
                    XCTAssertEqual((gps?[kCGImagePropertyGPSLatitude as String] as? NSNumber)?.doubleValue ?? -1,
                                   choice.sourceIndex == 0 ? 31.2 : 42.1, accuracy: 0.0001)
                    XCTAssertEqual((gps?[kCGImagePropertyGPSLongitude as String] as? NSNumber)?.doubleValue ?? -1,
                                   choice.sourceIndex == 0 ? 121.5 : 13.4, accuracy: 0.0001)
                    XCTAssertNil(gps?[kCGImagePropertyGPSProcessingMethod as String])
                } else {
                    XCTAssertNil(gps)
                }
            }
        }
    }

    func testNativeDimensionsUseZoomAndRespectLongEdgeLimit() throws {
        let photo = PhotoInput(id: UUID(), url: URL(fileURLWithPath: "/unused"), assetIdentifier: nil,
                               pixelSize: CGSize(width: 4000, height: 4000), thumbnail: UIImage(), captureDate: nil, gps: nil)
        var draft = makeDraft([photo, photo])
        draft.ratio = 2
        XCTAssertEqual(try CollageExporter.dimensions(for: draft).size, CGSize(width: 4096, height: 2048))
        draft.placements[0].transform.zoom = 4
        XCTAssertEqual(try CollageExporter.dimensions(for: draft).size, CGSize(width: 2000, height: 1000))
    }

    private func makeDraft(_ photos: [PhotoInput]) -> CollageDraft {
        let template = CollageTemplate(id: "test-duo", name: "测试双列", aspect: [5, 4],
                                      cells: [[0, 0, 0.5, 1], [0.5, 0, 0.5, 1]])
        return CollageDraft(template: template, ratio: template.ratio,
                            placements: photos.map { PhotoPlacement(photo: $0) })
    }

    private func fixtureDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ImagingTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func fixture(directory: URL, name: String, orientation: Int = 1, solid: RGB? = nil,
                         captureDate: String = "2025:02:03 04:05:06",
                         latitude: Double = 31.2, longitude: Double = 121.5) throws -> PhotoInput {
        let width = 160, height = 100
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let color = solid ?? (y < height / 2 ? (x < width / 2 ? RGB.red : RGB.green) : (x < width / 2 ? RGB.blue : RGB.yellow))
                let index = (y * width + x) * 4
                bytes[index] = UInt8(color.r * 255)
                bytes[index + 1] = UInt8(color.g * 255)
                bytes[index + 2] = UInt8(color.b * 255)
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let image = try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8,
                                         bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let url = directory.appendingPathComponent("\(name).jpg")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 1.0,
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: captureDate,
                                           kCGImagePropertyExifUserComment: "private comment"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "PrivateMaker", kCGImagePropertyTIFFModel: "PrivateModel"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: latitude, kCGImagePropertyGPSLatitudeRef: "N",
                                          kCGImagePropertyGPSLongitude: longitude, kCGImagePropertyGPSLongitudeRef: "E",
                                          kCGImagePropertyGPSProcessingMethod: "private method"]
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return try PhotoLoader.load(url: url, assetIdentifier: nil)
    }

    private struct Pixels {
        let width: Int
        let height: Int
        let bytes: [UInt8]
    }

    private func decode(_ url: URL) throws -> Pixels {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height,
                                            bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                            space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        // CGImage row zero and this bitmap's row zero are both the top displayed row.
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try XCTUnwrap(context.data)
        let bytes = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: image.width * image.height * 4))
        return Pixels(width: image.width, height: image.height, bytes: bytes)
    }

    private func pixel(_ image: Pixels, x: Double, y: Double) -> RGB {
        let px = min(image.width - 1, max(0, Int(x * Double(image.width))))
        let py = min(image.height - 1, max(0, Int(y * Double(image.height))))
        let index = (py * image.width + px) * 4
        return RGB(r: Double(image.bytes[index]) / 255,
                   g: Double(image.bytes[index + 1]) / 255,
                   b: Double(image.bytes[index + 2]) / 255)
    }

    private func assertPixel(_ image: Pixels, x: Double, y: Double, equals expected: RGB,
                             file: StaticString = #filePath, line: UInt = #line) {
        let color = pixel(image, x: x, y: y)
        XCTAssertEqual(color.r, expected.r, accuracy: 0.18, file: file, line: line)
        XCTAssertEqual(color.g, expected.g, accuracy: 0.18, file: file, line: line)
        XCTAssertEqual(color.b, expected.b, accuracy: 0.18, file: file, line: line)
    }
}
