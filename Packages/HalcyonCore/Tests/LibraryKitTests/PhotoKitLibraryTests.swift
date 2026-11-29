import Photos
import XCTest
@testable import LibraryKit

/// Pure helpers of PhotoKitLibrary; the PhotoKit calls themselves need a real library.
final class PhotoKitLibraryTests: XCTestCase {
    func test_primaryResource_prefersEditedRender() {
        XCTAssertEqual(PhotoKitLibrary.primaryResourceIndex([.photo, .adjustmentData, .fullSizePhoto], for: .image), 2)
        XCTAssertEqual(PhotoKitLibrary.primaryResourceIndex([.photo, .pairedVideo], for: .image), 0)
        XCTAssertEqual(PhotoKitLibrary.primaryResourceIndex([.video, .fullSizeVideo], for: .video), 1)
        XCTAssertEqual(PhotoKitLibrary.primaryResourceIndex([.video], for: .video), 0)
    }

    func test_primaryResource_noFallbackToOtherTypes() {
        XCTAssertNil(PhotoKitLibrary.primaryResourceIndex([.adjustmentData, .pairedVideo], for: .image))
        XCTAssertNil(PhotoKitLibrary.primaryResourceIndex([.photo], for: .video))
        XCTAssertNil(PhotoKitLibrary.primaryResourceIndex([], for: .image))
    }

    func test_hasAdjustments_fromResourceTypes() {
        XCTAssertFalse(PhotoKitLibrary.hasAdjustments([.photo, .pairedVideo]))
        XCTAssertTrue(PhotoKitLibrary.hasAdjustments([.photo, .fullSizePhoto]))
        XCTAssertTrue(PhotoKitLibrary.hasAdjustments([.photo, .adjustmentData]))
        XCTAssertTrue(PhotoKitLibrary.hasAdjustments([.video, .fullSizeVideo]))
    }
}
