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
