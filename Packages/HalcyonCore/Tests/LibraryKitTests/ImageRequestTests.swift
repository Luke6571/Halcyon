import CoreGraphics
import XCTest
@testable import LibraryKit

final class ImageRequestTests: XCTestCase {
    private final class Log: @unchecked Sendable {
        private let l = NSLock()
        private var r: [Bool] = [], c: [Int32] = []
        func resumed(_ hasImage: Bool) { l.withLock { r.append(hasImage) } }
        func cancelled(_ id: Int32) { l.withLock { c.append(id) } }
        var resumes: [Bool] { l.withLock { r } }
        var cancels: [Int32] { l.withLock { c } }
    }

    private func image() -> CGImage {
        CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    }

    func test_cancel_resumesNilOnce_andLaterDeliverIgnored() {
        let log = Log()
        let req = ImageRequest { log.cancelled($0) }
        XCTAssertTrue(req.attach { log.resumed($0 != nil) })
        req.started(7)
        req.cancel()
        req.deliver(image())
        req.cancel()
        XCTAssertEqual(log.resumes, [false])
        XCTAssertEqual(log.cancels.first, 7)
    }

    func test_cancelBeforeAttach_resumesNilAndDoesNotStart() {
        let log = Log()
        let req = ImageRequest { log.cancelled($0) }
        req.cancel()
        XCTAssertFalse(req.attach { log.resumed($0 != nil) })
        XCTAssertEqual(log.resumes, [false])
    }

    func test_secondDeliverIgnored() {
        let log = Log()
        let req = ImageRequest { log.cancelled($0) }
        _ = req.attach { log.resumed($0 != nil) }
        req.started(3)
        req.deliver(image(), stopRequest: true)
        req.deliver(nil)
        XCTAssertEqual(log.resumes, [true])
        XCTAssertEqual(log.cancels, [3])
    }
}
