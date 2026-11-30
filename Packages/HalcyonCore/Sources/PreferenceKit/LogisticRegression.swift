import Accelerate
import Foundation

/// Weighted, L2-regularised logistic regression on standardised features.
///
/// Minimises Σᵢ wᵢ·logloss(zᵢ, yᵢ) + λ/2·‖β‖² (the bias is not regularised) with L-BFGS,
/// deterministically. Standardisation uses the weighted mean and standard deviation of the training
/// set, so a sample with weight 2 is exactly equivalent to the same sample given twice.
public struct LogisticRegression: Sendable {
    static let maxIterations = 500
    static let gradientTolerance = 1e-4

    /// Coefficients folded back onto raw features: z = intercept + Σ coefficients[j]·v[j].
    let coefficients: [Double]
    let intercept: Double
    public let mean: [Float]
    public let std: [Float]

    /// - Parameters:
    ///   - x: rows of equal length (the feature dimension).
    ///   - y: targets in 0...1.
    ///   - fitBias: when false there is no intercept and features are only scaled (not centred), so a
    ///     zero vector always maps to probability 0.5.
    public static func fit(x: [[Float]], y: [Float], weights: [Float], lambda: Float, fitBias: Bool)
        -> LogisticRegression {
        precondition(x.count == y.count && x.count == weights.count, "x, y and weights must align")
        let n = x.count
        let d = x.first?.count ?? 0
        guard n > 0, d > 0 else {
            return LogisticRegression(coefficients: Array(repeating: 0, count: d), intercept: 0,
                                      mean: Array(repeating: 0, count: d), std: Array(repeating: 1, count: d))
        }
        let w = weights.map { Double(max($0, 0)) }
        let totalWeight = max(w.reduce(0, +), .leastNonzeroMagnitude)

        // Weighted mean and standard deviation per feature.
        var mean = [Double](repeating: 0, count: d)
        if fitBias {
            for i in 0..<n where w[i] > 0 {
                for j in 0..<d { mean[j] += w[i] * Double(x[i][j]) }
            }
            for j in 0..<d { mean[j] /= totalWeight }
        }
        var variance = [Double](repeating: 0, count: d)
        for i in 0..<n where w[i] > 0 {
            for j in 0..<d {
                let c = Double(x[i][j]) - mean[j]
                variance[j] += w[i] * c * c
            }
        }
        let std = variance.map { v -> Double in
            let s = (v / totalWeight).squareRoot()
            return s > 1e-12 ? s : 1
        }

        // Standardised design matrix, row-major n×d.
        var design = [Double](repeating: 0, count: n * d)
        for i in 0..<n {
            for j in 0..<d { design[i * d + j] = (Double(x[i][j]) - mean[j]) / std[j] }
        }
        let problem = Objective(design: design, y: y.map(Double.init), w: w, n: n, d: d,
                                lambda: Double(lambda), fitBias: fitBias)
        let theta = LBFGS.minimise(problem, start: [Double](repeating: 0, count: d + 1),
                                   maxIterations: maxIterations, tolerance: gradientTolerance)

        var coefficients = [Double](repeating: 0, count: d)
        var intercept = fitBias ? theta[d] : 0
        for j in 0..<d {
            coefficients[j] = theta[j] / std[j]
            intercept -= coefficients[j] * mean[j]
        }
        return LogisticRegression(coefficients: coefficients, intercept: intercept,
                                  mean: mean.map(Float.init), std: std.map(Float.init))
    }

    /// P(y = 1). Returns 0.5 when `v` does not have the trained dimension.
    public func probability(_ v: [Float]) -> Float {
        guard v.count == coefficients.count else { return 0.5 }
        var z = intercept
        for j in 0..<v.count { z += coefficients[j] * Double(v[j]) }
        return Float(Self.sigmoid(z))
    }

    static func sigmoid(_ z: Double) -> Double {
        z >= 0 ? 1 / (1 + exp(-z)) : exp(z) / (1 + exp(z))
    }

    /// log(1 + eᶻ), computed without overflow.
    static func softplus(_ z: Double) -> Double {
        z > 0 ? z + log1p(exp(-z)) : log1p(exp(z))
    }
}

/// The weighted, regularised logistic loss over θ = [β (d values), bias].
private struct Objective {
    let design: [Double]
    let y: [Double]
    let w: [Double]
    let n: Int
    let d: Int
    let lambda: Double
    let fitBias: Bool

