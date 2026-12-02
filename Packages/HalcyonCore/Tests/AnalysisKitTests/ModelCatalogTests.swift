import XCTest
import CoreGraphics
@testable import AnalysisKit

final class ModelCatalogTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private let bundled = ModelEntry(id: "mobileclip-s2-image@3e0a7bf", displayName: "MobileCLIP-S2 (built in)",
                                     modelURL: URL(fileURLWithPath: "/bundle/MobileCLIP-S2-Image.mlmodelc"), manifest: nil)

    /// Writes `<folder>/manifest.json` (raw text) and, when `model` is set, an empty `<folder>/<model>` directory.
    private func install(_ folder: String, json: String, model: String? = "m.mlmodelc") throws {
        let dir = root.appendingPathComponent(folder)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try json.write(to: dir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        if let model {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent(model), withIntermediateDirectories: true)
        }
    }

    private func manifest(id: String, dimension: Int = 768, model: String = "m.mlmodelc") -> String {
        """
        {"identifier":"\(id)","displayName":"Model \(id)","model":"\(model)","input":"image","output":"embedding","dimension":\(dimension)}
        """
    }

    func test_discover_validManifest_listedAfterBundled() throws {
        try install("b-model", json: manifest(id: "b@1"))
        try install("a-model", json: manifest(id: "a@1"))
        let (entries, problems) = ModelCatalog.discover(userFolder: root, bundled: bundled)
        XCTAssertEqual(entries.map(\.id), ["mobileclip-s2-image@3e0a7bf", "a@1", "b@1"])
        XCTAssertEqual(problems, [])
        let a = entries[1]
        XCTAssertEqual(a.displayName, "Model a@1")
        XCTAssertEqual(a.modelURL.lastPathComponent, "m.mlmodelc")
        XCTAssertEqual(a.manifest?.dimension, 768)
        XCTAssertEqual(a.manifest?.input, "image")
        XCTAssertEqual(a.manifest?.output, "embedding")
    }

    func test_discover_skipsMalformedJSON_missingModel_badDimension_withProblems() throws {
        try install("broken", json: "{not json")
        try install("nomodel", json: manifest(id: "x@1"), model: nil)
        try install("zero", json: manifest(id: "z@1", dimension: 0))
        try install("escape", json: manifest(id: "e@1", model: "../outside.mlmodelc"), model: nil)
        let (entries, problems) = ModelCatalog.discover(userFolder: root, bundled: bundled)
        XCTAssertEqual(entries.map(\.id), ["mobileclip-s2-image@3e0a7bf"])
        XCTAssertEqual(problems.count, 4)
        XCTAssertTrue(problems.allSatisfy { !$0.isEmpty })
    }

    func test_discover_duplicateIdentifier_keepsFirst() throws {
        try install("one", json: manifest(id: "same@1"))
        try install("two", json: manifest(id: "same@1"))
        try install("three", json: manifest(id: "mobileclip-s2-image@3e0a7bf"))
        let (entries, problems) = ModelCatalog.discover(userFolder: root, bundled: bundled)
        XCTAssertEqual(entries.map(\.id), ["mobileclip-s2-image@3e0a7bf", "same@1"])
        XCTAssertEqual(entries[1].modelURL.deletingLastPathComponent().lastPathComponent, "one")
        XCTAssertEqual(problems.count, 2)
    }

    func test_discover_missingFolder_onlyBundled_noBundled_empty() {
        let missing = root.appendingPathComponent("nope")
        XCTAssertEqual(ModelCatalog.discover(userFolder: missing, bundled: bundled).entries.map(\.id),
                       ["mobileclip-s2-image@3e0a7bf"])
        XCTAssertTrue(ModelCatalog.discover(userFolder: missing, bundled: nil).entries.isEmpty)
    }

    func test_select_unknownID_fallsBackToFirst() throws {
        try install("a", json: manifest(id: "a@1"))
        let entries = ModelCatalog.discover(userFolder: root, bundled: bundled).entries
        XCTAssertEqual(ModelCatalog.select("a@1", in: entries)?.id, "a@1")
        XCTAssertEqual(ModelCatalog.select("gone@1", in: entries)?.id, "mobileclip-s2-image@3e0a7bf")
        XCTAssertEqual(ModelCatalog.select(nil, in: entries)?.id, "mobileclip-s2-image@3e0a7bf")
        XCTAssertNil(ModelCatalog.select("a@1", in: []))
    }

    func test_coreMLEmbedder_missingModel_throws() {
        let m = EmbedderManifest(identifier: "x@1", displayName: "X", model: "x.mlmodelc", input: "image",
                                 output: "e", dimension: 4)
        XCTAssertThrowsError(try CoreMLImageEmbedder(manifest: m, modelURL: root.appendingPathComponent("x.mlmodelc")))
    }

    func test_coreMLEmbedder_brokenModel_validateThrows_andFailureIsRemembered() throws {
        let url = root.appendingPathComponent("broken.mlmodelc")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let m = EmbedderManifest(identifier: "x@1", displayName: "X", model: "broken.mlmodelc", input: "image",
                                 output: "e", dimension: 4)
        let e = try CoreMLImageEmbedder(manifest: m, modelURL: url)
        XCTAssertThrowsError(try e.validate())
        XCTAssertTrue(e.loadFailed)
        XCTAssertThrowsError(try e.embed(FixtureImagesStub.image()))
    }
}

private enum FixtureImagesStub {
    static func image() -> CGImage {
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }
}
