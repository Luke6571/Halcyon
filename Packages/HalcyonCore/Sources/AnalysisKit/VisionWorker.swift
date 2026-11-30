import CoreGraphics
import Foundation

/// Runs the synchronous image analysis (Vision feature print + dHash) on its own
/// `OperationQueue`, never on a Swift concurrency cooperative thread.
///
/// Vision's `perform` blocks its calling thread while internal work runs on other threads;
/// doing that on the cooperative pool can starve the pool and deadlock.
public final class VisionWorker: Sendable {
    private let queue: OperationQueue
    private let printer = FeaturePrinter()

    public init(maxConcurrent: Int = 4) {
        let queue = OperationQueue()
        queue.name = "com.halcyon.vision-worker"
        queue.maxConcurrentOperationCount = max(1, maxConcurrent)
        queue.qualityOfService = .userInitiated
        self.queue = queue
    }

    /// Computes the feature print and dHash of `image`.
    ///
    /// Cancelling the calling task before the work has started throws `CancellationError`
    /// and the work never runs; once started, the work completes normally.
    public func analyse(_ image: CGImage) async throws -> (featurePrint: FeaturePrint, dHash: UInt64) {
        try Task.checkCancellation()
        let job = Job()
        let printer = self.printer
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Output, any Error>) in
                let operation = BlockOperation {
                    guard let continuation = job.claimForRun() else { return }
                    continuation.resume(with: Result {
                        let fp = try printer.featurePrint(for: image)
                        return (featurePrint: fp, dHash: PerceptualHash.dHash(image))
                    })
                }
                if job.install(continuation, operation) {
                    queue.addOperation(operation)
                }
            }
        } onCancel: {
            job.cancel()
        }
    }

    typealias Output = (featurePrint: FeaturePrint, dHash: UInt64)

    /// Decides, under a lock, which side resumes the continuation: the operation (when it
    /// starts) or cancellation (only before the operation has started). Exactly one does.
    private final class Job: @unchecked Sendable {
        private enum State {
            case idle
            case waiting(CheckedContinuation<Output, any Error>, Operation)
            case running
            case cancelled
        }
        private let lock = NSLock()
        private var state = State.idle

        /// Returns false (after resuming with `CancellationError`) if cancellation came first.
        func install(_ c: CheckedContinuation<Output, any Error>, _ op: Operation) -> Bool {
            lock.lock()
            guard case .idle = state else {
                lock.unlock()
                c.resume(throwing: CancellationError())
                return false
            }
            state = .waiting(c, op)
            lock.unlock()
            return true
        }

        func claimForRun() -> CheckedContinuation<Output, any Error>? {
            lock.lock()
            defer { lock.unlock() }
            guard case let .waiting(c, _) = state else { return nil }
            state = .running
            return c
        }

        func cancel() {
            lock.lock()
            switch state {
            case .idle:
                state = .cancelled
                lock.unlock()
            case let .waiting(c, op):
                state = .cancelled
                lock.unlock()
                op.cancel()
                c.resume(throwing: CancellationError())
            case .running, .cancelled:
                lock.unlock()
            }
        }
    }
}
