import XCTest
import Foundation
@testable import Recommender

final class SemanticClassifierTests: XCTestCase {
    private let id = "mobileclip-s2-image@3e0a7bf"

    private func axis(_ i: Int) -> [Float] {
        var v = [Float](repeating: 0, count: 512)
        v[i] = 1
        return v
    }

    /// screen = axis 0, normal = axis 1, black = axis 2.
    private func prompts(embedderID: String? = nil) -> SemanticPrompts {
        SemanticPrompts(embedderID: embedderID ?? id, promptVersion: 1, temperature: 100, prompts: [
            .init(category: "screen", text: "s", vector: axis(0)),
            .init(category: "normal", text: "n", vector: axis(1)),
            .init(category: "black", text: "b", vector: axis(2)),
        ])
    }

    /// An embedding whose logits (dot * 100) are exactly `logits` on axes 0...2.
    private func emb(_ l0: Float, _ l1: Float, _ l2: Float) -> [Float] {
        var v = [Float](repeating: 0, count: 512)
        v[0] = l0 / 100; v[1] = l1 / 100; v[2] = l2 / 100
        return v
    }

    func test_classify_exposesPlainProbability_evenWhenNotTop() throws {
        let p = SemanticPrompts(embedderID: id, promptVersion: 1, temperature: 100, prompts: [
            .init(category: "screen", text: "s", vector: axis(0)),
            .init(category: "normal", text: "n", vector: axis(1)),
            .init(category: "plainSurface", text: "p", vector: axis(2)),
        ])
        let c = try XCTUnwrap(SemanticClassifier(prompts: p, embedderID: id))
        // logits 4, 0, 1 -> screen wins, plain = e^1 / (e^4 + e^0 + e^1)
        let m = try XCTUnwrap(c.classify(emb(4, 0, 1)))
        XCTAssertEqual(m.category, .screen)
        XCTAssertEqual(m.plainProbability, Double(exp(1.0) / (exp(4.0) + 1 + exp(1.0))), accuracy: 1e-4)
    }

    func test_classify_picksTopCategory_aboveHalf() throws {
        let c = try XCTUnwrap(SemanticClassifier(prompts: prompts(), embedderID: id))
        // logits 4, 0, 0 -> p(screen) = e^4 / (e^4 + 2) ~ 0.965
        let m = try XCTUnwrap(c.classify(emb(4, 0, 0)))
        XCTAssertEqual(m.category, .screen)
        XCTAssertEqual(m.probability, Double(exp(4.0) / (exp(4.0) + 2)), accuracy: 1e-4)
    }

    func test_classify_exactlyHalf_isAMatch() throws {
        let c = try XCTUnwrap(SemanticClassifier(prompts: prompts(), embedderID: id))
        // logits 0, 0, -50: p(screen) = p(normal) = 0.5 exactly (black is ~0).
        let m = try XCTUnwrap(c.classify(emb(0, 0, -50)))
        XCTAssertEqual(m.probability, 0.5, accuracy: 1e-12)
        XCTAssertEqual(m.category, .screen)
    }

    func test_classify_normalWins_noCategory() throws {
        let c = try XCTUnwrap(SemanticClassifier(prompts: prompts(), embedderID: id))
        let m = try XCTUnwrap(c.classify(emb(0, 5, 0)))
        XCTAssertNil(m.category)
    }

    func test_classify_blackProbabilityReported() throws {
        let c = try XCTUnwrap(SemanticClassifier(prompts: prompts(), embedderID: id))
        let m = try XCTUnwrap(c.classify(emb(0, 0, 5)))
        XCTAssertNil(m.category)
        XCTAssertEqual(m.blackProbability, Double(exp(5.0) / (exp(5.0) + 2)), accuracy: 1e-4)
    }

    func test_classify_wrongLength_nil() throws {
        let c = try XCTUnwrap(SemanticClassifier(prompts: prompts(), embedderID: id))
        XCTAssertNil(c.classify([1, 2, 3]))
    }

    func test_init_nilOnEmbedderMismatch() {
        XCTAssertNil(SemanticClassifier(prompts: prompts(), embedderID: "other"))
        XCTAssertNil(SemanticClassifier(prompts: prompts(), embedderID: nil))
    }

    func test_load_missingFile_nil() {
        XCTAssertNil(SemanticPrompts.load(from: URL(fileURLWithPath: "/nonexistent/semantic-prompts.json")))
    }

    func test_committedPromptFile_isValid() throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }   // up to the repo root
        url.appendPathComponent("Resources/semantic-prompts.json")
        let p = try XCTUnwrap(SemanticPrompts.load(from: url))
        XCTAssertEqual(p.embedderID, "mobileclip-s2-image@3e0a7bf")
        XCTAssertEqual(p.promptVersion, 1)
        XCTAssertEqual(p.temperature, 100)
        var counts: [String: Int] = [:]
        for e in p.prompts {
            XCTAssertNotNil(SemanticCategory(rawValue: e.category), e.category)
            XCTAssertEqual(e.vector.count, 512)
            let norm = e.vector.reduce(Float(0)) { $0 + $1 * $1 }.squareRoot()
            XCTAssertEqual(norm, 1, accuracy: 0.01, e.text)
            counts[e.category, default: 0] += 1
        }
        for c in SemanticCategory.allCases {
            switch c {
            case .normal: XCTAssertGreaterThanOrEqual(counts["normal", default: 0], 20)
            default: XCTAssertGreaterThanOrEqual(counts[c.rawValue, default: 0], 3, c.rawValue)
            }
        }
    }
}
