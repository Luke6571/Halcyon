import XCTest
import AnalysisKit
import CleanUpFeature
import HalcyonStore
import LibraryKit
import LibraryKitTesting
import Recommender
import TestSupport
import VideoKit
@_spi(Testing) import VideoCleanUpFeature

@MainActor
final class VideoCleanUpModelTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    private var range: DateRange { DateRange(start: t0.addingTimeInterval(-10), end: t0.addingTimeInterval(100_000)) }

    private func video(_ id: String, offset: TimeInterval = 0, size: Int64 = 1000, album: Bool = false,
                       fav: Bool = false, duration: TimeInterval = 10) -> AssetInfo {
        AssetInfo(id: id, creationDate: t0.addingTimeInterval(offset), modificationDate: t0, mediaType: .video,
                  pixelWidth: 1920, pixelHeight: 1080, fileSize: size, isFavorite: fav, isScreenshot: false,
                  isInUserAlbum: album, hasAdjustments: false, duration: duration)
    }

    private func sug(_ a: AssetInfo, keeper: String?, kind: VideoKind, ticked: Bool = true,
                     group: UUID = UUID()) -> Suggestion {
        Suggestion(id: a.id, asset: a, groupID: group, keeperID: keeper, reason: "r", startsTicked: ticked, kind: .video(kind))
    }

    /// dupK keeps dupC (exact duplicate); takeK keeps takeC; acc is an accidental clip; rec a Maybe screen recording.
    private struct Fixture {
        let model: VideoCleanUpModel
        let lib: FakePhotoLibrary
        let cache: AnalysisCache
        let assets: [AssetInfo]
    }

    private func makeModel(deleteBehavior: FakeDeleteBehavior = .succeed) throws -> Fixture {
        let dupK = video("dupK", offset: 0, size: 5000), dupC = video("dupC", offset: 1, size: 5000)
        let takeK = video("takeK", offset: 100, size: 4000), takeC = video("takeC", offset: 120, size: 3000)
        let acc = video("acc", offset: 500, size: 100, duration: 1)
        let rec = video("rec", offset: 600, size: 9000)
        let big = video("big", offset: 700, size: 90000, duration: 100)
        let assets = [dupK, dupC, takeK, takeC, acc, rec, big]
        let lib = FakePhotoLibrary(assets: assets, deleteBehavior: deleteBehavior)
        let cache = try AnalysisCache(path: ":memory:")
        let pipeline = VideoPipeline(library: lib, cache: cache, worker: VisionWorker(), semantic: nil)
        let m = VideoCleanUpModel(library: lib, pipeline: pipeline, cache: cache)
        m.range = range
        let g1 = UUID(), g2 = UUID()
        let result = VideoAnalysisResult(
            suggestions: [
                sug(dupC, keeper: "dupK", kind: .exactDuplicate, group: g1),
                sug(takeC, keeper: "takeK", kind: .take, ticked: false, group: g2),
                sug(acc, keeper: nil, kind: .accidental),
                sug(rec, keeper: nil, kind: .screenRecording, ticked: false),
                sug(big, keeper: nil, kind: .longBoring, ticked: false),
            ],
            keepers: ["dupK": dupK, "takeK": takeK],
            largest: [big, rec, dupK, dupC, takeK, takeC, acc],
            signals: [:], notCheckedInsideIDs: ["x", "y"], analyzedCount: 7, stoppedFetchingEarly: true)
        m.applyForTesting(result)
        return Fixture(model: m, lib: lib, cache: cache, assets: assets)
    }

    func test_keptVideo_withSubSecondModificationDate_staysKeptOnReanalysis() throws {
        let mod = Date(timeIntervalSinceReferenceDate: 722_000_000.1)
        XCTAssertNotEqual(Date(timeIntervalSince1970: mod.timeIntervalSince1970), mod)
        let f = try makeModel()
        let acc = AssetInfo(id: "acc2", creationDate: t0.addingTimeInterval(800), modificationDate: mod, mediaType: .video,
                            pixelWidth: 1920, pixelHeight: 1080, fileSize: 100, isFavorite: false, isScreenshot: false,
                            isInUserAlbum: false, hasAdjustments: false, duration: 1)
        let result = VideoAnalysisResult(
            suggestions: [sug(acc, keeper: nil, kind: .accidental)], keepers: [:], largest: [acc],
            signals: [:], notCheckedInsideIDs: [], analyzedCount: 1, stoppedFetchingEarly: false)
        f.model.applyForTesting(result)
        XCTAssertTrue(f.model.move("acc2", to: .kept))
        f.model.applyForTesting(result)
        XCTAssertEqual(f.model.keptItems.map(\.id), ["acc2"])
        XCTAssertTrue(f.model.toDeleteItems.isEmpty)
    }

    func test_apply_ticksStartsTicked_andExposesResult() throws {
        let f = try makeModel()
        let m = f.model
        XCTAssertEqual(m.state, .results)
        XCTAssertEqual(m.ticked, ["dupC", "acc"])
        XCTAssertEqual(Set(m.toDeleteItems.map(\.id)), ["dupC", "acc"])
        XCTAssertEqual(Set(m.maybeItems.map(\.id)), ["takeC", "rec", "big"])
        XCTAssertEqual(m.recoverableBytes, 5100)
        XCTAssertEqual(m.notCheckedInside, 2)
        XCTAssertTrue(m.stoppedFetchingEarly)
        XCTAssertEqual(m.largest.first?.id, "big")
        XCTAssertEqual(m.keeper(for: m.toDeleteItems.first { $0.id == "dupC" }!)?.id, "dupK")
    }

    func test_filters() throws {
        let m = try makeModel().model
        XCTAssertEqual(VideoFilter.allCases.map(\.title),
                       ["All", "Duplicates", "Short & accidental", "Takes", "Screen recordings", "Long & boring"])
        func ids(_ tab: ResultsTab, _ f: VideoFilter) -> Set<String> {
            m.filter = f; m.tab = tab
            return Set(m.visibleItems.map(\.id))
        }
        XCTAssertEqual(ids(.toDelete, .all), ["dupC", "acc"])
        XCTAssertEqual(ids(.toDelete, .duplicates), ["dupC"])
        XCTAssertEqual(ids(.toDelete, .accidental), ["acc"])
        XCTAssertEqual(ids(.toDelete, .takes), [])
        XCTAssertEqual(ids(.maybe, .takes), ["takeC"])
        XCTAssertEqual(ids(.maybe, .screenRecordings), ["rec"])
        XCTAssertEqual(ids(.maybe, .longBoring), ["big"])
        for (kind, filter) in [(VideoKind.likelyTake, VideoFilter.takes), (.veryShort, .accidental), (.poorPoster, .accidental)] {
            XCTAssertTrue(filter.matches(sug(m.visibleItems.first?.asset ?? m.largest[0], keeper: nil, kind: kind, ticked: false)))
        }
        XCTAssertEqual(m.count(.maybe, .all), 3)
        XCTAssertEqual(m.count(.toDelete, .duplicates), 1)
    }

    func test_moveKeys_andLabels() async throws {
        let f = try makeModel()
        let m = f.model
        // Untick a pre-ticked item, then delete: the untick is recorded as a keep once the delete goes through.
        XCTAssertTrue(m.move("acc", to: .maybe))
        XCTAssertTrue(try f.cache.labels().isEmpty)
        // Keep a maybe item: label + shared Kept list.
        XCTAssertTrue(m.move("rec", to: .kept))
        XCTAssertEqual(m.keptItems.map(\.id), ["rec"])
        XCTAssertEqual(try f.cache.labels().map(\.source), ["videos-keepall"])
        XCTAssertEqual(try f.cache.keptCount(), 1)
        // Back to delete from Kept: unmarks and removes the keepall label.
        XCTAssertTrue(m.move("rec", to: .toDelete))
        XCTAssertTrue(try f.cache.labels().isEmpty)
        XCTAssertTrue(m.keptItems.isEmpty)
        XCTAssertEqual(try f.cache.keptCount(), 0)
        XCTAssertTrue(m.ticked.contains("rec"))
        await m.deleteTicked()
        let requests = await f.lib.deleteRequests
        XCTAssertEqual(Set(requests.flatMap { $0 }), ["dupC", "rec"])
        let rows = try f.cache.labels()
        XCTAssertEqual(Set(rows.filter { $0.source == "videos-delete" }.map(\.assetID)), ["dupC", "rec"])
        XCTAssertTrue(rows.filter { $0.source == "videos-delete" }.allSatisfy { $0.label == "remove" })
        XCTAssertEqual(rows.filter { $0.source == "videos-untick" }.map(\.assetID), ["acc"])
        XCTAssertEqual(rows.filter { $0.source == "videos-keepall" }.count, 0)
        XCTAssertEqual(m.keptItems.map(\.id), ["acc"])
    }

    func test_keepAll_labelsAndUnkeep() throws {
        let f = try makeModel()
        let m = f.model
        m.keepAll(.toDelete)
        XCTAssertEqual(Set(m.keptItems.map(\.id)), ["dupC", "acc"])
        XCTAssertTrue(m.ticked.isEmpty)
        XCTAssertEqual(Set(try f.cache.labels().filter { $0.source == "videos-keepall" }.map(\.assetID)), ["dupC", "acc"])
        m.unkeep("acc")
        XCTAssertEqual(m.keptItems.map(\.id), ["dupC"])
        XCTAssertEqual(try f.cache.labels().filter { $0.source == "videos-keepall" }.map(\.assetID), ["dupC"])
    }

    func test_deleteTicked_liveRecheck_skipsFavouriteAlbumVanished() async throws {
        let f = try makeModel()
        let m = f.model
        for id in ["takeC", "rec", "big"] { m.toggle(id) }
        XCTAssertEqual(m.ticked, ["dupC", "acc", "takeC", "rec", "big"])
        await f.lib.replace(video("dupC", offset: 1, size: 5000, fav: true))
        await f.lib.replace(video("acc", offset: 500, size: 100, album: true, duration: 1))
        _ = try await f.lib.delete(ids: ["rec"])   // vanished
        let before = await f.lib.deleteRequests.count
        await m.deleteTicked()
        let requests = Array(await f.lib.deleteRequests.dropFirst(before))
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(Set(requests[0]), ["takeC", "big"])
        XCTAssertEqual(m.noticeMessage, "3 items changed since the analysis and were skipped. Analyse again to refresh.")
        XCTAssertFalse(m.suggestions.contains { $0.id == "rec" || $0.id == "dupC" })
        XCTAssertTrue(m.suggestions.contains { $0.id == "acc" })
        XCTAssertFalse(m.ticked.contains("acc"))
        XCTAssertEqual(m.state, .results)
    }

    func test_keeperNotDeletedWithCopy_unlessDeleteBoth() async throws {
        let f = try makeModel()
        let m = f.model
        // Keeper dupK is also a suggestion (ticked) alongside its copy dupC: copy is skipped.
        let keeperSug = sug(f.assets[0], keeper: nil, kind: .longBoring, ticked: true)
        m.applyForTesting(VideoAnalysisResult(
            suggestions: [sug(f.assets[1], keeper: "dupK", kind: .exactDuplicate), keeperSug],
            keepers: ["dupK": f.assets[0]], largest: [], signals: [:], notCheckedInsideIDs: [], analyzedCount: 2))
        await m.deleteTicked()
        var requests = await f.lib.deleteRequests
        XCTAssertEqual(requests, [["dupK"]])
        XCTAssertTrue(m.noticeMessage?.hasPrefix("Skipped 1 video whose kept copy was also being deleted") ?? false,
                      m.noticeMessage ?? "nil")

        // Delete both: pairs them, both go.
        let f2 = try makeModel()
        XCTAssertTrue(f2.model.deleteBoth("dupC"))
        XCTAssertTrue(f2.model.ticked.contains("dupK"))
        await f2.model.deleteTicked()
        requests = await f2.lib.deleteRequests
        XCTAssertEqual(Set(requests.flatMap { $0 }), ["dupC", "dupK", "acc"])
        XCTAssertNil(f2.model.noticeMessage)
        XCTAssertEqual(Set(try f2.cache.labels().filter { $0.source == "videos-delete" }.map(\.assetID)),
                       ["dupC", "dupK", "acc"])
    }

    // MARK: Undo (⌘Z)

    func test_undo_toggleMoveKeepAll_inReverseOrder() throws {
        let f = try makeModel()
        let m = f.model
        XCTAssertFalse(m.canUndo)
        m.toggle("acc")
        XCTAssertTrue(m.move("rec", to: .kept))
        m.keepAll(.toDelete)
        XCTAssertTrue(m.undo())
        XCTAssertTrue(m.ticked.contains("dupC"))
        XCTAssertEqual(Set(try f.cache.keptModificationDates().keys), ["rec"])
        XCTAssertTrue(m.undo())
        XCTAssertTrue(try f.cache.keptModificationDates().isEmpty)
        XCTAssertTrue(m.undo())
        XCTAssertTrue(m.ticked.contains("acc"))
        XCTAssertFalse(m.canUndo)
        XCTAssertFalse(m.undo())
    }

    func test_undo_swap_restoresKeeper_andRemovesSwapLabel() throws {
        let f = try makeModel()
        let m = f.model
        XCTAssertTrue(m.swapKeeper("takeC"))
        XCTAssertTrue(m.undo())
        XCTAssertEqual(m.suggestions.first { $0.id == "takeC" }?.keeperID, "takeK")
        XCTAssertFalse(m.ticked.contains("takeK"))
        XCTAssertTrue(try f.cache.keptModificationDates().isEmpty)
        XCTAssertFalse(try f.cache.labels().contains { $0.source == "videos-swap" })
    }

    func test_undo_deleteBoth_andLargestTick() throws {
        let f = try makeModel()
        let m = f.model
        let before = Set(m.suggestions.map(\.id))
        XCTAssertTrue(m.deleteBoth("dupC"))
        m.toggleLargest("big")
        XCTAssertTrue(m.undo())
        XCTAssertFalse(m.largestTicked.contains("big"))
        XCTAssertTrue(m.undo())
        XCTAssertEqual(Set(m.suggestions.map(\.id)), before)
    }

    func test_deleteBoth_refusedForFavouriteKeeper() throws {
        let f = try makeModel()
        let m = f.model
        let fav = video("dupK", offset: 0, size: 5000, fav: true)
        m.applyForTesting(VideoAnalysisResult(
            suggestions: [sug(f.assets[1], keeper: "dupK", kind: .exactDuplicate)],
            keepers: ["dupK": fav], largest: [], signals: [:], notCheckedInsideIDs: [], analyzedCount: 2))
        XCTAssertFalse(m.deleteBoth("dupC"))
        XCTAssertNotNil(m.noticeMessage)
    }

    func test_swapKeeper_labelsAndQueuesOldKeeper() throws {
        let f = try makeModel()
        let m = f.model
        XCTAssertTrue(m.swapKeeper("takeC"))
        XCTAssertTrue(m.ticked.contains("takeK"))
        XCTAssertFalse(m.ticked.contains("takeC"))
        XCTAssertEqual(m.keeper(for: m.suggestions.first { $0.id == "takeK" }!)?.id, "takeC")
        let rows = try f.cache.labels().filter { $0.source == "videos-swap" }
        XCTAssertEqual(rows.map(\.assetID), ["takeC"])
        XCTAssertEqual(rows.map(\.label), ["keep"])
    }

    func test_largest_deleteTicked_throughSafety() async throws {
        let f = try makeModel()
        let m = f.model
        m.showingLargest = true
        for id in ["big", "rec", "dupK", "acc"] { m.toggleLargest(id) }
        XCTAssertEqual(m.largestTicked, ["big", "rec", "dupK", "acc"])
        m.toggleLargest("acc"); m.toggleLargest("acc")
        await f.lib.replace(video("rec", offset: 600, size: 9000, fav: true))
        await f.lib.replace(video("dupK", offset: 0, size: 5000, album: true))
        await m.deleteLargestTicked()
        let requests = await f.lib.deleteRequests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(Set(requests[0]), ["big", "acc"])
        XCTAssertEqual(m.noticeMessage, "2 items changed since the analysis and were skipped. Analyse again to refresh.")
        XCTAssertEqual(Set(m.largest.map(\.id)), Set(["rec", "dupK", "dupC", "takeK", "takeC"]))
        XCTAssertTrue(m.largestTicked.isEmpty)
        XCTAssertFalse(m.suggestions.contains { $0.id == "big" || $0.id == "acc" })
        XCTAssertEqual(Set(try f.cache.labels().filter { $0.source == "videos-delete" }.map(\.assetID)), ["big", "acc"])
        XCTAssertEqual(m.state, .results)
    }

    func test_toggleLargest_refusesFavourites() throws {
        let f = try makeModel()
        let fav = video("rec", offset: 600, size: 9000, fav: true)
        let m = f.model
        m.applyForTesting(VideoAnalysisResult(
            suggestions: [], keepers: [:], largest: [fav, f.assets[6]], signals: [:],
            notCheckedInsideIDs: [], analyzedCount: 2))
        m.toggleLargest("rec")
        XCTAssertTrue(m.largestTicked.isEmpty)
        m.toggleLargest("big")
        XCTAssertEqual(m.largestTicked, ["big"])
    }

    func test_cancelledDialog_noLabels() async throws {
        let f = try makeModel(deleteBehavior: .cancel)
        let m = f.model
        m.toggle("acc")   // untick: would be a keep label if the delete went through
        await m.deleteTicked()
        XCTAssertEqual(m.state, .results)
        XCTAssertNil(m.errorMessage)
        XCTAssertTrue(try f.cache.labels().isEmpty)
        XCTAssertEqual(m.suggestions.count, 5)

        m.showingLargest = true
        m.toggleLargest("big")
        await m.deleteLargestTicked()
        XCTAssertTrue(try f.cache.labels().isEmpty)
        XCTAssertEqual(m.largestTicked, ["big"])
        XCTAssertEqual(m.largest.count, 7)
    }

    func test_analyse_runsPipeline_andCancelResets() async throws {
        let lib = FakePhotoLibrary(assets: [video("v1", size: 1), video("v2", offset: 5, size: 2)],
                                   authStatus: .authorized)
        let cache = try AnalysisCache(path: ":memory:")
        let m = VideoCleanUpModel(library: lib, pipeline: VideoPipeline(library: lib, cache: cache, worker: VisionWorker(), semantic: nil),
                                  cache: cache)
        m.range = range
        await m.onAppear()
        await m.analyse()
        XCTAssertEqual(m.state, .results)
        XCTAssertEqual(m.largest.map(\.id), ["v2", "v1"])
        m.cancelAnalysis()
        XCTAssertEqual(m.state, .idle)
        XCTAssertTrue(m.largest.isEmpty)
    }
}
