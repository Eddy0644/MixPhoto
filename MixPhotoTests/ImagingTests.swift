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

    func testOrientedSourcePixelsRemainCorrectAfterSwapZoomAndRotation() async throws {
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

        draft.cells[0].photo = cyan
        draft.cells[1].photo = oriented
        draft.cells[1].transform = PhotoTransform(angle: .pi / 2, zoom: 2)
        let changed = try await CollageExporter.render(draft: draft, metadata: MetadataChoice())
        defer { try? FileManager.default.removeItem(at: changed.directory) }
        for candidate in changed.candidates {
            let pixels = try decode(candidate.url)
            assertPixel(pixels, x: 0.25, y: 0.5, equals: .cyan)
            assertPixel(pixels, x: 0.625, y: 0.25, equals: .yellow)
            assertPixel(pixels, x: 0.875, y: 0.25, equals: .blue)
            assertPixel(pixels, x: 0.625, y: 0.75, equals: .green)
            assertPixel(pixels, x: 0.875, y: 0.75, equals: .red)
        }
    }

    func testFreeZoomRotationAndMovementExposeBackgroundWithoutChangingOutputSize() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let red = try fixture(directory: directory, name: "red", solid: .red)
        var draft = CollageDraft(title: "自由变换", canvasSize: CGSize(width: 320, height: 320),
                                 cells: [CollageCell(rect: CGRect(x: 0, y: 0, width: 1, height: 1), photo: red)],
                                 photos: [red], targetCount: 2)
        draft.background.color = CanvasColor(red: 0, green: 0, blue: 1)
        draft.cells[0].transform.zoom = 0.5
        let small = try await CollageExporter.render(draft: draft, metadata: MetadataChoice())
        defer { try? FileManager.default.removeItem(at: small.directory) }
        for candidate in small.candidates {
            let image = try decode(candidate.url)
            XCTAssertEqual(image.width, 320)
            XCTAssertEqual(image.height, 320)
            assertPixel(image, x: 0.5, y: 0.5, equals: .red)
            assertPixel(image, x: 0.3, y: 0.5, equals: .red)
            assertPixel(image, x: 0.5, y: 0.3, equals: .blue)
            assertPixel(image, x: 0.1, y: 0.5, equals: .blue)
        }

        draft.cells[0].transform = PhotoTransform(angle: .pi / 2, zoom: 0.5,
                                                 offset: CGSize(width: 0.25, height: -0.1))
        let moved = try await CollageExporter.render(draft: draft, metadata: MetadataChoice())
        defer { try? FileManager.default.removeItem(at: moved.directory) }
        XCTAssertEqual(moved.pixelSize, small.pixelSize)
        for candidate in moved.candidates {
            let image = try decode(candidate.url)
            assertPixel(image, x: 0.75, y: 0.2, equals: .red)
            assertPixel(image, x: 0.75, y: 0.6, equals: .red)
            assertPixel(image, x: 0.5, y: 0.5, equals: .blue)
            assertPixel(image, x: 0.75, y: 0.75, equals: .blue)
        }

        draft.cells[0].transform.offset = CGSize(width: 3, height: -4)
        let outside = try await CollageExporter.render(draft: draft, metadata: MetadataChoice())
        defer { try? FileManager.default.removeItem(at: outside.directory) }
        XCTAssertEqual(outside.pixelSize, small.pixelSize)
        let image = try decode(outside.candidates[1].url)
        for point in [(0.1, 0.1), (0.5, 0.5), (0.9, 0.9)] {
            assertPixel(image, x: point.0, y: point.1, equals: .blue)
        }
    }

    func testEveryMaskShapeClipsPhotoAndLeavesSelectedBackgroundVisible() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let red = try fixture(directory: directory, name: "red", solid: .red)
        XCTAssertEqual(MaskShape.presets.compactMap { $0.shape.points?.count }, [3, 4, 5, 6, 10])
        for (_, shape) in MaskShape.presets {
            let cell = CollageCell(rect: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8),
                                   shape: shape, photo: red, transform: PhotoTransform(fit: .cover))
            var draft = CollageDraft(title: "形状", canvasSize: CGSize(width: 320, height: 320),
                                     cells: [cell], photos: [red], targetCount: 2)
            draft.background.color = CanvasColor(red: 0, green: 1, blue: 1)
            let result = try await CollageExporter.render(draft: draft, metadata: MetadataChoice())
            defer { try? FileManager.default.removeItem(at: result.directory) }
            for candidate in result.candidates {
                let image = try decode(candidate.url)
                assertPixel(image, x: 0.5, y: 0.5, equals: .red)
                assertPixel(image, x: 0.05, y: 0.5, equals: .cyan)
                assertPixel(image, x: 0.11, y: 0.11, equals: shape.kind == .rectangle ? .red : .cyan)
            }
        }
    }

    func testEditedMaskPositionAndSizeSetRealPixelBoundaries() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let red = try fixture(directory: directory, name: "red", solid: .red)
        var draft = CollageDraft(title: "编辑蒙版", canvasSize: CGSize(width: 320, height: 320),
                                 cells: [CollageCell(rect: CGRect(x: 0.125, y: 0.125, width: 0.5, height: 0.5),
                                                     photo: red, transform: PhotoTransform(fit: .cover))],
                                 photos: [red], targetCount: 2)
        draft.background.color = CanvasColor(red: 0, green: 0, blue: 1)
        let initial = try await CollageExporter.render(draft: draft, metadata: MetadataChoice())
        defer { try? FileManager.default.removeItem(at: initial.directory) }
        let before = try decode(initial.candidates[1].url)
        assertPixel(before, x: 0.2, y: 0.2, equals: .red)
        assertPixel(before, x: 0.7, y: 0.3, equals: .blue)

        draft.cells[0].rect = CGRect(x: 0.375, y: 0.25, width: 0.5, height: 0.625)
        let resized = try await CollageExporter.render(draft: draft, metadata: MetadataChoice())
        defer { try? FileManager.default.removeItem(at: resized.directory) }
        for candidate in resized.candidates {
            let image = try decode(candidate.url)
            assertPixel(image, x: 0.2, y: 0.2, equals: .blue)
            assertPixel(image, x: 0.7, y: 0.2, equals: .blue)
            assertPixel(image, x: 0.7, y: 0.3, equals: .red)
            assertPixel(image, x: 0.8, y: 0.8, equals: .red)
            assertPixel(image, x: 0.9, y: 0.8, equals: .blue)
        }
    }

    func testRotatedMaskClipsPhotoAndStrokesInsideItsRotatedEdge() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let red = try fixture(directory: directory, name: "red", solid: .red)
        let cell = CollageCell(rect: CGRect(x: 0.2, y: 0.25, width: 0.6, height: 0.3), photo: red,
                               transform: PhotoTransform(fit: .cover), angle: .pi / 2,
                               border: MaskBorder(width: 20, color: CanvasColor(red: 0, green: 1, blue: 0)))
        var draft = CollageDraft(title: "旋转蒙版", canvasSize: CGSize(width: 320, height: 320),
                                 cells: [cell], photos: [red], targetCount: 1)
        draft.background.color = CanvasColor(red: 0, green: 1, blue: 1)
        let result = try await CollageExporter.render(draft: draft, metadata: MetadataChoice())
        defer { try? FileManager.default.removeItem(at: result.directory) }
        for candidate in result.candidates {
            let image = try decode(candidate.url)
            assertPixel(image, x: 0.5, y: 0.4, equals: .red)
            assertPixel(image, x: 0.38, y: 0.4, equals: .green)
            assertPixel(image, x: 0.5, y: 0.135, equals: .green)
            assertPixel(image, x: 0.32, y: 0.4, equals: .cyan)
        }

        draft.cells[0].photo = nil
        let empty = try await CollageExporter.render(draft: draft, metadata: MetadataChoice())
        defer { try? FileManager.default.removeItem(at: empty.directory) }
        let image = try decode(empty.candidates[1].url)
        assertPixel(image, x: 0.5, y: 0.4, equals: .cyan)
        assertPixel(image, x: 0.38, y: 0.4, equals: .green)
    }

    func testRotatedMaskOutsideItsUnrotatedFrameKeepsPhotoOnCanvas() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let red = try fixture(directory: directory, name: "red", solid: .red)
        let canvas = CGSize(width: 400, height: 200)
        let requested = CGRect(x: 0.35, y: -0.4, width: 0.6, height: 0.3)
        let angle = Double.pi / 2
        let rect = CollageGeometry.boundedMaskRect(requested, shape: .rectangle, canvas: canvas, angle: angle)
        XCTAssertEqual(rect, requested)
        var cell = CollageCell(rect: rect, photo: red, angle: angle)
        let frame = CollageGeometry.frame(cell: cell, canvas: canvas, gap: 0)
        let canvasRect = CGRect(origin: .zero, size: canvas)
        XCTAssertFalse(frame.intersects(canvasRect))
        cell.transform = CollageGeometry.boundedTransform(
            PhotoTransform(angle: .pi / 5, zoom: 0.25, offset: CGSize(width: -8, height: 8)),
            source: red.pixelSize, cell: frame.size,
            visibleRect: canvasRect.offsetBy(dx: -frame.minX, dy: -frame.minY), maskAngle: angle)
        XCTAssertGreaterThan(cell.transform.offset.width, 0.1)

        let draft = CollageDraft(title: "部分可见", canvasSize: canvas, cells: [cell], photos: [], targetCount: 1)
        let result = try await CollageExporter.render(draft: draft, metadata: MetadataChoice())
        defer { try? FileManager.default.removeItem(at: result.directory) }
        let image = try decode(result.candidates[2].url)
        let redPixelCount = stride(from: 0, to: image.bytes.count, by: 4).reduce(into: 0) { count, index in
            if image.bytes[index] > 180, image.bytes[index + 1] < 75, image.bytes[index + 2] < 75 { count += 1 }
        }
        XCTAssertGreaterThan(redPixelCount, 15)
    }

    func testBackgroundPhotoEmptyMasksAndOverlappingDrawOrder() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let red = try fixture(directory: directory, name: "red", solid: .red)
        let blue = try fixture(directory: directory, name: "blue", solid: .blue)
        let unused = try fixture(directory: directory, name: "unused", solid: .green)
        var draft = CollageDraft(title: "背景", canvasSize: CGSize(width: 320, height: 240),
                                 cells: [CollageCell(rect: CGRect(x: 0, y: 0, width: 1, height: 1), photo: red,
                                                     transform: PhotoTransform(fit: .cover)),
                                         CollageCell(rect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5),
                                                     shape: .ellipse, photo: blue, transform: PhotoTransform(fit: .cover)),
                                         CollageCell(rect: CGRect(x: 0, y: 0, width: 1, height: 1))],
                                 photos: [red, unused], targetCount: 3)
        draft.background = CanvasBackground(color: CanvasColor(red: 1, green: 1, blue: 0), photo: blue)
        XCTAssertEqual(draft.usedPhotos.map(\.id), [red.id, blue.id])
        XCTAssertEqual(draft.metadataPhotos.map(\.id), [red.id, unused.id, blue.id])
        let layered = try await CollageExporter.render(draft: draft, metadata: MetadataChoice())
        defer { try? FileManager.default.removeItem(at: layered.directory) }
        let layers = try decode(layered.candidates[1].url)
        assertPixel(layers, x: 0.1, y: 0.1, equals: .red)
        assertPixel(layers, x: 0.5, y: 0.5, equals: .blue)
        assertPixel(layers, x: 0.27, y: 0.27, equals: .red)

        draft.cells.removeFirst()
        let background = try await CollageExporter.render(draft: draft, metadata: MetadataChoice())
        defer { try? FileManager.default.removeItem(at: background.directory) }
        for candidate in background.candidates {
            let image = try decode(candidate.url)
            assertPixel(image, x: 0.1, y: 0.1, equals: .blue)
            assertPixel(image, x: 0.5, y: 0.5, equals: .blue)
        }

        draft.cells = []
        draft.background.transform.zoom = 0.5
        let transformed = try await CollageExporter.render(draft: draft, metadata: MetadataChoice())
        defer { try? FileManager.default.removeItem(at: transformed.directory) }
        let image = try decode(transformed.candidates[1].url)
        assertPixel(image, x: 0.1, y: 0.1, equals: .yellow)
        assertPixel(image, x: 0.5, y: 0.3, equals: .blue)
        assertPixel(image, x: 0.5, y: 0.8, equals: .yellow)

        draft.background.photo = nil
        let blank = try await CollageExporter.render(draft: draft, metadata: MetadataChoice())
        defer { try? FileManager.default.removeItem(at: blank.directory) }
        assertPixel(try decode(blank.candidates[1].url), x: 0.5, y: 0.5, equals: .yellow)
    }

    func testUnifiedLayerOrderChangesWhichKindAppearsOnTopInEveryJPEG() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let quarters = try fixture(directory: directory, name: "free-photo")
        let blue = try fixture(directory: directory, name: "masked-photo", solid: .blue)
        let unused = try fixture(directory: directory, name: "unused", solid: .green)
        let cell = CollageCell(rect: CGRect(x: 0.15, y: 0.1, width: 0.7, height: 0.8), photo: blue,
                               transform: PhotoTransform(fit: .cover))
        let image = CollageImageLayer(photo: quarters, size: CGSize(width: 180, height: 80), angle: .pi / 2)
        let text = CollageTextLayer(text: "MMMMM", fontSize: 26, isBold: true, angle: .pi / 2, scale: 1.7)
        let canvas = CGSize(width: 320, height: 320)
        var draft = CollageDraft(title: "三种图层", canvasSize: canvas, cells: [cell], photos: [unused, unused],
                                 targetCount: 1, textLayers: [text], imageLayers: [image])
        XCTAssertEqual(draft.orderedLayerIDs, [cell.id, image.id, text.id])
        XCTAssertEqual(draft.usedPhotos.map(\.id), [blue.id, quarters.id])
        XCTAssertEqual(draft.metadataPhotos.map(\.id), [unused.id, blue.id, quarters.id])

        // Ignore stale/duplicate IDs and append omitted layers; the cell ends up topmost.
        draft.layerOrder = [UUID(), text.id, image.id, text.id, image.id]
        XCTAssertEqual(draft.orderedLayerIDs, [text.id, image.id, cell.id])
        let maskOnTop = try await CollageExporter.render(draft: draft, metadata: MetadataChoice())
        defer { try? FileManager.default.removeItem(at: maskOnTop.directory) }
        for candidate in maskOnTop.candidates {
            let pixels = try decode(candidate.url)
            assertPixel(pixels, x: 0.5, y: 0.28, equals: .blue)
            XCTAssertNil(darkBounds(in: pixels))
        }

        draft.layerOrder = [text.id, cell.id, image.id]
        let imageOnTop = try await CollageExporter.render(draft: draft, metadata: MetadataChoice())
        defer { try? FileManager.default.removeItem(at: imageOnTop.directory) }
        for candidate in imageOnTop.candidates {
            let pixels = try decode(candidate.url)
            assertPixel(pixels, x: 0.56, y: 0.28, equals: .red)
            assertPixel(pixels, x: 0.44, y: 0.72, equals: .yellow)
            assertPixel(pixels, x: 0.72, y: 0.5, equals: .blue)
            XCTAssertNil(darkBounds(in: pixels))
        }

        draft.layerOrder = [cell.id, image.id, text.id]
        let textOnTop = try await CollageExporter.render(draft: draft, metadata: MetadataChoice())
        defer { try? FileManager.default.removeItem(at: textOnTop.directory) }
        let intrinsic = CollageTextRenderer.size(of: text, canvasSize: canvas)
        let frame = CollageTextRenderer.frame(of: text, canvasSize: canvas)
        XCTAssertEqual(frame.width, intrinsic.width * 1.7, accuracy: 0.001)
        XCTAssertEqual(frame.height, intrinsic.height * 1.7, accuracy: 0.001)
        for candidate in textOnTop.candidates {
            let bounds = try XCTUnwrap(darkBounds(in: decode(candidate.url)))
            // Five wide glyphs are now a tall, enlarged band centered in the canvas.
            XCTAssertGreaterThan(bounds.height, bounds.width * 3)
            XCTAssertGreaterThan(bounds.height, intrinsic.width * 1.25)
            XCTAssertLessThanOrEqual(bounds.height, frame.width + 2) // allow JPEG ringing at the edge
            XCTAssertEqual(bounds.midX, canvas.width / 2, accuracy: 12)
            XCTAssertEqual(bounds.midY, canvas.height / 2, accuracy: 5)
        }
    }

    func testAllCandidatesHaveActualBytesAndIndependentWhitelistedMetadataSources() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try fixture(directory: directory, name: "source", orientation: 6)
        let other = try fixture(directory: directory, name: "other", solid: .cyan,
                                captureDate: "2024:06:07 08:09:10", latitude: 42.1, longitude: 13.4)
        let background = try fixture(directory: directory, name: "background", solid: .yellow,
                                     captureDate: "2023:01:02 03:04:05", latitude: 10.2, longitude: 20.3)
        let free = try fixture(directory: directory, name: "free", solid: .green,
                               captureDate: "2022:03:04 05:06:07", latitude: 32.6, longitude: 12.4)
        let missing = try fixture(directory: directory, name: "missing", solid: .blue,
                                  captureDate: nil, includeGPS: false)
        var draft = makeDraft([source, other])
        draft.cells[1].photo = nil // An unused imported source must still be selectable for metadata.
        draft.photos.append(missing)
        draft.background.photo = background
        draft.imageLayers = [CollageImageLayer(photo: free, size: CGSize(width: 80, height: 50))]
        let cases: [(choice: MetadataChoice, date: String?, latitude: Double?, longitude: Double?)] = [
            (MetadataChoice(), nil, nil, nil),
            (MetadataChoice(dateSourceID: source.id), "2025:02:03 04:05:06", nil, nil),
            (MetadataChoice(gpsSourceID: other.id), nil, 42.1, 13.4),
            (MetadataChoice(dateSourceID: source.id, gpsSourceID: other.id), "2025:02:03 04:05:06", 42.1, 13.4),
            (MetadataChoice(dateSourceID: other.id, gpsSourceID: source.id), "2024:06:07 08:09:10", 31.2, 121.5),
            (MetadataChoice(dateSourceID: background.id, gpsSourceID: background.id), "2023:01:02 03:04:05", 10.2, 20.3),
            (MetadataChoice(dateSourceID: free.id, gpsSourceID: free.id), "2022:03:04 05:06:07", 32.6, 12.4),
            (MetadataChoice(dateSourceID: missing.id, gpsSourceID: missing.id), nil, nil, nil)
        ]
        for item in cases {
            let result = try await CollageExporter.render(draft: draft, metadata: item.choice)
            defer { try? FileManager.default.removeItem(at: result.directory) }
            XCTAssertEqual(result.candidates.map(\.name), ["精简", "均衡", "高清"])
            XCTAssertEqual(result.candidates.count, 3)
            XCTAssertFalse(result.downscaled)
            XCTAssertEqual(result.pixelSize, draft.canvasSize)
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
                XCTAssertEqual(date, item.date)
                XCTAssertNil(exif?[kCGImagePropertyExifUserComment as String])
                let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
                XCTAssertNil(tiff?[kCGImagePropertyTIFFMake as String])
                XCTAssertNil(tiff?[kCGImagePropertyTIFFModel as String])
                let gps = properties[kCGImagePropertyGPSDictionary as String] as? [String: Any]
                if let latitude = item.latitude, let longitude = item.longitude {
                    XCTAssertEqual((gps?[kCGImagePropertyGPSLatitude as String] as? NSNumber)?.doubleValue ?? -1,
                                   latitude, accuracy: 0.0001)
                    XCTAssertEqual((gps?[kCGImagePropertyGPSLongitude as String] as? NSNumber)?.doubleValue ?? -1,
                                   longitude, accuracy: 0.0001)
                    XCTAssertNil(gps?[kCGImagePropertyGPSProcessingMethod as String])
                } else {
                    XCTAssertNil(gps)
                }
            }
        }
    }

    func testNativeCanvasDimensionsIgnorePhotoTransformsAndOnlyCapLongEdge() throws {
        let photo = PhotoInput(id: UUID(), url: URL(fileURLWithPath: "/unused"), assetIdentifier: nil,
                               pixelSize: CGSize(width: 4000, height: 4000), thumbnail: UIImage(), captureDate: nil, gps: nil)
        var draft = makeDraft([photo, photo])
        draft.canvasSize = CGSize(width: 8192, height: 4096)
        XCTAssertEqual(try CollageExporter.dimensions(for: draft).size, CGSize(width: 4096, height: 2048))
        XCTAssertTrue(try CollageExporter.dimensions(for: draft).downscaled)
        draft.cells[0].transform = PhotoTransform(angle: .pi / 3, zoom: 1000,
                                                 offset: CGSize(width: -300, height: 200))
        XCTAssertEqual(try CollageExporter.dimensions(for: draft).size, CGSize(width: 4096, height: 2048))
        draft.canvasSize = CGSize(width: 23, height: 17)
        XCTAssertEqual(try CollageExporter.dimensions(for: draft).size, CGSize(width: 23, height: 17))
        XCTAssertFalse(try CollageExporter.dimensions(for: draft).downscaled)
        draft.cells = []
        draft.photos = []
        XCTAssertEqual(try CollageExporter.dimensions(for: draft).size, CGSize(width: 23, height: 17))
        draft.canvasSize.width = .nan
        XCTAssertThrowsError(try CollageExporter.dimensions(for: draft))
    }

    func testTextMovementIsRelativeToDisplayedCanvasAndCannotDisappear() {
        var layer = CollageTextLayer(text: "文字", fontSize: 24)
        let origin = layer.center
        layer.move(from: origin, translation: CGSize(width: 30, height: -20),
                   displayedCanvas: CGSize(width: 300, height: 200))
        XCTAssertEqual(layer.center.x, 0.6, accuracy: 0.0001)
        XCTAssertEqual(layer.center.y, 0.4, accuracy: 0.0001)
        // Every update uses the gesture's starting center, not the previous update.
        layer.move(from: origin, translation: CGSize(width: 60, height: -40),
                   displayedCanvas: CGSize(width: 300, height: 200))
        XCTAssertEqual(layer.center.x, 0.7, accuracy: 0.0001)
        XCTAssertEqual(layer.center.y, 0.3, accuracy: 0.0001)
        layer.move(from: origin, translation: CGSize(width: 10_000, height: -10_000),
                   displayedCanvas: CGSize(width: 300, height: 200))
        XCTAssertEqual(layer.center, CGPoint(x: 1, y: 0))
    }

    func testMultipleStyledTextLayersMatchSharedPreviewPlacementInEveryJPEG() async throws {
        var draft = CollageDraft(title: "文字", canvasSize: CGSize(width: 400, height: 300),
                                 cells: [], photos: [], targetCount: 0)
        draft.textLayers = [
            CollageTextLayer(text: "Hello\n世界", center: CGPoint(x: 0.28, y: 0.3), fontSize: 36,
                             style: .serif, isBold: true, color: CanvasColor(red: 1, green: 0, blue: 0)),
            CollageTextLayer(text: "MixPhoto", center: CGPoint(x: 0.65, y: 0.76), fontSize: 28,
                             style: .monospaced, color: CanvasColor(red: 0, green: 0, blue: 1))
        ]
        let result = try await CollageExporter.render(draft: draft, metadata: MetadataChoice())
        defer { try? FileManager.default.removeItem(at: result.directory) }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let preview = UIGraphicsImageRenderer(size: draft.canvasSize, format: format).image { renderer in
            UIColor.white.setFill()
            renderer.fill(CGRect(origin: .zero, size: draft.canvasSize))
            for layer in draft.textLayers {
                let frame = CollageTextRenderer.frame(of: layer, canvasSize: draft.canvasSize)
                let context = renderer.cgContext
                context.saveGState()
                context.translateBy(x: frame.minX, y: frame.minY)
                CollageTextRenderer.layout(of: layer, canvasSize: draft.canvasSize).draw(context: context)
                context.restoreGState()
            }
        }
        let previewImage = try XCTUnwrap(preview.cgImage)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8,
                                            bytesPerRow: 400 * 4, space: space,
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(previewImage, in: CGRect(origin: .zero, size: draft.canvasSize))
        let data = try XCTUnwrap(context.data)
        let expected = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: 400 * 300 * 4))
        let frames = draft.textLayers.map { CollageTextRenderer.frame(of: $0, canvasSize: draft.canvasSize) }
        for candidate in result.candidates {
            let actual = try decode(candidate.url)
            XCTAssertEqual(actual.width, 400)
            XCTAssertEqual(actual.height, 300)
            var coloredPixels = [0, 0]
            var greenTotal = [0, 0]
            for y in 1..<299 {
                for x in 1..<399 {
                    let index = (y * 400 + x) * 4
                    let isRed = expected[index] > 220 && expected[index + 1] < 35 && expected[index + 2] < 35
                    let isBlue = expected[index] < 35 && expected[index + 1] < 35 && expected[index + 2] > 220
                    guard isRed || isBlue else { continue }
                    let colorIndex = isRed ? 0 : 1
                    XCTAssertTrue(frames[colorIndex].contains(CGPoint(x: x, y: y)))
                    // JPEG chroma subsampling mixes a thin stroke with its white neighbors.
                    // Require the right hue per pixel and the intended saturation across each glyph run.
                    greenTotal[colorIndex] += Int(actual.bytes[index + 1])
                    if isRed {
                        XCTAssertGreaterThan(actual.bytes[index], actual.bytes[index + 2])
                    } else {
                        XCTAssertGreaterThan(actual.bytes[index + 2], actual.bytes[index])
                    }
                    coloredPixels[colorIndex] += 1
                }
            }
            XCTAssertGreaterThan(coloredPixels[0], 100, "Red text coverage in \(candidate.name)")
            XCTAssertGreaterThan(coloredPixels[1], 100, "Blue text coverage in \(candidate.name)")
            for i in coloredPixels.indices {
                XCTAssertLessThan(Double(greenTotal[i]) / Double(max(1, coloredPixels[i]) * 255), 0.15)
            }
        }

        draft.textLayers[0].text = "改字"
        draft.textLayers[0].style = .rounded
        draft.textLayers[0].fontSize = 48
        XCTAssertNotEqual(CollageTextRenderer.frame(of: draft.textLayers[0], canvasSize: draft.canvasSize), frames[0])
        draft.textLayers.removeAll()
        let deleted = try await CollageExporter.render(draft: draft, metadata: MetadataChoice())
        defer { try? FileManager.default.removeItem(at: deleted.directory) }
        let blank = try decode(deleted.candidates[1].url)
        for frame in frames {
            assertPixel(blank, x: frame.midX / 400, y: frame.midY / 300,
                        equals: RGB(r: 1, g: 1, b: 1))
        }
    }

    func testTextLayoutWrapsAndScalesWithNativeCanvas() throws {
        let layer = CollageTextLayer(text: "Multiple lines of wrapped text with 中文", fontSize: 40,
                                     style: .rounded, isBold: true)
        let canvas = CGSize(width: 240, height: 400)
        let size = CollageTextRenderer.size(of: layer, canvasSize: canvas)
        XCTAssertLessThanOrEqual(size.width, ceil(canvas.width * 0.9))
        XCTAssertGreaterThan(size.height, layer.fontSize * 2)
        var pinned = layer
        pinned.wrapWidth = CollageTextRenderer.wrappingWidth(of: layer, canvasSize: canvas)
        let extended = CGSize(width: 1_000, height: canvas.height)
        XCTAssertEqual(CollageTextRenderer.size(of: pinned, canvasSize: extended), size)
        XCTAssertLessThan(CollageTextRenderer.size(of: layer, canvasSize: extended).height, size.height)
        let frame = CollageTextRenderer.frame(of: layer, canvasSize: canvas)
        XCTAssertEqual(frame.midX, 120, accuracy: 0.001)
        XCTAssertEqual(frame.midY, 200, accuracy: 0.001)
        var draft = CollageDraft(title: "无效文字", canvasSize: canvas, cells: [], photos: [], targetCount: 0)
        draft.textLayers = [layer]
        draft.textLayers[0].scale = 0
        XCTAssertThrowsError(try CollageExporter.dimensions(for: draft))
        draft.textLayers[0].scale = 1
        draft.textLayers[0].fontSize = .nan
        XCTAssertThrowsError(try CollageExporter.dimensions(for: draft))
    }

    private func makeDraft(_ photos: [PhotoInput]) -> CollageDraft {
        let cells = photos.enumerated().map { index, photo in
            CollageCell(rect: CGRect(x: Double(index) / Double(photos.count), y: 0,
                                    width: 1 / Double(photos.count), height: 1),
                        photo: photo, transform: PhotoTransform(fit: .cover))
        }
        return CollageDraft(title: "测试双列", canvasSize: CGSize(width: 200, height: 160),
                            cells: cells, photos: photos, targetCount: photos.count)
    }

    private func fixtureDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ImagingTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func fixture(directory: URL, name: String, orientation: Int = 1, solid: RGB? = nil,
                         captureDate: String? = "2025:02:03 04:05:06",
                         latitude: Double = 31.2, longitude: Double = 121.5, includeGPS: Bool = true) throws -> PhotoInput {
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
        var properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 1.0,
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "PrivateMaker", kCGImagePropertyTIFFModel: "PrivateModel"]
        ]
        var exif: [CFString: Any] = [kCGImagePropertyExifUserComment: "private comment"]
        if let captureDate { exif[kCGImagePropertyExifDateTimeOriginal] = captureDate }
        properties[kCGImagePropertyExifDictionary] = exif
        if includeGPS {
            properties[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: latitude, kCGImagePropertyGPSLatitudeRef: "N",
                                                        kCGImagePropertyGPSLongitude: longitude, kCGImagePropertyGPSLongitudeRef: "E",
                                                        kCGImagePropertyGPSProcessingMethod: "private method"]
        }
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

    private func darkBounds(in image: Pixels) -> CGRect? {
        var left = image.width, right = -1, top = image.height, bottom = -1
        // Only the center is under test; exclude JPEG ringing at the mask's outer edge.
        for y in (image.height / 6)..<(image.height * 5 / 6) {
            for x in (image.width / 4)..<(image.width * 3 / 4) {
                let index = (y * image.width + x) * 4
                guard image.bytes[index] < 55, image.bytes[index + 1] < 55, image.bytes[index + 2] < 55 else { continue }
                left = min(left, x); right = max(right, x)
                top = min(top, y); bottom = max(bottom, y)
            }
        }
        guard right >= left, bottom >= top else { return nil }
        return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }

    private func assertPixel(_ image: Pixels, x: Double, y: Double, equals expected: RGB,
                             file: StaticString = #filePath, line: UInt = #line) {
        let color = pixel(image, x: x, y: y)
        XCTAssertEqual(color.r, expected.r, accuracy: 0.18, file: file, line: line)
        XCTAssertEqual(color.g, expected.g, accuracy: 0.18, file: file, line: line)
        XCTAssertEqual(color.b, expected.b, accuracy: 0.18, file: file, line: line)
    }
}
