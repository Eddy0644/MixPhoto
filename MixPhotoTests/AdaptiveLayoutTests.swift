import XCTest
import UIKit
@testable import MixPhoto

final class AdaptiveLayoutTests: XCTestCase {
    private func photo(_ width: CGFloat, _ height: CGFloat) -> PhotoInput {
        PhotoInput(id: UUID(), url: URL(fileURLWithPath: "/unused"), assetIdentifier: nil,
                   pixelSize: CGSize(width: width, height: height), thumbnail: UIImage(), captureDate: nil, gps: nil)
    }

    func testTwoScreenshotsUseMinimumSourceWidthAndHeightPlusGap() throws {
        let template = try XCTUnwrap(TemplateLibrary.builtins.first { $0.id == "rows-2" })
        let draft = AdaptiveLayout.makeDraft(template: template, photos: [photo(1080, 2400), photo(1170, 2532)])
        XCTAssertEqual(draft.canvasSize, CGSize(width: 2182, height: 2400))
        let left = CollageGeometry.frame(cell: draft.cells[0], canvas: draft.canvasSize, gap: draft.gap)
        let right = CollageGeometry.frame(cell: draft.cells[1], canvas: draft.canvasSize, gap: draft.gap)
        XCTAssertEqual(left.width, 1080, accuracy: 0.00001)
        XCTAssertEqual(right.width, 1080, accuracy: 0.00001)
        XCTAssertEqual(left.height, 2400, accuracy: 0.00001)
        XCTAssertEqual(right.minX - left.maxX, 22, accuracy: 0.00001)
        XCTAssertEqual(draft.cells[0].photo?.id, draft.photos[0].id)
    }

    func testImportedSimpleRowsAndColumnsAlsoAdapt() throws {
        var template = try TemplateLibrary.decodeTemplate(Data(TemplateLibrary.example.utf8))
        let photos = [photo(800, 1600), photo(900, 1800)]
        let horizontal = AdaptiveLayout.makeDraft(template: template, photos: photos)
        XCTAssertEqual(horizontal.canvasSize, CGSize(width: 1616, height: 1600))
        template.cells = [[0,0,1,0.5],[0,0.5,1,0.5]]
        let vertical = AdaptiveLayout.makeDraft(template: template, photos: photos)
        XCTAssertEqual(vertical.canvasSize, CGSize(width: 800, height: 3216))
        let bottom = CollageGeometry.frame(cell: vertical.cells[1], canvas: vertical.canvasSize, gap: vertical.gap)
        XCTAssertEqual(bottom.minY, 1616, accuracy: 0.00001)
    }

    func testEveryCuratedTemplateProducesFiniteEditableMasks() throws {
        for template in TemplateLibrary.builtins {
            let photos = (0..<template.cells.count).map { _ in photo(1080, 2400) }
            let draft = AdaptiveLayout.makeDraft(template: template, photos: photos)
            XCTAssertGreaterThan(draft.canvasSize.width, 0)
            XCTAssertGreaterThan(draft.canvasSize.height, 0)
            XCTAssertTrue(draft.canvasSize.width.isFinite && draft.canvasSize.height.isFinite)
            XCTAssertEqual(draft.cells.count, photos.count)
            for cell in draft.cells {
                let frame = CollageGeometry.frame(cell: cell, canvas: draft.canvasSize, gap: draft.gap)
                XCTAssertGreaterThan(frame.width, 0)
                XCTAssertGreaterThan(frame.height, 0)
                XCTAssertFalse(cell.shape.path(in: frame).isEmpty)
            }
        }
    }

    func testPinchAndRotationKeepTheCentroidPhotoPointAnchored() {
        let cell = CGSize(width: 240, height: 320)
        let initial = PhotoTransform(angle: 0.3, zoom: 1.2, offset: CGSize(width: 0.1, height: -0.2))
        let before = CGPoint(x: 63, y: 122), after = CGPoint(x: 80, y: 114)
        let updated = CollageGeometry.applyingGesture(to: initial, previous: before, current: after,
                                                       scale: 1.5, rotation: 0.4, cell: cell)
        func imagePoint(_ point: CGPoint, _ transform: PhotoTransform) -> CGPoint {
            let x = point.x - cell.width / 2 - transform.offset.width * cell.width
            let y = point.y - cell.height / 2 - transform.offset.height * cell.height
            let cosine = CGFloat(cos(transform.angle)), sine = CGFloat(sin(transform.angle))
            return CGPoint(x: (x * cosine + y * sine) / transform.zoom,
                           y: (-x * sine + y * cosine) / transform.zoom)
        }
        let originalPoint = imagePoint(before, initial), anchoredPoint = imagePoint(after, updated)
        XCTAssertEqual(originalPoint.x, anchoredPoint.x, accuracy: 0.000001)
        XCTAssertEqual(originalPoint.y, anchoredPoint.y, accuracy: 0.000001)
        XCTAssertEqual(updated.zoom, 1.8, accuracy: 0.000001)
    }

