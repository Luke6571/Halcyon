import XCTest
import AnalysisKit
import HalcyonStore
import LibraryKit
import LibraryKitTesting
import Recommender
import VideoKit
@_spi(Testing) import VideoCleanUpFeature

@MainActor
final class VideoDiagnosticsTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func video(_ id: String, offset: TimeInterval, size: Int64?, duration: TimeInterval?) -> AssetInfo {
        AssetInfo(id: id, creationDate: t0.addingTimeInterval(offset), modificationDate: t0, mediaType: .video,
                  pixelWidth: 1920, pixelHeight: 1080, fileSize: size, isFavorite: false, isScreenshot: false,
                  isInUserAlbum: false, hasAdjustments: false, duration: duration)
    }

    private func model() throws -> VideoCleanUpModel {
        let a = video("a", offset: 0, size: 1000, duration: 2)
        let b = video("b", offset: 100, size: 9000, duration: 120)
        let c = video("c", offset: 200, size: nil, duration: nil)
        let lib = FakePhotoLibrary(assets: [a, b, c])
        let cache = try AnalysisCache(path: ":memory:")
        let m = VideoCleanUpModel(library: lib, pipeline: VideoPipeline(library: lib, cache: cache, worker: VisionWorker(), semantic: nil), cache: cache)
        let print0 = FeaturePrint(data: Data(), elementCount: 0)
        let sigA = VideoSignals(duration: 2, posterDHash: 1, posterPrint: print0, frames: [])
        let sigB = VideoSignals(duration: 120, posterDHash: 2, posterPrint: print0, frames: [], sampleIncomplete: true)
        m.applyForTesting(VideoAnalysisResult(
            suggestions: [Suggestion(id: "a", asset: a, groupID: UUID(), keeperID: nil, reason: "Short, \"dark\"",
                                     startsTicked: true, kind: .video(.accidental))],
            keepers: [:], largest: [b, a, c], signals: ["a": sigA, "b": sigB], notCheckedInsideIDs: ["b", "c"], analyzedCount: 2))
        return m
    }

    func test_rows_coverEveryVideoInDateOrder_withFlags() throws {
        let rows = try model().diagnosticsRows()
        XCTAssertEqual(rows.map(\.asset.id), ["a", "b", "c"])
        XCTAssertEqual(rows.map(\.index), [1, 2, 3])
        XCTAssertEqual(rows[0].kind, "video:accidental")
        XCTAssertTrue(rows[0].ticked)
        XCTAssertFalse(rows[0].notCheckedInside)
        XCTAssertEqual(rows[1].kind, "-")
        XCTAssertTrue(rows[1].notCheckedInside)   // sample timed out
        XCTAssertTrue(rows[2].notCheckedInside)   // no signals at all
        XCTAssertNil(rows[2].signals)
    }

    func test_offlineCandidate_flaggedTrue_sampledFalse() throws {
        let a = video("a", offset: 0, size: 1000, duration: 2)
        let b = video("b", offset: 100, size: 9000, duration: 120)
        let lib = FakePhotoLibrary(assets: [a, b])
        let cache = try AnalysisCache(path: ":memory:")
        let m = VideoCleanUpModel(library: lib, pipeline: VideoPipeline(library: lib, cache: cache, worker: VisionWorker(), semantic: nil), cache: cache)
        let print0 = FeaturePrint(data: Data(), elementCount: 0)
        // "a" was sampled; "b" is an offline candidate that has poster-only signals (not sampleIncomplete).
        let sigA = VideoSignals(duration: 2, posterDHash: 1, posterPrint: print0, frames: [])
        let sigB = VideoSignals(duration: 120, posterDHash: 2, posterPrint: print0, frames: [])
        m.applyForTesting(VideoAnalysisResult(
            suggestions: [], keepers: [:], largest: [b, a], signals: ["a": sigA, "b": sigB],
            notCheckedInsideIDs: ["b"], analyzedCount: 2))
        let rows = m.diagnosticsRows()
        XCTAssertFalse(rows[0].notCheckedInside)
        XCTAssertTrue(rows[1].notCheckedInside)
    }

    func test_csv_headerAndQuoting() throws {
        let csv = VideoCleanUpModel.diagnosticsCSV(try model().diagnosticsRows())
        let lines = csv.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 4)
        XCTAssertEqual(lines[0], "index,id,created,duration,size,kind,reason,ticked,sampled,framesChecked,change,badFrameRatio,notCheckedInside")
        XCTAssertTrue(lines[1].contains("\"Short, \"\"dark\"\"\""))
        XCTAssertTrue(lines[1].contains(",\"video:accidental\","))
        XCTAssertTrue(lines[3].hasSuffix(",true"))
    }
}
