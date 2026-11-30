import Foundation

/// Thrown by `withTimeout` when the body does not finish in time.
public struct TimeoutError: Error, Sendable, CustomStringConvertible {
    public let seconds: Double
    public init(seconds: Double) { self.seconds = seconds }
    public var description: String { "Timed out after \(seconds) s" }
}

/// Runs `body` and throws `TimeoutError` if it has not finished after `seconds`.
///
/// The deadline is watched by a dedicated thread, not by a Swift task or a GCD global queue,
/// so it still fires when the cooperative thread pool is starved. On timeout the body's task is
/// cancelled and left behind. If the caller cannot even be resumed within a grace period (the
/// pool is starved), the process traps with a message instead of hanging forever.
public func withTimeout<T: Sendable>(
    _ seconds: Double,
    _ body: @escaping @Sendable () async throws -> T
) async throws -> T {
    let once = ResumeOnce<T>()
    let work = Task { try await body() }
    let watchdog = Thread {
        guard once.finished.wait(timeout: .now() + seconds) == .timedOut,
              once.resume(with: .failure(TimeoutError(seconds: seconds))) else { return }
        FileHandle.standardError.write(Data("withTimeout: exceeded \(seconds) s\n".utf8))
        work.cancel()
        if once.acknowledged.wait(timeout: .now() + 10) == .timedOut {
            fatalError("withTimeout: exceeded \(seconds) s and the caller could not be resumed (cooperative pool starved?)")
        }
    }
    watchdog.start()
    defer { once.acknowledged.signal() }
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
            once.install(continuation)
            Task {
                let result = await work.result
                if once.resume(with: result) { once.finished.signal() }
            }
        }
    } onCancel: {
        work.cancel()
    }
}

/// Resumes a continuation at most once, whichever side gets there first.
private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    let finished = DispatchSemaphore(value: 0)
    let acknowledged = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, any Error>?
    private var pending: Result<T, any Error>?
    private var done = false

    func install(_ c: CheckedContinuation<T, any Error>) {
        lock.lock()
        if let pending {
            self.pending = nil
            lock.unlock()
            c.resume(with: pending)
            return
        }
        continuation = c
        lock.unlock()
    }

    /// Returns true when this call won the race.
    func resume(with result: Result<T, any Error>) -> Bool {
        lock.lock()
        guard !done else { lock.unlock(); return false }
        done = true
        if let c = continuation {
            continuation = nil
            lock.unlock()
            c.resume(with: result)
        } else {
            pending = result
            lock.unlock()
        }
        return true
    }
}