    /// Returns the loss and writes the gradient into `gradient` (length d + 1).
    func evaluate(_ theta: [Double], gradient: inout [Double]) -> Double {
        let bias = fitBias ? theta[d] : 0
        var z = [Double](repeating: 0, count: n)
        // z (n×1) = design (n×d) · β (d×1)
        design.withUnsafeBufferPointer { a in
            theta.withUnsafeBufferPointer { b in
                z.withUnsafeMutableBufferPointer { c in
                    vDSP_mmulD(a.baseAddress!, 1, b.baseAddress!, 1, c.baseAddress!, 1,
                               vDSP_Length(n), 1, vDSP_Length(d))
                }
            }
        }
        var loss = 0.0
        var residual = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let zi = z[i] + bias
            loss += w[i] * (LogisticRegression.softplus(zi) - y[i] * zi)
            residual[i] = w[i] * (LogisticRegression.sigmoid(zi) - y[i])
        }
        // gradβ (1×d) = residualᵀ (1×n) · design (n×d)
        gradient.withUnsafeMutableBufferPointer { g in
            residual.withUnsafeBufferPointer { r in
                design.withUnsafeBufferPointer { a in
                    vDSP_mmulD(r.baseAddress!, 1, a.baseAddress!, 1, g.baseAddress!, 1,
                               1, vDSP_Length(d), vDSP_Length(n))
                }
            }
        }
        var penalty = 0.0
        for j in 0..<d {
            penalty += theta[j] * theta[j]
            gradient[j] += lambda * theta[j]
        }
        gradient[d] = fitBias ? vDSP.sum(residual) : 0
        return loss + 0.5 * lambda * penalty
    }
}

/// Limited-memory BFGS with a backtracking (Armijo) line search. Deterministic.
private enum LBFGS {
    static let memory = 10

    static func minimise(_ f: Objective, start: [Double], maxIterations: Int, tolerance: Double) -> [Double] {
        let count = start.count
        var x = start
        var g = [Double](repeating: 0, count: count)
        var fx = f.evaluate(x, gradient: &g)
        var sHistory: [[Double]] = [], yHistory: [[Double]] = [], rhoHistory: [Double] = []
        var newG = [Double](repeating: 0, count: count)

        for _ in 0..<maxIterations {
            if norm(g) < tolerance { break }

            // Two-loop recursion: direction = −H·g.
            var q = g
            var alphas = [Double](repeating: 0, count: sHistory.count)
            for k in stride(from: sHistory.count - 1, through: 0, by: -1) {
                alphas[k] = rhoHistory[k] * vDSP.dot(sHistory[k], q)
                vDSP.add(multiplication: (yHistory[k], -alphas[k]), q, result: &q)
            }
            if let s = sHistory.last, let yv = yHistory.last {
                let gamma = vDSP.dot(s, yv) / vDSP.dot(yv, yv)
                q = vDSP.multiply(gamma, q)
            } else {
                q = vDSP.multiply(1 / max(norm(g), 1), q)
            }
            for k in 0..<sHistory.count {
                let beta = rhoHistory[k] * vDSP.dot(yHistory[k], q)
                vDSP.add(multiplication: (sHistory[k], alphas[k] - beta), q, result: &q)
            }
            var direction = vDSP.multiply(-1.0, q)
            var slope = vDSP.dot(g, direction)
            if !(slope < 0) {
                // Not a descent direction: restart from steepest descent.
                sHistory.removeAll(); yHistory.removeAll(); rhoHistory.removeAll()
                direction = vDSP.multiply(-1 / max(norm(g), 1), g)
                slope = vDSP.dot(g, direction)
            }

            // Backtracking line search.
            var step = 1.0
            var candidate = x
            var fCandidate = fx
            var accepted = false
            for _ in 0..<40 {
                candidate = vDSP.add(multiplication: (direction, step), x)
                fCandidate = f.evaluate(candidate, gradient: &newG)
                if fCandidate <= fx + 1e-4 * step * slope { accepted = true; break }
                step *= 0.5
            }
            guard accepted else { break }

            let s = vDSP.subtract(candidate, x)
            let yv = vDSP.subtract(newG, g)
            let sy = vDSP.dot(s, yv)
            if sy > 1e-12 {
                sHistory.append(s); yHistory.append(yv); rhoHistory.append(1 / sy)
                if sHistory.count > memory {
                    sHistory.removeFirst(); yHistory.removeFirst(); rhoHistory.removeFirst()
                }
            }
            x = candidate; fx = fCandidate; g = newG
        }
        return x
    }

    private static func norm(_ v: [Double]) -> Double { vDSP.dot(v, v).squareRoot() }
}
