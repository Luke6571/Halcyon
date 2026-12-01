@preconcurrency import AVFoundation
import CoreGraphics
import Foundation

/// Extracts evenly spread frames from an `AVAsset`.
///
/// Generation is started from, and the blocking asset work happens on, its own `OperationQueue`,
/// never on the Swift concurrency cooperative pool. Bounded by a timeout and cancellable.
public struct FrameSample: Sendable {
    public var frames: [CGImage]
    /// True only when all `count` frames were extracted before the timeout.
    public var complete: Bool
    /// The asset itself cannot be read (load failed, no video track, zero duration, or every frame failed),
    /// as opposed to a timeout or cancellation. Retrying would not help.
    public var unreadable: Bool = false
}

public final class FrameSampler: Sendable {
    private let queue: OperationQueue

    public init() {
        let queue = OperationQueue()
        queue.name = "com.halcyon.frame-sampler"
        queue.maxConcurrentOperationCount = VideoThresholds.maxConcurrentSampling
        queue.qualityOfService = .utility
        self.queue = queue
    }

    /// `count` frames at the midpoints of `count` equal slices of the asset, each at most `maxPixel` on its
    /// long side. Returns `[]` when the asset is unreadable (no video track, zero duration, errors) and
    /// whatever was extracted when `timeout` expires (generation is then cancelled). Cancelling the
    /// calling task also cancels generation and returns what was extracted so far.
    public func sample(_ asset: AVAsset, count: Int, maxPixel: Int, timeout: TimeInterval = VideoThresholds.timeout) async throws -> FrameSample {
        guard count > 0, timeout > 0 else { return FrameSample(frames: [], complete: false) }
        try Task.checkCancellation()
        let box = Box(asset)
        let job = Job(count: count)
        let timer = Task {
            try? await Task.sleep(for: .seconds(timeout))
            job.finish()
        }
        defer { timer.cancel() }
        let frames = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<[CGImage], Never>) in
                job.install(continuation)
                // Property loading is async (and bounded by the job's timeout); generation then starts on the queue.
                Task { [queue] in
                    let loaded = try? await box.asset.load(.duration, .tracks)
                    guard let loaded, !job.isFinished else { job.finish(unreadable: loaded == nil); return }
                    let duration = loaded.0.seconds
                    let hasVideo = loaded.1.contains { $0.mediaType == .video }
                    queue.addOperation {
                        Self.start(box.asset, duration: hasVideo ? duration : 0, count: count, maxPixel: maxPixel, job: job)
                    }
                }
            }
        } onCancel: {
            job.finish()
        }
        try Task.checkCancellation()
        return FrameSample(frames: frames, complete: frames.count == count, unreadable: job.unreadable)
    }

    private final class Box: @unchecked Sendable {
        let asset: AVAsset
        init(_ asset: AVAsset) { self.asset = asset }
    }

    /// Runs on the sampler queue; the generator's callbacks then arrive on AVFoundation's own queues.
    private static func start(_ asset: AVAsset, duration: Double, count: Int, maxPixel: Int, job: Job) {
        guard !job.isFinished, duration.isFinite, duration > 0 else { job.finish(unreadable: true); return }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        let slice = duration / Double(count)
        // Half a slice either side: cheaper than frame-exact decoding, yet each frame stays inside its own
        // slice (an unbounded tolerance snaps every request to the nearest keyframe, often the first).
        let tolerance = CMTime(seconds: slice / 2, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let times = (0..<count).map { CMTime(seconds: (Double($0) + 0.5) * slice, preferredTimescale: 600) }
        job.setCancelAction { generator.cancelAllCGImageGeneration() }
        generator.generateCGImagesAsynchronously(forTimes: times.map { NSValue(time: $0) }) { requested, image, _, result, _ in
            guard let index = times.firstIndex(of: requested) else { job.record(index: nil, image: nil); return }
            job.record(index: index, image: result == .succeeded ? image : nil)
        }
    }

    /// Collects frames and resumes the continuation exactly once: when all callbacks have arrived, or on
    /// timeout / cancellation, whichever comes first.
    private final class Job: @unchecked Sendable {
        private let lock = NSLock()
        private let count: Int
        private var frames: [Int: CGImage] = [:]
        private var received = 0
        private var continuation: CheckedContinuation<[CGImage], Never>?
        private var done = false
        private var markedUnreadable = false
        private var cancelAction: (@Sendable () -> Void)?

        init(count: Int) { self.count = count }

        var unreadable: Bool { lock.lock(); defer { lock.unlock() }; return markedUnreadable }

        var isFinished: Bool { lock.lock(); defer { lock.unlock() }; return done }

        func install(_ c: CheckedContinuation<[CGImage], Never>) {
            lock.lock()
            if done { lock.unlock(); c.resume(returning: []); return }
            continuation = c
            lock.unlock()
        }

        func setCancelAction(_ action: @escaping @Sendable () -> Void) {
            lock.lock()
            if done { lock.unlock(); action(); return }
            cancelAction = action
            lock.unlock()
        }

        func record(index: Int?, image: CGImage?) {
            lock.lock()
            if let image, let index { frames[index] = image }
            received += 1
            let complete = received >= count
            let none = frames.isEmpty
            lock.unlock()
            if complete { finish(unreadable: none) }
        }

        func finish(unreadable: Bool = false) {
            lock.lock()
            guard !done else { lock.unlock(); return }
            done = true
            markedUnreadable = unreadable
            let c = continuation, cancel = cancelAction
            continuation = nil; cancelAction = nil
            let result = frames.sorted { $0.key < $1.key }.map(\.value)
            lock.unlock()
            cancel?()
            c?.resume(returning: result)
        }
    }
}
