import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Deterministic, in-code CGImage fixtures shared by AnalysisKit tests.
public enum FixtureImages {
    public static let defaultSize = 512

    /// Diagonal-free horizontal gradient, dark at left to bright at right.
    public static func gradient(size: Int = defaultSize) -> CGImage {
        makeImage(width: size, height: size) { x, _ in
            let v = UInt8(255 * x / max(size - 1, 1))
            return (v, v, v)
        }
    }

    /// Black/white checkerboard with `cells` cells per side.
    public static func checkerboard(size: Int = defaultSize, cells: Int = 8) -> CGImage {
        let cell = max(size / max(cells, 1), 1)
        return makeImage(width: size, height: size) { x, y in
            let v: UInt8 = ((x / cell) + (y / cell)) % 2 == 0 ? 255 : 0
            return (v, v, v)
        }
    }

    /// Photo-like content: a sum of seeded smooth gaussian blobs per channel plus mild noise.
    public static func noisePattern(size: Int = defaultSize, seed: UInt64 = 1) -> CGImage {
        var rng = SplitMix64(seed: seed)
        struct Blob { var cx, cy, radius, r, g, b: Double }
        let blobs = (0..<14).map { _ in
            Blob(cx: rng.unit() * Double(size), cy: rng.unit() * Double(size),
                 radius: (0.12 + rng.unit() * 0.25) * Double(size),
                 r: rng.unit() * 2 - 1, g: rng.unit() * 2 - 1, b: rng.unit() * 2 - 1)
        }
        var noise = [Double](repeating: 0, count: size * size)
        for i in noise.indices { noise[i] = (rng.unit() - 0.5) * 0.08 }
        func clamp(_ v: Double) -> UInt8 { UInt8(max(0, min(255, v * 255))) }
        return makeImage(width: size, height: size) { x, y in
            var r = 0.5, g = 0.5, b = 0.5
            for blob in blobs {
                let dx = Double(x) - blob.cx, dy = Double(y) - blob.cy
                let w = exp(-(dx * dx + dy * dy) / (2 * blob.radius * blob.radius))
                r += blob.r * w * 0.5; g += blob.g * w * 0.5; b += blob.b * w * 0.5
            }
            let n = noise[y * size + x]
            return (clamp(r + n), clamp(g + n), clamp(b + n))
        }
    }

    /// Uniform gray image (`gray` in 0...1).
    public static func solid(gray: Double, size: Int = defaultSize) -> CGImage {
        let v = UInt8(max(0, min(255, (gray * 255).rounded())))
        return makeImage(width: size, height: size) { _, _ in (v, v, v) }
    }

    /// Gaussian blur with the given radius (pixels), edges clamped, same size as the input.
    public static func blurred(_ image: CGImage, radius: Double) -> CGImage {
        let input = CIImage(cgImage: image).clampedToExtent()
        let blurred = input.applyingGaussianBlur(sigma: radius)
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        return CIContext().createCGImage(blurred, from: rect)!
    }

    /// Redraws the image at a new size with high-quality interpolation.
    public static func resized(_ image: CGImage, to size: CGSize) -> CGImage {
        let ctx = rgbaContext(width: Int(size.width), height: Int(size.height))
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(origin: .zero, size: size))
        return ctx.makeImage()!
    }

    /// Encodes as JPEG at `quality` (0...1) and decodes again.
    public static func jpegRoundTrip(_ image: CGImage, quality: Double) -> CGImage {
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        precondition(CGImageDestinationFinalize(dest))
        let source = CGImageSourceCreateWithData(data, nil)!
        return CGImageSourceCreateImageAtIndex(source, 0, nil)!
    }

    // MARK: - Helpers

    private static func rgbaContext(width: Int, height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    }

    private static func makeImage(width: Int, height: Int,
                                  pixel: (Int, Int) -> (UInt8, UInt8, UInt8)) -> CGImage {
        let ctx = rgbaContext(width: width, height: height)
        let buf = ctx.data!.assumingMemoryBound(to: UInt8.self)
        let stride = ctx.bytesPerRow
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b) = pixel(x, y)
                let o = y * stride + x * 4
                buf[o] = r; buf[o + 1] = g; buf[o + 2] = b; buf[o + 3] = 255
            }
        }
        return ctx.makeImage()!
    }
}

/// Small deterministic PRNG so fixtures are identical on every run.
struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// Uniform in [0, 1).
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}