    func testIncrementalInputReversesImmediatelyAtPanAndZoomBounds() {
        let source = CGSize(width: 200, height: 200), cell = source
        var transform = CollageGeometry.boundedTransform(PhotoTransform(offset: CGSize(width: 100, height: 0)),
                                                          source: source, cell: cell)
        let boundary = transform.offset.width
        XCTAssertGreaterThan(boundary, 0)
        XCTAssertLessThan(boundary, 1)
        let outward = CollageGeometry.applyingGesture(to: transform, previous: .zero, current: CGPoint(x: 80, y: 0),
                                                       scale: 1, rotation: 0, cell: cell)
        transform = CollageGeometry.boundedTransform(outward, source: source, cell: cell)
        XCTAssertEqual(transform.offset.width, boundary, accuracy: 0.00001)
        let inward = CollageGeometry.applyingGesture(to: transform, previous: CGPoint(x: 80, y: 0), current: CGPoint(x: 78, y: 0),
                                                      scale: 1, rotation: 0, cell: cell)
        transform = CollageGeometry.boundedTransform(inward, source: source, cell: cell)
        XCTAssertEqual(transform.offset.width, boundary - 0.01, accuracy: 0.00001)
        for (limit, outwardScale, inwardScale) in [(8.0, 2.0, 0.99), (0.1, 0.5, 1.01)] {
            let initial = PhotoTransform(zoom: limit)
            let blocked = CollageGeometry.applyingGesture(to: initial, previous: CGPoint(x: 25, y: 40),
                                                           current: CGPoint(x: 25, y: 40), scale: outwardScale, rotation: 0, cell: cell)
            XCTAssertEqual(blocked.zoom, limit)
            XCTAssertEqual(blocked.offset, .zero)
            let reversed = CollageGeometry.applyingGesture(to: blocked, previous: .zero, current: .zero,
                                                            scale: inwardScale, rotation: 0, cell: cell)
            XCTAssertEqual(reversed.zoom, limit * inwardScale, accuracy: 0.000001)
        }
    }

    func testAllMaskKindsRetainActualPhotoVisibilityAtExtremeTransforms() {
        let source = CGSize(width: 400, height: 240), cell = CGSize(width: 200, height: 180)
        // Neither polygon contains the bounding-box center; checking only bounding boxes loses photos.
        let shapes: [MaskShape] = [.rectangle, .rounded, .ellipse,
            MaskShape(kind: .polygon, points: [[0, 0], [0.4, 0], [0, 0.4]]),
            MaskShape(kind: .polygon, points: [[0, 0], [1, 0], [1, 0.2], [0.2, 0.2], [0.2, 0.8], [1, 0.8], [1, 1], [0, 1]])]
        for shape in shapes {
            for zoom in [0.000001, 0.1, 8, 1000000] {
                let requested = PhotoTransform(angle: 29.4, zoom: zoom, offset: CGSize(width: 100, height: -100))
                let bounded = CollageGeometry.boundedTransform(requested, source: source, cell: cell, shape: shape)
                XCTAssertTrue(CollageGeometry.zoomRange.contains(bounded.zoom))
                XCTAssertGreaterThan(visiblePhotoSamples(bounded, source: source, cell: cell, shape: shape), 0,
                                     "\(shape.kind), \(zoom)")
                let repeated = CollageGeometry.boundedTransform(bounded, source: source, cell: cell, shape: shape)
                XCTAssertEqual(repeated.offset.width, bounded.offset.width, accuracy: 0.00001)
                XCTAssertEqual(repeated.offset.height, bounded.offset.height, accuracy: 0.00001)
            }
        }
    }

