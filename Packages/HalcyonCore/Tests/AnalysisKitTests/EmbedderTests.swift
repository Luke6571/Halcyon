import CoreGraphics
import CoreML
import Foundation
import TestSupport
import XCTest
@testable import AnalysisKit

final class EmbedderTests: XCTestCase {
    func test_float16_roundTrip() {
        let input: [Float] = [0.5, -1, 0.25]
        let data = EmbeddingMath.float16Data(input)
        XCTAssertEqual(data.count, 6)
        let output = EmbeddingMath.floats(fromFloat16: data)
        XCTAssertEqual(output?.count, 3)
        for (a, b) in zip(input, output ?? []) { XCTAssertEqual(a, b, accuracy: 1e-3) }
        XCTAssertNil(EmbeddingMath.floats(fromFloat16: Data([1, 2, 3])))
    }

    func test_normalized_unitLength() {
        let v = EmbeddingMath.normalized([3, 4, 12])
        let length = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        XCTAssertEqual(length, 1, accuracy: 1e-5)
    }

    func test_cosine_identicalIsOne() {
        let v = EmbeddingMath.normalized([1, 2, 3, 4])
        XCTAssertEqual(EmbeddingMath.cosine(v, v), 1, accuracy: 1e-5)
        XCTAssertEqual(EmbeddingMath.cosine([1, 0], [0, 1]), 0, accuracy: 1e-5)
    }

    func test_worker_withoutEmbedder_returnsNil() async throws {
        let worker = VisionWorker()
        XCTAssertNil(worker.embedderID)
        let result = try await worker.embed(FixtureImages.checkerboard())
        XCTAssertNil(result)
    }

    func test_worker_fakeEmbedder_runsOffCooperativePool() async throws {
        let fake = FakeEmbedder()
        let worker = VisionWorker(embedder: fake)
        XCTAssertEqual(worker.embedderID, "fake@1")
        let result = try await worker.embed(FixtureImages.checkerboard())
        XCTAssertEqual(result, [1, 0, 0])
        XCTAssertEqual(fake.observed.isMain, false)
        XCTAssertEqual(fake.observed.queueName, "com.halcyon.vision-worker")
    }

    func test_mobileCLIP_init_doesNotLoadModel_untilEmbed() throws {
        let missing = URL(fileURLWithPath: "/nonexistent/model.mlmodelc")
        XCTAssertThrowsError(try MobileCLIPEmbedder(compiledModelURL: missing))
        // An existing but invalid model directory: init succeeds (nothing is loaded), embed fails.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bogus-\(UUID().uuidString).mlmodelc")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let embedder = try MobileCLIPEmbedder(compiledModelURL: dir)
        XCTAssertThrowsError(try embedder.embed(FixtureImages.checkerboard()))
    }

    func test_mobileCLIP_realModel() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let package = root.appendingPathComponent("Models/MobileCLIP-S2-Image.mlpackage")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: package.path),
                          "Run scripts/fetch-models.sh to enable this test")
        let compiled = try MobileCLIPEmbedder.compile(packageURL: package)
        let embedder = try MobileCLIPEmbedder(compiledModelURL: compiled)
        XCTAssertEqual(embedder.identifier, "mobileclip-s2-image@3e0a7bf")
        XCTAssertEqual(embedder.dimension, 512)

        let original = FixtureImages.checkerboard()
        let a = try embedder.embed(original)
        let b = try embedder.embed(FixtureImages.jpegRoundTrip(original, quality: 0.6))
        let n = try embedder.embed(FixtureImages.noisePattern())
        for v in [a, b, n] {
            XCTAssertEqual(v.count, 512)
            XCTAssertEqual(v.reduce(0) { $0 + $1 * $1 }.squareRoot(), 1, accuracy: 1e-3)
        }
        let same = EmbeddingMath.cosine(a, b)
        XCTAssertGreaterThan(same, 0.95)
        XCTAssertGreaterThan(same, EmbeddingMath.cosine(a, n))
    }
}

private final class FakeEmbedder: ImageEmbedder, @unchecked Sendable {
    let identifier = "fake@1"
    let dimension = 3
    private let lock = NSLock()
    private var _observed: (isMain: Bool?, queueName: String?) = (nil, nil)
    var observed: (isMain: Bool?, queueName: String?) {
        lock.lock(); defer { lock.unlock() }
        return _observed
    }
    func embed(_ image: CGImage) throws -> [Float] {
        lock.lock(); defer { lock.unlock() }
        _observed = (Thread.isMainThread, OperationQueue.current?.name)
        return [1, 0, 0]
    }
}
