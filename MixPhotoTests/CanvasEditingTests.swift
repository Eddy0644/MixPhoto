import UIKit
import XCTest
@testable import MixPhoto

final class CanvasEditingTests: XCTestCase {
    func testEachEdgeTranslatesNativeLayersWithoutResizingThem() {
        let original = makeDraft()
        let cases: [(UIEdgeInsets, CGSize, CGPoint)] = [
            (UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0), CGSize(width: 1000, height: 520), CGPoint(x: 0, y: 20)),
            (UIEdgeInsets(top: 0, left: 30, bottom: 0, right: 0), CGSize(width: 1030, height: 500), CGPoint(x: 30, y: 0)),
            (UIEdgeInsets(top: 0, left: 0, bottom: -40, right: 0), CGSize(width: 1000, height: 460), .zero),
            (UIEdgeInsets(top: 0, left: 0, bottom: 0, right: -50), CGSize(width: 950, height: 500), .zero)
        ]
        for (insets, expectedSize, shift) in cases {
            var draft = original
            CanvasEditing.resize(&draft, insets: insets)
            XCTAssertEqual(draft.canvasSize, expectedSize)
            assertNativeGeometry(of: draft, matches: original, shift: shift)
        }
    }

    func testSymmetricResizeAddsEveryEdgeAndCanBeReversed() {
        let original = makeDraft()
        var draft = original
        CanvasEditing.resize(&draft, insets: UIEdgeInsets(top: 50, left: 100, bottom: 50, right: 100))
        XCTAssertEqual(draft.canvasSize, CGSize(width: 1200, height: 600))
        assertNativeGeometry(of: draft, matches: original, shift: CGPoint(x: 100, y: 50))

        CanvasEditing.resize(&draft, insets: UIEdgeInsets(top: -50, left: -100, bottom: -50, right: -100))
        XCTAssertEqual(draft.canvasSize, original.canvasSize)
        assertNativeGeometry(of: draft, matches: original, shift: .zero)
    }

    func testCropKeepsOffCanvasContentAndCanBeReversed() {
        let original = makeDraft()
        var draft = original
        CanvasEditing.resize(&draft, insets: UIEdgeInsets(top: -140, left: -250, bottom: 20, right: 30))
        XCTAssertLessThan(draft.cells[0].rect.minX, 0)
        XCTAssertLessThan(draft.textLayers[0].center.y, 0)
        assertNativeGeometry(of: draft, matches: original, shift: CGPoint(x: -250, y: -140))

        CanvasEditing.resize(&draft, insets: UIEdgeInsets(top: 140, left: 250, bottom: -20, right: -30))
        XCTAssertEqual(draft.canvasSize, original.canvasSize)
        assertNativeGeometry(of: draft, matches: original, shift: .zero)
    }

    func testLimitsApplyOnlyEffectiveInsetAndReversalMovesImmediately() {
        let original = makeDraft()
        var draft = original
        CanvasEditing.resize(&draft, insets: UIEdgeInsets(top: 0, left: -2_000, bottom: 0, right: 0))
        XCTAssertEqual(draft.canvasSize.width, 64)
        assertNativeGeometry(of: draft, matches: original, shift: CGPoint(x: -936, y: 0))

        CanvasEditing.resize(&draft, insets: UIEdgeInsets(top: 0, left: 1, bottom: 0, right: 0))
        XCTAssertEqual(draft.canvasSize.width, 65)
        assertNativeGeometry(of: draft, matches: original, shift: CGPoint(x: -935, y: 0))

        draft = original
        CanvasEditing.resize(&draft, insets: UIEdgeInsets(top: 40_000, left: 40_000, bottom: 40_000, right: 40_000))
        XCTAssertEqual(draft.canvasSize, CGSize(width: 32_768, height: 32_768))
        assertNativeGeometry(of: draft, matches: original,
                             shift: CGPoint(x: (32_768 - 1000) / 2, y: (32_768 - 500) / 2))
    }

    func testNonFiniteInsetsAreIgnoredWithoutDroppingOtherEdges() {
        let original = makeDraft()
        var draft = original
        CanvasEditing.resize(&draft, insets: UIEdgeInsets(top: .nan, left: -.infinity, bottom: .infinity, right: 50))
        XCTAssertEqual(draft.canvasSize, CGSize(width: 1050, height: 500))
        assertNativeGeometry(of: draft, matches: original, shift: .zero)
    }

    func testHorizontalResizePreservesLongTextWrapping() {
        var draft = makeDraft()
        draft.textLayers[0].text = String(repeating: "Words long enough to wrap. ", count: 12)
        let textSize = CollageTextRenderer.size(of: draft.textLayers[0], canvasSize: draft.canvasSize)

        CanvasEditing.resize(&draft, insets: UIEdgeInsets(top: 30, left: 0, bottom: 10, right: 0))
        XCTAssertNil(draft.textLayers[0].wrapWidth)

        CanvasEditing.resize(&draft, insets: UIEdgeInsets(top: 0, left: 0, bottom: 0, right: -600))
        XCTAssertEqual(draft.textLayers[0].wrapWidth, 900)
        XCTAssertEqual(CollageTextRenderer.size(of: draft.textLayers[0], canvasSize: draft.canvasSize), textSize)

        CanvasEditing.resize(&draft, insets: UIEdgeInsets(top: 0, left: 300, bottom: 0, right: 0))
        XCTAssertEqual(draft.textLayers[0].wrapWidth, 900)
        XCTAssertEqual(CollageTextRenderer.size(of: draft.textLayers[0], canvasSize: draft.canvasSize), textSize)
    }

    func testMaskScalingAtEitherLimitKeepsCenterAndAspectAndReversesImmediately() {
        let original = CGRect(x: 0.15, y: 0.25, width: 0.6, height: 0.2)
        let largest = CanvasEditing.scaledMaskRect(original, by: 100)
        XCTAssertEqual(largest.width, 2, accuracy: 0.000001)
        let atLargest = CanvasEditing.scaledMaskRect(largest, by: 1.2)
        XCTAssertEqual(atLargest.width, 2, accuracy: 0.000001)
        let shrinking = CanvasEditing.scaledMaskRect(atLargest, by: 0.99)
        XCTAssertEqual(shrinking.width, 1.98, accuracy: 0.000001)

        let smallest = CanvasEditing.scaledMaskRect(original, by: 0.001)
        XCTAssertEqual(smallest.height, 0.04, accuracy: 0.000001)
        let atSmallest = CanvasEditing.scaledMaskRect(smallest, by: 0.9)
        XCTAssertEqual(atSmallest.height, 0.04, accuracy: 0.000001)
        let growing = CanvasEditing.scaledMaskRect(atSmallest, by: 1.1)
        XCTAssertEqual(growing.height, 0.044, accuracy: 0.000001)

        for rect in [largest, atLargest, shrinking, smallest, atSmallest, growing] {
            assertPoint(CGPoint(x: rect.midX, y: rect.midY), equals: CGPoint(x: original.midX, y: original.midY))
            XCTAssertEqual(rect.width / rect.height, original.width / original.height, accuracy: 0.000001)
        }
    }

    func testMaskEdgeResizeChangesOneDimensionAndKeepsTheOppositeEdgeFixed() {
        typealias Handle = TransformSelectionGeometry.Handle
        let original = CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.375)
        let canvas = CGSize(width: 600, height: 400)
        // Include tangential motion, which must not affect the result, for every moved edge.
        let cases: [(dragged: Handle, fixed: Handle, delta: CGPoint, normal: CGPoint, size: CGSize)] = [
            (.edgeLeft, .edgeRight, CGPoint(x: -30, y: 17), CGPoint(x: -30, y: 0), CGSize(width: 0.55, height: 0.375)),
            (.edgeRight, .edgeLeft, CGPoint(x: 30, y: 17), CGPoint(x: 30, y: 0), CGSize(width: 0.55, height: 0.375)),
            (.edgeTop, .edgeBottom, CGPoint(x: 17, y: -20), CGPoint(x: 0, y: -20), CGSize(width: 0.5, height: 0.425)),
            (.edgeBottom, .edgeTop, CGPoint(x: 17, y: 20), CGPoint(x: 0, y: 20), CGSize(width: 0.5, height: 0.425)),
        ]
        for angle in [0, Double.pi / 3] {
            let rotation = CGAffineTransform(rotationAngle: CGFloat(angle))
            func midpoint(of edge: Handle, in rect: CGRect) -> CGPoint {
                let geometry = TransformSelectionGeometry(size: CGSize(width: rect.width * canvas.width,
                                                                        height: rect.height * canvas.height), angle: angle)
                let offset = geometry.offset(of: edge)
                return CGPoint(x: rect.midX * canvas.width + offset.x, y: rect.midY * canvas.height + offset.y)
            }

            for test in cases {
                let delta = test.delta.applying(rotation)
                let result = CanvasEditing.resizedMaskRect(original, edge: test.dragged,
                                                           delta: CGSize(width: delta.x, height: delta.y), canvas: canvas, angle: angle)
                XCTAssertEqual(result.width, test.size.width, accuracy: 0.000001)
                XCTAssertEqual(result.height, test.size.height, accuracy: 0.000001)
                assertPoint(midpoint(of: test.fixed, in: result), equals: midpoint(of: test.fixed, in: original))
                let before = midpoint(of: test.dragged, in: original)
                let motion = test.normal.applying(rotation)
                assertPoint(midpoint(of: test.dragged, in: result), equals: CGPoint(x: before.x + motion.x, y: before.y + motion.y))
            }
        }
    }

    func testMaskEdgeResizeStopsAtLimitsWithoutDisplacingTheFixedEdge() {
        let original = CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.375)
        let canvas = CGSize(width: 600, height: 400)
        let largest = CanvasEditing.resizedMaskRect(original, edge: .edgeLeft, delta: CGSize(width: -2000, height: 0),
                                                    canvas: canvas, angle: 0)
        XCTAssertEqual(largest.width, 2, accuracy: 0.000001)
        XCTAssertEqual(largest.maxX, original.maxX, accuracy: 0.000001)
        let shrinking = CanvasEditing.resizedMaskRect(largest, edge: .edgeLeft, delta: CGSize(width: 12, height: 0),
                                                      canvas: canvas, angle: 0)
        XCTAssertEqual(shrinking.width, 1.98, accuracy: 0.000001)
        XCTAssertEqual(shrinking.maxX, original.maxX, accuracy: 0.000001)

        let smallest = CanvasEditing.resizedMaskRect(original, edge: .edgeBottom, delta: CGSize(width: 0, height: -2000),
                                                     canvas: canvas, angle: 0)
        XCTAssertEqual(smallest.height, 0.04, accuracy: 0.000001)
        XCTAssertEqual(smallest.minY, original.minY, accuracy: 0.000001)
        let growing = CanvasEditing.resizedMaskRect(smallest, edge: .edgeBottom, delta: CGSize(width: 0, height: 20),
                                                    canvas: canvas, angle: 0)
        XCTAssertEqual(growing.height, 0.09, accuracy: 0.000001)
        XCTAssertEqual(growing.minY, original.minY, accuracy: 0.000001)
    }

    func testRotatedCornerPositionsAndLowerHandleFootprint() {
        let geometry = TransformSelectionGeometry(size: CGSize(width: 160, height: 100), angle: .pi / 2)
        assertPoint(geometry.offset(of: .topLeft), equals: CGPoint(x: 50, y: -80))
        assertPoint(geometry.offset(of: .topRight), equals: CGPoint(x: 50, y: 80))
        assertPoint(geometry.offset(of: .bottomRight), equals: CGPoint(x: -50, y: 80))
        assertPoint(geometry.offset(of: .bottomLeft), equals: CGPoint(x: -50, y: -80))
        assertPoint(geometry.lowerEdge, equals: CGPoint(x: -50, y: 0))
        assertPoint(geometry.offset(of: .rotation), equals: CGPoint(x: -84, y: 0))
        XCTAssertEqual(geometry.footprint.width, 212, accuracy: 0.000001)
        XCTAssertEqual(geometry.footprint.height, 204, accuracy: 0.000001)
        XCTAssertTrue(geometry.hitsBody(at: geometry.lowerEdge))
        XCTAssertTrue(geometry.hitsBody(at: .zero))
        XCTAssertFalse(geometry.hitsBody(at: CGPoint(x: 80, y: 0)))
    }

    func testRotatedEdgeHandlesHitOnlyWhenVisibleAndNearest() {
        typealias Handle = TransformSelectionGeometry.Handle
        let geometry = TransformSelectionGeometry(size: CGSize(width: 80, height: 60), angle: .pi / 2)
        let expected: [(Handle, CGPoint)] = [
            (.edgeLeft, CGPoint(x: 0, y: -40)), (.edgeRight, CGPoint(x: 0, y: 40)),
            (.edgeTop, CGPoint(x: 30, y: 0)), (.edgeBottom, CGPoint(x: -30, y: 0)),
        ]
        for (handle, point) in expected {
            assertPoint(geometry.offset(of: handle), equals: point)
            XCTAssertEqual(geometry.hitHandle(at: point, includesEdges: true), handle)
            XCTAssertNil(geometry.hitHandle(at: point, includesEdges: false))
        }
        let nearEdge = CGPoint(x: 12, y: -40), nearCorner = CGPoint(x: 18, y: -40)
        XCTAssertEqual(geometry.hitHandle(at: nearEdge, includesEdges: true), .edgeLeft)
        XCTAssertEqual(geometry.hitHandle(at: nearCorner, includesEdges: true), .topLeft)
        XCTAssertEqual(geometry.hitHandle(at: nearEdge, includesEdges: false), .topLeft)
    }

    func testRotatedBodyDoesNotClaimTheWholeSelectionFootprint() {
        let geometry = TransformSelectionGeometry(size: CGSize(width: 100, height: 60), angle: .pi / 4)
        let outside = CGPoint(x: 46, y: -46)
        XCTAssertLessThan(abs(outside.x), geometry.footprint.width / 2)
        XCTAssertLessThan(abs(outside.y), geometry.footprint.height / 2)
        XCTAssertTrue(geometry.hitsBody(at: .zero))
        XCTAssertFalse(geometry.hitsBody(at: outside))
        XCTAssertNil(geometry.hitHandle(at: outside, includesEdges: true))
    }

    func testSelectionInteriorPathUsesScreenAxesAndDoesNotRestrictOutline() {
        let geometry = TransformSelectionGeometry(size: CGSize(width: 120, height: 100), angle: .pi / 2)
        let path = CGPath(ellipseIn: CGRect(x: 7, y: 17, width: 16, height: 16), transform: nil)
        XCTAssertTrue(geometry.hitsBody(at: CGPoint(x: 15, y: 25), interactionPath: path))
        XCTAssertFalse(geometry.hitsBody(at: CGPoint(x: -25, y: 15), interactionPath: path))
        XCTAssertFalse(geometry.hitsBody(at: .zero, interactionPath: path))
        XCTAssertTrue(geometry.hitsBody(at: geometry.lowerEdge, interactionPath: path))

        let widerPath = CGPath(rect: CGRect(x: -100, y: -100, width: 200, height: 200), transform: nil)
        XCTAssertFalse(geometry.hitsBody(at: CGPoint(x: 60, y: 0), interactionPath: widerPath))
    }

    func testEveryRotatedCornerScalesAboutTheWindowCenter() {
        let center = CGPoint(x: 263, y: 417)
        let geometry = TransformSelectionGeometry(size: CGSize(width: 120, height: 80), angle: .pi / 3)
        for handle in TransformSelectionGeometry.Handle.allCases where handle != .rotation && !handle.isEdge {
            let vector = geometry.offset(of: handle)
            let corner = CGPoint(x: center.x + vector.x, y: center.y + vector.y)
            let previous = CGPoint(x: corner.x + 10, y: corner.y - 8)
            let outward = CGPoint(x: previous.x + vector.x / 4, y: previous.y + vector.y / 4)
            let tangent = CGPoint(x: previous.x - vector.y / 4, y: previous.y + vector.x / 4)
            XCTAssertEqual(TransformSelectionGeometry.scaleDelta(from: previous, to: outward, center: center, corner: corner),
                           1.25, accuracy: 0.000001)
            XCTAssertEqual(TransformSelectionGeometry.scaleDelta(from: previous, to: tangent, center: center, corner: corner),
                           1, accuracy: 0.000001)
            // At the zoom limit the corner stays put, but the last touch sample still advances.
            XCTAssertEqual(TransformSelectionGeometry.scaleDelta(from: outward, to: previous, center: center, corner: corner),
                           0.75, accuracy: 0.000001)
        }
    }

    func testRotationWrapsAcrossAngleSeamInEitherDirection() {
        let center = CGPoint(x: 175, y: 240)
        func point(_ angle: CGFloat) -> CGPoint {
            CGPoint(x: center.x + cos(angle) * 80, y: center.y + sin(angle) * 80)
        }
        let previous = point(.pi - 0.05), current = point(-.pi + 0.05)
        XCTAssertEqual(TransformSelectionGeometry.rotationDelta(from: previous, to: current, center: center), 0.1, accuracy: 0.000001)
        XCTAssertEqual(TransformSelectionGeometry.rotationDelta(from: current, to: previous, center: center), -0.1, accuracy: 0.000001)
        XCTAssertEqual(TransformSelectionGeometry.rotationDelta(from: center, to: previous, center: center), 0)
    }

    private func makeDraft() -> CollageDraft {
        let photo = PhotoInput(id: UUID(), url: URL(fileURLWithPath: "/unused"), assetIdentifier: nil,
                               pixelSize: CGSize(width: 900, height: 400), thumbnail: UIImage(), captureDate: nil, gps: nil)
        var cell = CollageCell(rect: CGRect(x: 0.1, y: 0.3, width: 0.4, height: 0.5), shape: .ellipse, photo: photo,
                               transform: PhotoTransform(angle: 0.3, zoom: 1.5, offset: CGSize(width: 0.1, height: -0.2)))
        cell.angle = 0.2
        cell.border = MaskBorder(width: 8)
        var image = CollageImageLayer(photo: photo, size: CGSize(width: 200, height: 80))
        image.center = CGPoint(x: 0.8, y: 0.6)
        image.angle = 0.4
        var text = CollageTextLayer(text: "测试", center: CGPoint(x: 0.2, y: 0.1), fontSize: 48)
        text.scale = 1.4
        text.angle = 0.5
        var draft = CollageDraft(title: "画布", canvasSize: CGSize(width: 1000, height: 500),
                                 cells: [cell], photos: [photo], targetCount: 1)
        draft.imageLayers = [image]
        draft.textLayers = [text]
        draft.layerOrder = [text.id, cell.id, image.id]
        return draft
    }

    private func assertNativeGeometry(of draft: CollageDraft, matches original: CollageDraft, shift: CGPoint,
                                      file: StaticString = #filePath, line: UInt = #line) {
        let before = CollageGeometry.frame(cell: original.cells[0], canvas: original.canvasSize, gap: original.gap)
        let after = CollageGeometry.frame(cell: draft.cells[0], canvas: draft.canvasSize, gap: draft.gap)
        assertPoint(after.origin, equals: CGPoint(x: before.minX + shift.x, y: before.minY + shift.y), file: file, line: line)
        XCTAssertEqual(after.width, before.width, accuracy: 0.000001, file: file, line: line)
        XCTAssertEqual(after.height, before.height, accuracy: 0.000001, file: file, line: line)
        XCTAssertEqual(draft.cells[0].shape, original.cells[0].shape, file: file, line: line)
        XCTAssertEqual(draft.cells[0].transform, original.cells[0].transform, file: file, line: line)
        XCTAssertEqual(draft.cells[0].angle, original.cells[0].angle, file: file, line: line)
        XCTAssertEqual(draft.cells[0].border, original.cells[0].border, file: file, line: line)
        XCTAssertEqual(draft.imageLayers[0].size, original.imageLayers[0].size, file: file, line: line)
        XCTAssertEqual(draft.imageLayers[0].angle, original.imageLayers[0].angle, file: file, line: line)
        XCTAssertEqual(draft.textLayers[0].fontSize, original.textLayers[0].fontSize, file: file, line: line)
        XCTAssertEqual(draft.textLayers[0].scale, original.textLayers[0].scale, file: file, line: line)
        XCTAssertEqual(draft.textLayers[0].angle, original.textLayers[0].angle, file: file, line: line)
        XCTAssertEqual(draft.layerOrder, original.layerOrder, file: file, line: line)

        func pixels(_ center: CGPoint, in size: CGSize) -> CGPoint {
            CGPoint(x: center.x * size.width, y: center.y * size.height)
        }
        let originalImage = pixels(original.imageLayers[0].center, in: original.canvasSize)
        let originalText = pixels(original.textLayers[0].center, in: original.canvasSize)
        assertPoint(pixels(draft.imageLayers[0].center, in: draft.canvasSize),
                    equals: CGPoint(x: originalImage.x + shift.x, y: originalImage.y + shift.y), file: file, line: line)
        assertPoint(pixels(draft.textLayers[0].center, in: draft.canvasSize),
                    equals: CGPoint(x: originalText.x + shift.x, y: originalText.y + shift.y), file: file, line: line)
    }

    private func assertPoint(_ point: CGPoint, equals expected: CGPoint,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(point.x, expected.x, accuracy: 0.000001, file: file, line: line)
        XCTAssertEqual(point.y, expected.y, accuracy: 0.000001, file: file, line: line)
    }
}
