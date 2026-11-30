import CryptoKit
import XCTest
@testable import LibraryKit

final class HashingRequestTests: XCTestCase {
    private final class Log: @unchecked Sendable {
        private let l = NSLock()
        private var r: [String] = [], c: [Int32] = []
        func resumed(_ s: String) { l.withLock { r.append(s) } }
        func cancelled(_ id: Int32) { l.withLock { c.append(id) } }
        var resumes: [String] { l.withLock { r } }
        var cancels: [Int32] { l.withLock { c } }
    }

    private static func describe(_ r: Result<Data, Error>) -> String {
        switch r {
        case .success(let d): "ok:\(d.count)"
        case .failure(let e): e is CancellationError ? "cancelled" : "error"
        }
    }

    func test_cancel_resumesOnce_laterCompletionIgnored() {
        let log = Log()
        let req = HashingRequest { log.cancelled($0) }
        XCTAssertTrue(req.attach { log.resumed(Self.describe($0)) })
        req.started(5)
        req.update(Data([1, 2]))
        req.cancel()
        req.update(Data([3]))
        req.complete(error: nil)
        req.cancel()
        XCTAssertEqual(log.resumes, ["cancelled"])
        XCTAssertEqual(log.cancels.first, 5)
    }

    func test_cancelBeforeAttach() {
        let log = Log()
        let req = HashingRequest { log.cancelled($0) }
        req.cancel()
        XCTAssertFalse(req.attach { log.resumed(Self.describe($0)) })
        XCTAssertEqual(log.resumes, ["cancelled"])
    }

    func test_completion_hashesChunks() {
        let log = Log()
        let req = HashingRequest { log.cancelled($0) }
        XCTAssertTrue(req.attach { log.resumed(Self.describe($0)) })
        req.started(1)
        req.update(Data([1])); req.update(Data([2]))
        req.complete(error: nil)
        XCTAssertEqual(log.resumes, ["ok:32"])
    }

    func test_timeoutRace_returnsNilAfterTimeout() async {
        // Fake operation that never completes on its own; only onTimeout (request.cancel) resumes it.
        let request = ImageRequest { _ in }
        let start = Date()
        let result: CGImage? = await PhotoKitLibrary.race(
            timeout: 0.2,
            operation: {
                await withCheckedContinuation { (c: CheckedContinuation<CGImage?, Never>) in
                    _ = request.attach { c.resume(returning: $0) }
                }
            },
            onTimeout: { request.cancel() })
        XCTAssertNil(result)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.19)
    }
}