    func testMaskMoveAndResizeRebaseAtTheirLimits() {
        let initial = CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)
        var moved = CollageGeometry.boundedMaskRect(initial.offsetBy(dx: 100, dy: 0), shape: .ellipse)
        let boundary = moved.minX
        moved = CollageGeometry.boundedMaskRect(moved.offsetBy(dx: 0.1, dy: 0), shape: .ellipse)
        XCTAssertEqual(moved.minX, boundary, accuracy: 0.00001)
        moved = CollageGeometry.boundedMaskRect(moved.offsetBy(dx: -0.01, dy: 0), shape: .ellipse)
        XCTAssertEqual(moved.minX, boundary - 0.01, accuracy: 0.00001)
        var resized = CollageGeometry.boundedMaskRect(CGRect(x: 0, y: 0, width: 100, height: -100), shape: .rectangle)
        XCTAssertEqual(resized.width, 2)
        XCTAssertEqual(resized.height, 0.04)
        resized.size.width -= 0.01
        resized.size.height += 0.01
        resized = CollageGeometry.boundedMaskRect(resized, shape: .rectangle)
        XCTAssertEqual(resized.width, 1.99)
        XCTAssertEqual(resized.height, 0.05)
        let inverted = CollageGeometry.boundedMaskRect(CGRect(x: 0.2, y: 0.3, width: -100, height: -100), shape: .rectangle)
        XCTAssertEqual(inverted.origin, CGPoint(x: 0.2, y: 0.3))
        XCTAssertEqual(inverted.size, CGSize(width: 0.04, height: 0.04))
    }

    func testGeometryChangesAndPartiallyOffCanvasShapesRecoverPhoto() {
        let source = CGSize(width: 400, height: 240)
        let shapes: [MaskShape] = [.ellipse,
            MaskShape(kind: .polygon, points: [[0, 0], [0.4, 0], [0, 0.4]]),
            MaskShape(kind: .polygon, points: [[0, 0], [0.01, 0], [0, 0.01]])]
        for shape in shapes {
            for canvas in [CGSize(width: 320, height: 640), CGSize(width: 640, height: 240)] {
                let rect = CollageGeometry.boundedMaskRect(CGRect(x: 5, y: -5, width: 2, height: 2),
                                                          shape: shape, canvas: canvas, gap: 100)
                let cell = CollageCell(rect: rect, shape: shape)
                let frame = CollageGeometry.frame(cell: cell, canvas: canvas, gap: 100)
                let visible = frame.intersection(CGRect(origin: .zero, size: canvas)).offsetBy(dx: -frame.minX, dy: -frame.minY)
                let bounded = CollageGeometry.boundedTransform(PhotoTransform(angle: 1.2, zoom: 0.1, offset: CGSize(width: -8, height: 8)),
                                                               source: source, cell: frame.size, shape: shape, visibleRect: visible)
                XCTAssertGreaterThan(visiblePhotoSamples(bounded, source: source, cell: frame.size, shape: shape, visible: visible), 0)
                let minimum = CollageGeometry.boundedMaskRect(CGRect(x: -100, y: 100, width: 0.0001, height: 300), shape: shape)
                XCTAssertEqual(minimum.width, 0.04)
                XCTAssertEqual(minimum.height, 2)
            }
        }
    }

    private func visiblePhotoSamples(_ transform: PhotoTransform, source: CGSize, cell: CGSize,
                                     shape: MaskShape, visible: CGRect? = nil) -> Int {
        let geometry = CollageGeometry.placement(source: source, cell: cell, transform: transform)
        let path = shape.path(in: CGRect(origin: .zero, size: cell))
        let imageRect = CGRect(x: -geometry.imageSize.width / 2, y: -geometry.imageSize.height / 2,
                               width: geometry.imageSize.width, height: geometry.imageSize.height)
        let cosine = CGFloat(cos(geometry.angle)), sine = CGFloat(sin(geometry.angle))
        let region = (visible ?? CGRect(origin: .zero, size: cell)).intersection(path.boundingBoxOfPath)
        guard !region.isNull, region.width > 0, region.height > 0 else { return 0 }
        var samples = 0
        for row in 0..<200 {
            for column in 0..<200 {
                let point = CGPoint(x: region.minX + (CGFloat(column) + 0.5) * region.width / 200,
                                    y: region.minY + (CGFloat(row) + 0.5) * region.height / 200)
                guard path.contains(point) else { continue }
                let x = point.x - cell.width / 2 - geometry.offset.width
                let y = point.y - cell.height / 2 - geometry.offset.height
                if imageRect.contains(CGPoint(x: x * cosine + y * sine, y: -x * sine + y * cosine)) { samples += 1 }
            }
        }
        return samples
    }

    func testCustomDraftCanStartEmptyAndAssignIndependentMasks() {
        var draft = AdaptiveLayout.custom(count: 3)
        XCTAssertEqual(draft.canvasSize, CGSize(width: 3600, height: 3600))
        XCTAssertTrue(draft.cells.isEmpty)
        let source = photo(1080, 2400)
        draft.photos.append(source)
        draft.cells.append(CollageCell(rect: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4), shape: .ellipse, photo: source))
        draft.cells.append(CollageCell(rect: CGRect(x: 0.5, y: 0.3, width: 0.2, height: 0.2), photo: source))
        XCTAssertNotEqual(draft.cells[0].id, draft.cells[1].id)
        XCTAssertEqual(draft.usedPhotos.map(\.id), [source.id])
        draft.cells.removeAll()
        XCTAssertTrue(draft.usedPhotos.isEmpty)
        XCTAssertEqual(draft.metadataPhotos.map(\.id), [source.id])
    }
}
