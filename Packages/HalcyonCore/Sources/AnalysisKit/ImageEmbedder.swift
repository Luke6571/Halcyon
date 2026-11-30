import CoreGraphics
import Foundation

/// Turns an image into a fixed-size, L2-normalised embedding vector.
public protocol ImageEmbedder: Sendable {
    /// Stable identifier of the model; stored with embeddings so stale ones can be detected.
    var identifier: String { get }
    var dimension: Int { get }
    func embed(_ image: CGImage) throws -> [Float]
}

public enum EmbeddingMath {
    /// Returns `v` scaled to unit length (unchanged when it is all zeros).
    public static func normalized(_ v: [Float]) -> [Float] {
        let length = v.reduce(Float(0)) { $0 + $1 * $1 }.squareRoot()
        guard length > 0 else { return v }
        return v.map { $0 / length }
    }

    /// Cosine similarity; 0 when the lengths differ or either vector is zero.
    public static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in a.indices {
            dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i]
        }
        let denominator = na.squareRoot() * nb.squareRoot()
        return denominator > 0 ? dot / denominator : 0
    }

    /// Packs floats as little-endian IEEE half-precision values.
    public static func float16Data(_ v: [Float]) -> Data {
        var data = Data(capacity: v.count * 2)
        for value in v {
            let bits = Float16(value).bitPattern
            data.append(UInt8(truncatingIfNeeded: bits))
            data.append(UInt8(truncatingIfNeeded: bits >> 8))
        }
        return data
    }

    /// Inverse of `float16Data`; nil when the byte count is odd.
    public static func floats(fromFloat16 data: Data) -> [Float]? {
        guard data.count % 2 == 0 else { return nil }
        let bytes = [UInt8](data)
        return stride(from: 0, to: bytes.count, by: 2).map { i in
            let bits = UInt16(bytes[i]) | (UInt16(bytes[i + 1]) << 8)
            return Float(Float16(bitPattern: bits))
        }
    }
}
