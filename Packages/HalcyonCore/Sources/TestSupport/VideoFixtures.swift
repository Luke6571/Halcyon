import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation

/// Tiny H.264 clips built from CGImages, for video pipeline tests.
public enum VideoFixtures {
    public enum FixtureError: Error { case writerFailed(String) }

    /// Writes one frame per `secondsPerFrame` (frame i at i * secondsPerFrame) as H.264 to `url`.
    public static func make(frames: [CGImage], secondsPerFrame: Double, to url: URL) async throws {
        guard let first = frames.first else { throw FixtureError.writerFailed("no frames") }
        try? FileManager.default.removeItem(at: url)
        let width = first.width, height = first.height
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            ])
        writer.add(input)
        guard writer.startWriting() else { throw FixtureError.writerFailed(writer.error?.localizedDescription ?? "start") }
        writer.startSession(atSourceTime: .zero)
        let timescale: CMTimeScale = 600
        for (i, image) in frames.enumerated() {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            let buffer = try pixelBuffer(from: image, width: width, height: height, pool: adaptor.pixelBufferPool)
            let time = CMTime(seconds: Double(i) * secondsPerFrame, preferredTimescale: timescale)
            guard adaptor.append(buffer, withPresentationTime: time) else {
                throw FixtureError.writerFailed(writer.error?.localizedDescription ?? "append")
            }
        }
        input.markAsFinished()
        // Gives the last frame its full duration.
        writer.endSession(atSourceTime: CMTime(seconds: Double(frames.count) * secondsPerFrame, preferredTimescale: timescale))
        await writer.finishWriting()
        guard writer.status == .completed else { throw FixtureError.writerFailed(writer.error?.localizedDescription ?? "finish") }
    }

    /// A clip of `seconds` length showing one flat gray frame (one frame per second).
    public static func solidClip(gray: Double, seconds: Double) async throws -> URL {
        let image = FixtureImages.solid(gray: gray, size: 64)
        return try await clip(of: Array(repeating: image, count: max(Int(seconds.rounded(.up)), 1)), seconds: seconds)
    }

    /// A clip that spreads `images` evenly over `seconds`, returned as a temp file URL.
    public static func clip(of images: [CGImage], seconds: Double) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fixture-\(UUID().uuidString).mp4")
        try await make(frames: images, secondsPerFrame: seconds / Double(max(images.count, 1)), to: url)
        return url
    }

    private static func pixelBuffer(from image: CGImage, width: Int, height: Int, pool: CVPixelBufferPool?) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) }
        if buffer == nil {
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
        }
        guard let buffer else { throw FixtureError.writerFailed("pixel buffer") }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw FixtureError.writerFailed("context") }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }
}
