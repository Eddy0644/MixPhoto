import XCTest
@testable import MixPhoto

final class PhotosServiceTests: XCTestCase {
    func testDeletionOnlyIncludesAccessibleSelectedUniqueAssets() {
        XCTAssertEqual(PhotosService.candidateIdentifiers([nil, "a", "b", "a", "", "c"], accessible: ["a", "c", "unselected"]), ["a", "c"])
        XCTAssertEqual(PhotosService.candidateIdentifiers(["a"], accessible: []), [])
    }
}
