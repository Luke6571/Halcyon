import XCTest
import LibraryKit
@testable import AnalysisKit

final class DuplicateGrouperTests: XCTestCase {
    private func makeAsset(_ id: String, width: Int = 100, height: Int = 100, fileSize: Int64? = 1000,
                           created: TimeInterval = 0, edited: Bool = false) -> AssetInfo {
        AssetInfo(id: id, creationDate: Date(timeIntervalSince1970: created), modificationDate: nil,
                  mediaType: .image, pixelWidth: width, pixelHeight: height, fileSize: fileSize,
                  isFavorite: false, isScreenshot: false, isInUserAlbum: false, hasAdjustments: edited)
    }

    /// 4-element print `[x, 0, 0, 0]`, so distance between prints is |x - y|.
    private func makePrint(_ x: Float) -> FeaturePrint {
        let values: [Float] = [x, 0, 0, 0]
        return FeaturePrint(data: values.withUnsafeBytes { Data($0) }, elementCount: 4)
    }

    private func analyzed(_ id: String, dHash: UInt64 = 0, x: Float = 0, sha: Data? = nil,
                          fileSize: Int64? = 1000, created: TimeInterval = 0, edited: Bool = false) -> AnalyzedAsset {
        AnalyzedAsset(info: makeAsset(id, fileSize: fileSize, created: created, edited: edited), dHash: dHash,
                      featurePrint: makePrint(x), sha256: sha)
    }

    func test_exact_requiresEqualChecksum() {
        let a = analyzed("a", x: 10, sha: Data([1]))
        let b = analyzed("b", x: 20, sha: Data([2]))
        XCTAssertTrue(DuplicateGrouper.group([a, b]).isEmpty)
        let c = analyzed("c", x: 30, sha: Data([1]))
        let groups = DuplicateGrouper.group([a, b, c])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].kind, .exact)
        XCTAssertEqual(groups[0].members.map(\.id), ["a", "c"])
    }

    func test_near_isTransitive() {
        // A~B (0.3), B~C (0.3), A!~C (0.6)
        let groups = DuplicateGrouper.group([
            analyzed("a", x: 0.0, created: 1), analyzed("b", x: 0.3, created: 2), analyzed("c", x: 0.6, created: 3),
        ])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].kind, .near)
        XCTAssertEqual(groups[0].members.map(\.id), ["a", "b", "c"])
    }

    func test_prefilterRejects_evenIfFeatureClose() {
        let far: UInt64 = (1 << 40) - 1  // hamming 40 from 0
        XCTAssertEqual(PerceptualHash.hamming(0, far), 40)
        XCTAssertTrue(DuplicateGrouper.group([analyzed("a", dHash: 0, x: 0), analyzed("b", dHash: far, x: 0)]).isEmpty)
    }

    func test_assetInExactGroup_notAlsoInNearGroup() {
        let sha = Data([9])
        let groups = DuplicateGrouper.group([
            analyzed("a", x: 0, sha: sha), analyzed("b", x: 0, sha: sha), analyzed("c", x: 0.1),
        ])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].kind, .exact)
        XCTAssertEqual(Set(groups[0].members.map(\.id)), ["a", "b"])
    }

    func test_exactCandidates_ignoresNilFileSize() {
        let candidates = DuplicateGrouper.exactCandidates([
            analyzed("a", fileSize: nil), analyzed("b", fileSize: nil),
            analyzed("c", fileSize: 5), analyzed("d", fileSize: 5), analyzed("e", fileSize: 6),
        ])
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(Set(candidates[0].map(\.info.id)), ["c", "d"])
    }

    func test_exactCandidates_separatesEditedFromUnedited() {
        let candidates = DuplicateGrouper.exactCandidates([
            analyzed("plain1", fileSize: 5), analyzed("plain2", fileSize: 5),
            analyzed("edited1", fileSize: 5, edited: true),
        ])
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(Set(candidates[0].map(\.info.id)), ["plain1", "plain2"])
    }

    func test_singletons_produceNoGroups() {
        XCTAssertTrue(DuplicateGrouper.group([]).isEmpty)
        XCTAssertTrue(DuplicateGrouper.group([analyzed("a", x: 0), analyzed("b", x: 5)]).isEmpty)
    }
}
