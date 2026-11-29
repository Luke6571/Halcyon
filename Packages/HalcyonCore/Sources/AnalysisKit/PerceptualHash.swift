import CoreGraphics

/// Cheap perceptual hashing used as a prefilter before feature-print comparison.
public enum PerceptualHash {
    private static let columns = 9
    private static let rows = 8

    /// 64-bit difference hash. The image is converted to grayscale and scaled to 9x8
    /// with high-quality interpolation. For each row and each of the 8 column pairs,
    /// the bit is set when pixel (x, y) is brighter than pixel (x+1, y).
    ///
    /// Bit order is row-major: bit 63 is row 0, column 0; bit 0 is row 7, column 7.
    public static func dHash(_ image: CGImage) -> UInt64 {
        var pixels = [UInt8](repeating: 0, count: columns * rows)
        let drawn = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(
                data: buf.baseAddress, width: columns, height: rows,
                bitsPerComponent: 8, bytesPerRow: columns,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: rows))
            return true
        }
        guard drawn else { return 0 }

        var hash: UInt64 = 0
        for y in 0..<rows {
            for x in 0..<(columns - 1) {
                hash <<= 1
                if pixels[y * columns + x] > pixels[y * columns + x + 1] { hash |= 1 }
            }
        }
        return hash
    }

    /// Number of differing bits between two hashes.
    public static func hamming(_ a: UInt64, _ b: UInt64) -> Int {
        (a ^ b).nonzeroBitCount
    }
}
