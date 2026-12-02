import XCTest
@testable import LibraryKit

final class PhaseTimingTests: XCTestCase {
    func test_report_listsOnlySectionsThatRan() {
        XCTAssertEqual(PhaseTiming.report(photos: [PhaseTiming(name: "reading", seconds: 1.234)], videos: []),
                       "Photos\n  reading 1.23 s\n")
        XCTAssertEqual(PhaseTiming.report(photos: [], videos: [PhaseTiming(name: "poster", seconds: 0.5),
                                                               PhaseTiming(name: "sampling", seconds: 12)]),
                       "Videos\n  poster 0.50 s\n  sampling 12.00 s\n")
        XCTAssertEqual(PhaseTiming.report(photos: [PhaseTiming(name: "a", seconds: 1)],
                                          videos: [PhaseTiming(name: "b", seconds: 2)]),
                       "Photos\n  a 1.00 s\nVideos\n  b 2.00 s\n")
        XCTAssertEqual(PhaseTiming.report(photos: [], videos: []), "")
    }
}
