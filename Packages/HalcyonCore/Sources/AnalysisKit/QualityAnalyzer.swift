import CoreGraphics
import Foundation
import Vision

/// Extracts `QualitySignals` from a preview image. Synchronous and blocking (Vision):
/// call only from `VisionWorker`'s queue.
public struct QualityAnalyzer: Sendable {
    static let sharpnessLongSide = 256

    public init() {}

    public func signals(for image: CGImage) -> QualitySignals {
        var s = Self.pixelStats(image)
        applyVision(to: &s, image: image)
        return s
    }

    // MARK: - Pixel statistics

    private static func pixelStats(_ image: CGImage) -> QualitySignals {
        let longSide = max(image.width, image.height)
        let scale = Double(sharpnessLongSide) / Double(max(longSide, 1))
        let w = max(1, Int((Double(image.width) * scale).rounded()))
        let h = max(1, Int((Double(image.height) * scale).rounded()))
        var pixels = [UInt8](repeating: 0, count: w * h)
        let drawn = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else {
            return QualitySignals(sharpness: 0, meanLuma: 0, darkFraction: 0, brightFraction: 0)
        }

        var sum = 0.0, dark = 0, bright = 0
        for p in pixels {
            let l = Double(p) / 255
            sum += l
            if l < 0.06 { dark += 1 }
            if l > 0.97 { bright += 1 }
        }
        let n = Double(w * h)

        var sharpness = 0.0
        if w >= 3, h >= 3 {
            var lapSum = 0.0, lapSq = 0.0
            for y in 1..<(h - 1) {
                for x in 1..<(w - 1) {
                    let i = y * w + x
                    let lap = 4 * Double(pixels[i]) - Double(pixels[i - 1]) - Double(pixels[i + 1])
                        - Double(pixels[i - w]) - Double(pixels[i + w])
                    let v = lap / 255
                    lapSum += v
                    lapSq += v * v
                }
            }
            let m = Double((w - 2) * (h - 2))
            let mean = lapSum / m
            sharpness = max(0, lapSq / m - mean * mean)
        }
        return QualitySignals(sharpness: sharpness, meanLuma: sum / n,
                              darkFraction: Double(dark) / n, brightFraction: Double(bright) / n)
    }

    // MARK: - Vision

    private func applyVision(to s: inout QualitySignals, image: CGImage) {
        let aesthetics = VNCalculateImageAestheticsScoresRequest()
        let quality = VNDetectFaceCaptureQualityRequest()
        let landmarks = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        // perform throws if any request fails; the others may still have produced results.
        try? handler.perform([aesthetics, quality, landmarks])

        if let obs = aesthetics.results?.first {
            s.aesthetics = Double(obs.overallScore)
            s.isUtility = obs.isUtility
        }
        let qualities = (quality.results ?? []).compactMap { $0.faceCaptureQuality }.map(Double.init)
        let faces = landmarks.results ?? []
        s.faceCount = max(faces.count, qualities.count)
        s.faceQuality = qualities.isEmpty ? nil : qualities.reduce(0, +) / Double(qualities.count)

        let iw = CGFloat(image.width), ih = CGFloat(image.height)
        s.eyesClosedCount = faces.filter { face in
            guard let lm = face.landmarks, let l = lm.leftEye, let r = lm.rightEye else { return false }
            // Landmark points are normalized to the face box; scale to pixels to keep the aspect ratio.
            let fw = face.boundingBox.width * iw, fh = face.boundingBox.height * ih
            func px(_ r: VNFaceLandmarkRegion2D) -> [CGPoint] {
                r.normalizedPoints.map { CGPoint(x: $0.x * fw, y: $0.y * fh) }
            }
            return EyeOpenness.isClosed(left: px(l), right: px(r))
        }.count
    }
}
