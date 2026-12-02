import XCTest
import AnalysisKit
@_spi(Testing) import CleanUpFeature
import HalcyonStore
import LibraryKit
import LibraryKitTesting
import TestSupport
import Recommender
import PreferenceKit

@MainActor
final class CleanUpModelTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    private var range: DateRange { DateRange(start: t0.addingTimeInterval(-10), end: t0.addingTimeInterval(100_000)) }

    private func info(_ id: String, offset: TimeInterval, size: Int64, album: Bool = false, fav: Bool = false) -> AssetInfo {
        AssetInfo(id: id, creationDate: t0.addingTimeInterval(offset), modificationDate: t0, mediaType: .image,
                  pixelWidth: 512, pixelHeight: 512, fileSize: size, isFavorite: fav, isScreenshot: false, isInUserAlbum: album, hasAdjustments: false)
    }

    /// Two near-duplicate pairs: (a1 keeper, b1) at t0 and (a2 keeper, b2) at t0+1000.
    private func makeModel(
        deleteBehavior: FakeDeleteBehavior = .succeed, authStatus: AuthStatus = .authorized,
        extraAssets: [AssetInfo] = [], extraThumbnails: [String: CGImage] = [:],
        originals: [String: Data] = [:]
    ) throws -> (CleanUpModel, FakePhotoLibrary, AnalysisCache) {
        let p1 = FixtureImages.noisePattern(seed: 1), p2 = FixtureImages.noisePattern(seed: 2)
        let lib = FakePhotoLibrary(
            assets: [info("a1", offset: 0, size: 1000), info("b1", offset: 1, size: 800),
                     info("a2", offset: 1000, size: 2000), info("b2", offset: 1001, size: 1500)] + extraAssets,
            // q0.8 keeps both pairs inside the auto-tick bound (measured 0.105 and 0.176).
            thumbnails: ["a1": p1, "b1": FixtureImages.jpegRoundTrip(p1, quality: 0.8),
                         "a2": p2, "b2": FixtureImages.jpegRoundTrip(p2, quality: 0.8)]
                .merging(extraThumbnails) { a, _ in a },
            originals: originals,
            deleteBehavior: deleteBehavior, authStatus: authStatus)
        let cache = try AnalysisCache(path: ":memory:")
        let pipeline = AnalysisPipeline(library: lib, cache: cache, worker: VisionWorker())
        let model = CleanUpModel(library: lib, pipeline: pipeline, cache: cache)
        model.range = range
        return (model, lib, cache)
    }

    func test_analyse_ticksPerStartsTicked() async throws {
        let (m, _, _) = try makeModel()
        await m.onAppear()
        await m.analyse()
        XCTAssertEqual(m.state, .results)
        XCTAssertEqual(Set(m.suggestions.map(\.id)), ["b1", "b2"])
        XCTAssertEqual(m.ticked, Set(m.suggestions.filter(\.startsTicked).map(\.id)))
        XCTAssertFalse(m.ticked.isEmpty)
        XCTAssertEqual(m.groups.count, 2)
        XCTAssertNotNil(m.groups.first?.keeper)
    }

    func test_cleanUpModel_keepsLastTimings() async throws {
        let (m, _, _) = try makeModel()
        XCTAssertEqual(m.lastTimings, [])
        await m.analyse()
        XCTAssertEqual(m.lastTimings.map(\.name), ["reading", "fingerprinting", "checksumming", "grouping"])
    }

    func test_toggle_updatesRecoverableBytes() async throws {
        let (m, _, _) = try makeModel()
        await m.analyse()
        XCTAssertEqual(m.recoverableBytes, 2300)
        m.toggle("b2")
        XCTAssertEqual(m.recoverableBytes, 800)
        m.toggle("b2")
        XCTAssertEqual(m.recoverableBytes, 2300)
    }

    func test_deleteTicked_passesOnlyTickedIds() async throws {
        let (m, lib, _) = try makeModel()
        await m.analyse()
        m.toggle("b2")
        await m.deleteTicked()
        let remaining = try await lib.assets(in: range, mediaTypes: [.image]).map(\.id)
        XCTAssertFalse(remaining.contains("b1"))
        XCTAssertTrue(remaining.contains("b2"))
        XCTAssertEqual(m.suggestions.map(\.id), ["b2"])
        XCTAssertEqual(m.groups.count, 1)
        XCTAssertEqual(m.state, .results)
    }

    func test_deleteTicked_recordsUserRemovedAsKeep() async throws {
        let (m, _, cache) = try makeModel()
        await m.analyse()
        m.toggle("b2")
        XCTAssertTrue(try cache.labels().isEmpty)
        await m.deleteTicked()
        let labels = try cache.labels()
        XCTAssertEqual(labels.map(\.assetID), ["b2"])
        XCTAssertEqual(labels.first?.source, "cleanup-untick")
    }

    func test_toDeleteItems_areTickedOnly_maybeItems_areUnticked() async throws {
        let (m, _, _) = try makeModel()
        await m.analyse()
        XCTAssertEqual(m.tab, .toDelete)
        XCTAssertEqual(Set(m.toDeleteItems.map(\.id)), m.ticked)
        XCTAssertEqual(Set(m.maybeItems.map(\.id)), Set(m.suggestions.map(\.id)).subtracting(m.ticked))
        m.toggle("b1")
        XCTAssertEqual(m.toDeleteItems.map(\.id), ["b2"])
        XCTAssertEqual(m.maybeItems.map(\.id), ["b1"])
        XCTAssertEqual(m.keeper(for: m.maybeItems[0])?.id, "a1")
    }

    func test_toggle_movesBetweenTabs() async throws {
        let (m, _, _) = try makeModel()
        await m.analyse()
        m.toggle("b2")
        XCTAssertFalse(m.toDeleteItems.contains { $0.id == "b2" })
        XCTAssertTrue(m.maybeItems.contains { $0.id == "b2" })
        m.toggle("b2")
        XCTAssertTrue(m.toDeleteItems.contains { $0.id == "b2" })
        XCTAssertFalse(m.maybeItems.contains { $0.id == "b2" })
    }

    func test_delete_tickedAlbumItem_isDeleted() async throws {
        let p = FixtureImages.noisePattern(seed: 9)
        let lib = FakePhotoLibrary(
            assets: [info("k", offset: 0, size: 1000), info("d", offset: 1, size: 800, album: true)],
            thumbnails: ["k": p, "d": FixtureImages.jpegRoundTrip(p, quality: 0.8)])
        let cache = try AnalysisCache(path: ":memory:")
        let m = CleanUpModel(library: lib, pipeline: AnalysisPipeline(library: lib, cache: cache, worker: VisionWorker()), cache: cache)
        m.range = range
        await m.analyse()
        XCTAssertEqual(m.suggestions.map(\.id), ["d"])
        if !m.ticked.contains("d") { m.toggle("d") }
        await m.deleteTicked()
        let requests = await lib.deleteRequests
        XCTAssertEqual(requests, [["d"]])
        XCTAssertNil(m.noticeMessage)
    }

    func test_delete_newlyAlbumed_isSkipped() async throws {
        let (m, lib, _) = try makeModel()
        await m.analyse()
        await lib.replace(info("b1", offset: 1, size: 800, album: true))
        await m.deleteTicked()
        let requests = await lib.deleteRequests
        XCTAssertEqual(requests, [["b2"]])
        XCTAssertEqual(m.noticeMessage, "1 item changed since the analysis and was skipped. Analyse again to refresh.")
    }

    /// Extra pair whose copy is in an album, so it starts as an untouched Maybe item.
    private func makeModelWithMaybe() throws -> (CleanUpModel, FakePhotoLibrary, AnalysisCache) {
        // Seed 4: the JPEG copy has no quality edge, so a3 stays the keeper (seed 3's aesthetics would flip it).
        let p3 = FixtureImages.noisePattern(seed: 4)
        return try makeModel(
            extraAssets: [info("a3", offset: 2000, size: 900), info("c3", offset: 2001, size: 700, album: true)],
            extraThumbnails: ["a3": p3, "c3": FixtureImages.jpegRoundTrip(p3, quality: 0.8)])
    }

    func test_deleteTicked_recordsOnlyUserRemovedAsKeep() async throws {
        let (m, _, cache) = try makeModelWithMaybe()
        await m.analyse()
        XCTAssertEqual(m.maybeItems.map(\.id), ["c3"], "album copy starts as an untouched Maybe item")
        m.toggle("b2")                  // user removes an auto-ticked item
        m.toggle("b1"); m.toggle("b1")  // off and back on: not a removal
        await m.deleteTicked()
        XCTAssertEqual(try cache.labels().map(\.assetID), ["b2"], "untouched Maybe c3 is not labelled")
    }

    func test_tabCounts_inSyncAfterDelete() async throws {
        let (m, _, _) = try makeModelWithMaybe()
        await m.analyse()
        XCTAssertEqual(m.toDeleteItems.count, 2)
        XCTAssertEqual(m.maybeItems.count, 1)
        await m.deleteTicked()
        XCTAssertEqual(m.toDeleteItems.count, 0)
        XCTAssertEqual(m.maybeItems.count, 1)
        XCTAssertEqual(m.toDeleteItems.count, m.ticked.count)
        XCTAssertEqual(m.maybeItems.count, m.suggestions.count - m.ticked.count)
    }

    func test_skipNotice_plural() async throws {
        let (m, lib, _) = try makeModel()
        await m.analyse()
        await lib.replace(info("b1", offset: 1, size: 800, fav: true))
        await lib.replace(info("b2", offset: 1001, size: 1500, fav: true))
        await m.deleteTicked()
        XCTAssertEqual(m.noticeMessage, "2 items changed since the analysis and were skipped. Analyse again to refresh.")
    }

    func test_newAnalysis_resetsTabToDelete() async throws {
        let (m, _, _) = try makeModel()
        await m.analyse()
        m.tab = .maybe
        await m.analyse()
        XCTAssertEqual(m.tab, .toDelete)
    }

    func test_deleteCancelled_leavesStateUntouched() async throws {
        let (m, _, cache) = try makeModel(deleteBehavior: .cancel)
        await m.analyse()
        m.toggle("b2")
        let before = (m.suggestions, m.ticked)
        await m.deleteTicked()
        XCTAssertEqual(m.state, .results)
        XCTAssertEqual(m.suggestions, before.0)
        XCTAssertEqual(m.ticked, before.1)
        XCTAssertNil(m.errorMessage)
        XCTAssertTrue(try cache.labels().isEmpty)
    }

    func test_deleteSkipsVanishedAssets() async throws {
        let (m, lib, _) = try makeModel()
        await m.analyse()
        // b1 vanishes from the library behind our back.
        _ = try await lib.delete(ids: ["b1"])
        await m.deleteTicked()
        XCTAssertTrue(m.suggestions.isEmpty)
        XCTAssertTrue(m.groups.isEmpty)
        XCTAssertEqual(m.state, .results)
        XCTAssertNil(m.errorMessage)
        XCTAssertEqual(m.noticeMessage, "1 item changed since the analysis and was skipped. Analyse again to refresh.")
    }

    func test_delete_skipsNewlyFavorited() async throws {
        let (m, lib, cache) = try makeModel()
        await m.analyse()
        XCTAssertEqual(m.ticked, ["b1", "b2"])
        await lib.replace(info("b1", offset: 1, size: 800, fav: true))
        await m.deleteTicked()
        let remaining = Set(try await lib.assets(in: range, mediaTypes: [.image]).map(\.id))
        XCTAssertEqual(remaining, ["a1", "b1", "a2"])
        let requests = await lib.deleteRequests
        XCTAssertEqual(requests, [["b2"]])
        XCTAssertFalse(m.suggestions.contains { $0.id == "b1" }, "a favorite is never suggested")
        XCTAssertTrue(m.ticked.isEmpty)
        XCTAssertEqual(m.noticeMessage, "1 item changed since the analysis and was skipped. Analyse again to refresh.")
        XCTAssertNil(m.errorMessage)
        XCTAssertTrue(try cache.labels().isEmpty, "skipped items are not recorded as user keeps")
        XCTAssertEqual(m.state, .results)
    }

    func test_delete_skipsWhenKeeperGone() async throws {
        let (m, lib, _) = try makeModel()
        await m.analyse()
        _ = try await lib.delete(ids: ["a1"])  // b1's keeper vanishes behind our back
        await m.deleteTicked()
        let remaining = Set(try await lib.assets(in: range, mediaTypes: [.image]).map(\.id))
        XCTAssertEqual(remaining, ["b1", "a2"])
        let requests = await lib.deleteRequests
        XCTAssertEqual(requests.last, ["b2"])
        XCTAssertFalse(m.ticked.contains("b1"))
        XCTAssertEqual(m.noticeMessage, "1 item changed since the analysis and was skipped. Analyse again to refresh.")
    }

    func test_delete_allSkipped_doesNotCallDelete() async throws {
        let (m, lib, _) = try makeModel()
        await m.analyse()
        m.toggle("b2")
        await lib.replace(info("b1", offset: 1, size: 800, album: true))
        await m.deleteTicked()
        let requests = await lib.deleteRequests
        XCTAssertTrue(requests.isEmpty)
        XCTAssertTrue(m.ticked.isEmpty)
        XCTAssertEqual(Set(m.suggestions.map(\.id)), ["b1", "b2"], "an album item stays shown, unticked")
        XCTAssertNotNil(m.noticeMessage)
        XCTAssertEqual(m.state, .results)
    }

    func test_deniedAuthorization_showsNeedsAccess() async throws {
        let (m, _, _) = try makeModel(authStatus: .denied)
        await m.onAppear()
        XCTAssertEqual(m.state, .needsAccess)
    }

    func test_limitedAuthorization_showsNeedsAccess() async throws {
        let (m, _, _) = try makeModel(authStatus: .limited)
        await m.onAppear()
        XCTAssertEqual(m.state, .needsAccess)
    }

    func test_analyse_notAuthorized_showsNeedsAccess() async throws {
        // Access revoked after onAppear: the library refuses to enumerate.
        let (m, _, _) = try makeModel(authStatus: .denied)
        await m.analyse()
        XCTAssertEqual(m.state, .needsAccess)
        XCTAssertNil(m.errorMessage)
    }

    func test_sortOrder_oldestFirst_reordersGroups() async throws {
        let (m, _, _) = try makeModel()
        await m.analyse()
        XCTAssertEqual(m.groups.compactMap(\.keeper?.id), ["a2", "a1"])
        m.sortOrder = .oldestFirst
        XCTAssertEqual(m.groups.compactMap(\.keeper?.id), ["a1", "a2"])
    }

    func test_mostLikelyToDelete_isDefault_andOrdersMaybe() throws {
        let (m, _, _) = try makeModel()
        XCTAssertEqual(m.sortOrder, .mostLikelyToDelete)
        // Newest first would be doc, blurry, saved; likelihood puts the saved image first and the document last.
        m.applyForTesting(AnalysisResult(suggestions: [
            clutter("doc", .document, ticked: false, offset: 3000),
            clutter("blurry", .blurry, ticked: false, offset: 2000),
            clutter("saved", .savedImage, ticked: false, offset: 1000),
        ], unavailableCount: 0, analyzedCount: 3))
        m.tab = .maybe
        XCTAssertEqual(m.visibleItems.map(\.id), ["saved", "blurry", "doc"])
        m.sortOrder = .newestFirst
        XCTAssertEqual(m.visibleItems.map(\.id), ["doc", "blurry", "saved"])
    }

    func test_deleteTicked_withNothingTicked_doesNothing() async throws {
        let (m, lib, _) = try makeModel()
        await m.analyse()
        m.toggle("b1"); m.toggle("b2")
        await m.deleteTicked()
        let remaining = try await lib.assets(in: range, mediaTypes: [.image]).count
        XCTAssertEqual(remaining, 4)
    }

    func test_cancelThenReanalyseThenCancel_endsIdle() async throws {
        let (m, _, _) = try makeModel()
        try await withTimeout(30) { @MainActor in
            let first = Task { await m.analyse() }
            await Task.yield()
            m.cancelAnalysis()
            let second = Task { await m.analyse() }
            await Task.yield()
            m.cancelAnalysis()
            await first.value
            await second.value
        }
        XCTAssertEqual(m.state, .idle)
        XCTAssertTrue(m.suggestions.isEmpty)
        XCTAssertTrue(m.groups.isEmpty)
        XCTAssertNil(m.errorMessage)
    }

    func test_analyse_includesWholeEndDay() async throws {
        let cal = Calendar.current
        let day1 = cal.startOfDay(for: t0)
        let day2 = cal.date(byAdding: .day, value: 1, to: day1)!
        func at(_ d: Date, _ h: Double) -> Date { d.addingTimeInterval(h * 3600) }
        func asset(_ id: String, _ d: Date) -> AssetInfo {
            AssetInfo(id: id, creationDate: d, modificationDate: d, mediaType: .image, pixelWidth: 512, pixelHeight: 512,
                      fileSize: 1, isFavorite: false, isScreenshot: false, isInUserAlbum: false, hasAdjustments: false)
        }
        let lib = FakePhotoLibrary(
            assets: [asset("early", at(day1, 0.5)), asset("late", at(day2, 23)), asset("outside", at(day2, 25))],
            thumbnails: ["early": FixtureImages.gradient(), "late": FixtureImages.checkerboard(),
                         "outside": FixtureImages.noisePattern(seed: 5)])
        let cache = try AnalysisCache(path: ":memory:")
        let m = CleanUpModel(library: lib, pipeline: AnalysisPipeline(library: lib, cache: cache, worker: VisionWorker()), cache: cache)
        m.range = DateRange(start: at(day1, 12), end: at(day2, 8))
        await m.analyse()
        XCTAssertEqual(m.analyzedCount, 2)
        let requested = await lib.thumbnailRequests
        XCTAssertEqual(Set(requested.keys), ["early", "late"])
    }

    // MARK: Keep all / Kept tab

    private func clutter(_ id: String, _ kind: ClutterKind, ticked: Bool, offset: TimeInterval = 5000) -> Suggestion {
        Suggestion(id: id, asset: info(id, offset: offset, size: 100), groupID: UUID(), keeperID: nil,
                   reason: "x", startsTicked: ticked, kind: .clutter(kind))
    }

    private func dup(_ id: String, keeper: String, ticked: Bool = true) -> Suggestion {
        Suggestion(id: id, asset: info(id, offset: 0, size: 100), groupID: UUID(), keeperID: keeper,
                   reason: "x", startsTicked: ticked, kind: .exactDuplicate)
    }

    private func filterModel() throws -> (CleanUpModel, FakePhotoLibrary) {
        let lib = FakePhotoLibrary(assets: [info("k", offset: 0, size: 1), info("d", offset: 0, size: 1),
                                            info("c", offset: 5000, size: 1), info("bl", offset: 5001, size: 1),
                                            info("sc", offset: 5002, size: 1)])
        let cache = try AnalysisCache(path: ":memory:")
        let m = CleanUpModel(library: lib, pipeline: AnalysisPipeline(library: lib, cache: cache, worker: VisionWorker()),
                             cache: cache)
        let keeper = info("k", offset: 0, size: 1)
        m.applyForTesting(AnalysisResult(
            suggestions: [dup("d", keeper: "k"), clutter("c", .dark, ticked: true), clutter("bl", .veryBlurry, ticked: false),
                          clutter("sc", .screenshot, ticked: false)],
            unavailableCount: 0, analyzedCount: 5, keepers: ["k": keeper],
            quality: ["c": QualitySignals(sharpness: 0.1, meanLuma: 0, darkFraction: 1, brightFraction: 0)]))
        return (m, lib)
    }

    func test_filter_counts() throws {
        let (m, _) = try filterModel()
        XCTAssertEqual(m.count(.toDelete, .all), 2)
        XCTAssertEqual(m.count(.toDelete, .duplicates), 1)
        XCTAssertEqual(m.count(.toDelete, .blurryDark), 1)
        XCTAssertEqual(m.count(.maybe, .blurryDark), 1)
        XCTAssertEqual(m.count(.maybe, .screens), 1)
        XCTAssertEqual(m.count(.maybe, .all), 2)
        XCTAssertEqual(m.count(.kept, .all), 0)
        m.tab = .maybe
        m.filter = .blurryDark
        XCTAssertEqual(m.visibleItems.map(\.id), ["bl"])
        m.filter = .all
        XCTAssertEqual(Set(m.visibleItems.map(\.id)), ["bl", "sc"])
        m.tab = .toDelete
        XCTAssertEqual(m.toDeleteItems.count, 2)
    }

    func test_deleteWithFilter_onlyDeletesVisible() async throws {
        let (m, lib) = try filterModel()
        m.filter = .blurryDark
        await m.deleteTicked()
        let deleted = await lib.deleteRequests
        XCTAssertEqual(deleted, [["c"]])
        XCTAssertTrue(m.ticked.contains("d"))
        // A filter with nothing ticked deletes nothing.
        m.filter = .screens
        await m.deleteTicked()
        let again = await lib.deleteRequests
        XCTAssertEqual(again, [["c"]])
    }

    func test_filters_mapKinds() {
        func s(_ k: SuggestionKind) -> Suggestion {
            Suggestion(id: "x", asset: info("x", offset: 0, size: 1), groupID: UUID(), keeperID: nil, reason: "",
                       startsTicked: false, kind: k)
        }
        let expected: [(ResultsFilter, [ClutterKind])] = [
            (.screens, [.screenshot, .screen]),
            (.documents, [.receipt, .document, .note, .ticketSign, .utility]),
            (.savedImages, [.savedImage]),
            (.foodScenery, [.food, .scenery]),
            (.blurryDark, [.dark, .veryBlurry, .blurry, .accidental]),
            (.other, [.plainSurface, .lowQuality]),
        ]
        for kind in ClutterKind.allCases {
            let owners = expected.filter { $0.1.contains(kind) }.map(\.0)
            XCTAssertEqual(owners.count, 1, "\(kind)")
            for f in ResultsFilter.allCases where f != .all {
                XCTAssertEqual(f.matches(s(.clutter(kind))), owners.contains(f), "\(f) \(kind)")
            }
        }
        XCTAssertTrue(ResultsFilter.learned.matches(s(.learned)))
        XCTAssertTrue(ResultsFilter.duplicates.matches(s(.exactDuplicate)))
        XCTAssertEqual(ResultsFilter.allCases.map(\.title), [
            "All", "Duplicates", "Screens", "Documents", "Saved images", "Food & scenery",
            "Blurry & dark", "Other", "Learned"])
    }

    func test_diagnosticsCSV_hasSemanticColumns() throws {
        let (m, _, _) = try makeModel()
        let b2 = info("b2", offset: 1001, size: 1500)
        m.applyForTesting(AnalysisResult(
            suggestions: [clutter("b2", asset: b2)], unavailableCount: 0, analyzedCount: 1,
            semantic: ["b2": SemanticMatch(category: .receipt, probability: 0.75, blackProbability: 0.125)],
            analyzedAssets: [b2]))
        let lines = CleanUpModel.diagnosticsCSV(m.diagnosticsRows()).split(separator: "\n")
        XCTAssertTrue(lines[0].contains("semanticCategory,semanticProbability,blackProbability"))
        XCTAssertTrue(lines[1].contains("receipt,0.75000,0.12500"), String(lines[1]))
    }

    func test_keepAll_respectsFilter() throws {
        let (m, _) = try filterModel()
        m.filter = .duplicates
        m.keepAll(.toDelete)
        XCTAssertEqual(m.keptItems.map(\.id), ["d"])
        XCTAssertEqual(m.toDeleteItems.map(\.id), ["c"])
    }

    func test_apply_resetsFilter() throws {
        let (m, _) = try filterModel()
        m.filter = .blurryDark
        m.applyForTesting(AnalysisResult(suggestions: [], unavailableCount: 0, analyzedCount: 0))
        XCTAssertEqual(m.filter, .all)
    }

    func test_quality_exposedForViewer() throws {
        let (m, _) = try filterModel()
        XCTAssertEqual(m.quality(for: "c")?.darkFraction, 1)
        XCTAssertNil(m.quality(for: "d"))
    }

    func test_keepAll_maybe_marksKept_andEmptiesTab() async throws {
        let (m, _, cache) = try makeModelWithMaybe()
        await m.analyse()
        m.keepAll(.maybe)
        XCTAssertTrue(m.maybeItems.isEmpty)
        XCTAssertEqual(m.keptItems.map(\.id), ["c3"])
        XCTAssertEqual(try cache.keptCount(), 1)
        XCTAssertEqual(m.keptTotalCount, 1)
        m.keepAll(.toDelete)
        XCTAssertTrue(m.toDeleteItems.isEmpty)
        XCTAssertTrue(m.ticked.isEmpty)
        XCTAssertEqual(Set(m.keptItems.map(\.id)), ["b1", "b2", "c3"])
        XCTAssertEqual(m.recoverableBytes, 0)
    }

    func test_keptPhoto_notSuggestedOnReanalysis() async throws {
        let (m, _, _) = try makeModel()
        await m.analyse()
        m.keepAll(.toDelete)
        await m.analyse()
        XCTAssertTrue(m.toDeleteItems.isEmpty)
        XCTAssertTrue(m.maybeItems.isEmpty)
        XCTAssertEqual(Set(m.keptItems.map(\.id)), ["b1", "b2"])
    }

    func test_keptPhoto_withSubSecondModificationDate_staysKeptOnReanalysis() async throws {
        // Real PhotoKit dates have fractions of a second; this one changes if saved as seconds since 1970 and read back as a Date.
        let mod = Date(timeIntervalSinceReferenceDate: 722_000_000.1)
        XCTAssertNotEqual(Date(timeIntervalSince1970: mod.timeIntervalSince1970), mod)
        let (m, lib, _) = try makeModel()
        for (id, offset, size) in [("b1", 1.0, Int64(800)), ("b2", 1001.0, Int64(1500))] {
            await lib.replace(AssetInfo(id: id, creationDate: t0.addingTimeInterval(offset), modificationDate: mod,
                                        mediaType: .image, pixelWidth: 512, pixelHeight: 512, fileSize: size,
                                        isFavorite: false, isScreenshot: false, isInUserAlbum: false, hasAdjustments: false))
        }
        await m.analyse()
        XCTAssertEqual(Set(m.toDeleteItems.map(\.id)), ["b1", "b2"])
        m.keepAll(.toDelete)
        await m.analyse()
        XCTAssertTrue(m.toDeleteItems.isEmpty)
        XCTAssertTrue(m.maybeItems.isEmpty)
        XCTAssertEqual(Set(m.keptItems.map(\.id)), ["b1", "b2"])
    }

    func test_keptButEdited_reappears() async throws {
        let (m, lib, _) = try makeModel()
        await m.analyse()
        m.keepAll(.toDelete)
        var edited = info("b1", offset: 1, size: 800)
        edited = AssetInfo(id: "b1", creationDate: edited.creationDate, modificationDate: t0.addingTimeInterval(500), mediaType: .image,
                           pixelWidth: 512, pixelHeight: 512, fileSize: 800, isFavorite: false, isScreenshot: false, isInUserAlbum: false, hasAdjustments: false)
        await lib.replace(edited)
        await m.analyse()
        XCTAssertEqual(m.keptItems.map(\.id), ["b2"])
        XCTAssertTrue((m.toDeleteItems + m.maybeItems).contains { $0.id == "b1" })
    }

    func test_keptPhoto_canStillBeKeeper() async throws {
        let (m, _, cache) = try makeModel()
        try cache.markKept([(assetID: "a1", modificationDate: t0)])
        await m.analyse()
        let b1 = try XCTUnwrap(m.suggestions.first { $0.id == "b1" })
        XCTAssertEqual(m.keeper(for: b1)?.id, "a1")
        XCTAssertTrue(m.toDeleteItems.contains { $0.id == "b1" })
    }

    func test_keptItems_notTickedAfterReanalysis() async throws {
        let (m, _, _) = try makeModel()
        await m.analyse()
        m.keepAll(.toDelete)
        await m.analyse()
        XCTAssertEqual(Set(m.keptItems.map(\.id)), ["b1", "b2"])
        XCTAssertTrue(m.ticked.isEmpty)
    }

    func test_unkeep_afterReanalysis_movesToMaybe() async throws {
        let (m, _, _) = try makeModel()
        await m.analyse()
        m.keepAll(.toDelete)
        await m.analyse()
        m.unkeep("b1")
        XCTAssertEqual(m.maybeItems.map(\.id), ["b1"])
        XCTAssertFalse(m.ticked.contains("b1"))
    }

    func test_resetKept_afterReanalysis_movesAllToMaybe() async throws {
        let (m, _, _) = try makeModel()
        await m.analyse()
        m.keepAll(.toDelete)
        await m.analyse()
        m.resetKept()
        XCTAssertEqual(Set(m.maybeItems.map(\.id)), ["b1", "b2"])
        XCTAssertTrue(m.ticked.isEmpty)
    }

    func test_unkeep_movesToMaybe() async throws {
        let (m, _, cache) = try makeModel()
        await m.analyse()
        m.keepAll(.toDelete)
        m.unkeep("b1")
        XCTAssertEqual(m.maybeItems.map(\.id), ["b1"])
        XCTAssertEqual(try cache.keptCount(), 1)
    }

    func test_resetKept_movesAllToMaybe() async throws {
        let (m, _, cache) = try makeModel()
        await m.analyse()
        m.keepAll(.toDelete)
        m.resetKept()
        XCTAssertTrue(m.keptItems.isEmpty)
        XCTAssertEqual(Set(m.maybeItems.map(\.id)), ["b1", "b2"])
        XCTAssertEqual(try cache.keptCount(), 0)
        XCTAssertEqual(m.keptTotalCount, 0)
    }

    func test_keptTotalCount_updatesAfterKeepAllAndReset() async throws {
        let (m, _, _) = try makeModel()
        XCTAssertEqual(m.keptTotalCount, 0)
        await m.analyse()
        m.keepAll(.toDelete)
        XCTAssertEqual(m.keptTotalCount, 2)
        m.unkeep("b1")
        XCTAssertEqual(m.keptTotalCount, 1)
        m.move("b1", to: .kept)
        XCTAssertEqual(m.keptTotalCount, 2)
        XCTAssertTrue(m.canResetKept)
        m.resetKept()
        XCTAssertEqual(m.keptTotalCount, 0)
        XCTAssertFalse(m.canResetKept)
    }

    func test_canResetKept_falseWhileAnalysing() async throws {
        let (m, lib, _) = try makeModel(deleteBehavior: .suspend)
        await m.analyse()
        m.move("b1", to: .kept)
        XCTAssertTrue(m.canResetKept)
        let deletion = Task { await m.deleteTicked() }
        var spins = 0
        while m.state != .deleting, spins < 100_000 { await Task.yield(); spins += 1 }
        XCTAssertEqual(m.state, .deleting)
        XCTAssertFalse(m.canResetKept)
        m.resetKept()
        XCTAssertGreaterThan(m.keptTotalCount, 0)
        await lib.releaseDelete()
        await deletion.value
        XCTAssertEqual(m.state, .results)
    }

    func test_move_returnsFalseWhenNotResults() async throws {
        let (m, _, _) = try makeModel()
        XCTAssertFalse(m.move("b1", to: .kept))
        await m.analyse()
        XCTAssertFalse(m.move("nope", to: .kept))
        XCTAssertTrue(m.move("b1", to: .kept))
        XCTAssertFalse(m.move("b1", to: .kept))
    }

    func test_successfulDelete_marksUserRemovedKept() async throws {
        let (m, _, cache) = try makeModel()
        await m.analyse()
        m.toggle("b2")
        await m.deleteTicked()
        XCTAssertEqual(try cache.keptModificationDates().keys.sorted(), ["b2"])
        XCTAssertEqual(m.keptItems.map(\.id), ["b2"])
    }

    func test_keepAll_emptyTab_noop() async throws {
        let (m, _, cache) = try makeModel()
        await m.analyse()
        m.keepAll(.maybe)
        XCTAssertEqual(try cache.keptCount(), 0)
        m.keepAll(.kept)
        XCTAssertEqual(try cache.keptCount(), 0)
        let (m2, _, cache2) = try makeModel()
        m2.keepAll(.toDelete)  // state != .results
        XCTAssertEqual(try cache2.keptCount(), 0)
    }

    func test_move_toEachTab() async throws {
        let (m, _, _) = try makeModel()
        await m.analyse()
        m.move("b1", to: .kept)
        XCTAssertEqual(m.keptItems.map(\.id), ["b1"])
        XCTAssertFalse(m.ticked.contains("b1"))
        m.move("b1", to: .toDelete)
        XCTAssertTrue(m.toDeleteItems.contains { $0.id == "b1" })
        XCTAssertTrue(m.keptItems.isEmpty)
        m.move("b1", to: .kept)
        m.move("b1", to: .maybe)
        XCTAssertEqual(m.maybeItems.map(\.id), ["b1"])
        XCTAssertTrue(m.keptItems.isEmpty)
        XCTAssertEqual(m.keptTotalCount, 0)
    }

    // MARK: Delete both / swap

    private static let notFavouriteNotice =
        "The other copy is a favourite, so Halcyon won't delete it. Unfavourite it in Photos first."

    /// Adds c1, a third near-duplicate of a1 (smaller file, so a1 stays the keeper).
    private func makeTripleModel() throws -> (CleanUpModel, FakePhotoLibrary, AnalysisCache) {
        let p1 = FixtureImages.noisePattern(seed: 1)
        return try makeModel(extraAssets: [info("c1", offset: 2, size: 700)],
                             extraThumbnails: ["c1": FixtureImages.jpegRoundTrip(p1, quality: 0.9)])
    }

    private func suggestion(_ m: CleanUpModel, _ id: String) -> Suggestion? { m.suggestions.first { $0.id == id } }

    // MARK: Undo (⌘Z)

    func test_undo_toggle_restoresTick() async throws {
        let (m, _, _) = try makeModel()
        await m.analyse()
        XCTAssertFalse(m.canUndo)
        m.toggle("b1")
        XCTAssertFalse(m.ticked.contains("b1"))
        XCTAssertTrue(m.canUndo)
        XCTAssertTrue(m.undo())
        XCTAssertTrue(m.ticked.contains("b1"))
        XCTAssertFalse(m.canUndo)
    }

    func test_undo_moveToKept_unmarksKeptInStore() async throws {
        let (m, _, cache) = try makeModel()
        await m.analyse()
        XCTAssertTrue(m.move("b1", to: .kept))
        XCTAssertEqual(Set(try cache.keptModificationDates().keys), ["b1"])
        XCTAssertTrue(m.undo())
        XCTAssertTrue(try cache.keptModificationDates().isEmpty)
        XCTAssertTrue(m.toDeleteItems.map(\.id).contains("b1"))
        XCTAssertTrue(m.ticked.contains("b1"))
        XCTAssertFalse(try cache.labels().contains { $0.assetID == "b1" })
    }

    func test_undo_moveOutOfKept_restoresKeptInStore() async throws {
        let (m, _, cache) = try makeModel()
        await m.analyse()
        m.move("b1", to: .kept)
        m.move("b1", to: .maybe)
        XCTAssertTrue(try cache.keptModificationDates().isEmpty)
        XCTAssertTrue(m.undo())
        XCTAssertEqual(Set(try cache.keptModificationDates().keys), ["b1"])
        XCTAssertEqual(m.keptItems.map(\.id), ["b1"])
    }

    func test_undo_keepAll_restoresEverything() async throws {
        let (m, _, cache) = try makeModel()
        await m.analyse()
        let before = m.ticked
        m.keepAll(.toDelete)
        XCTAssertTrue(m.toDeleteItems.isEmpty)
        XCTAssertTrue(m.undo())
        XCTAssertEqual(m.ticked, before)
        XCTAssertTrue(try cache.keptModificationDates().isEmpty)
    }

    func test_undo_deleteBoth_dropsQueuedKeeper() async throws {
        let (m, _, _) = try makeModel()
        await m.analyse()
        let before = Set(m.suggestions.map(\.id))
        XCTAssertTrue(m.deleteBoth("b1"))
        XCTAssertTrue(m.undo())
        XCTAssertEqual(Set(m.suggestions.map(\.id)), before)
        XCTAssertFalse(m.isQueuedForDeletion("a1"))
        XCTAssertFalse(m.canUndo, "deleteBoth is one undo step")
    }

    func test_undo_swap_restoresKeeper_andRemovesSwapLabels() async throws {
        let (m, _, cache) = try makeModel()
        await m.analyse()
        XCTAssertTrue(m.swapKeeper("b1"))
        XCTAssertTrue(m.undo())
        XCTAssertEqual(suggestion(m, "b1")?.keeperID, "a1")
        XCTAssertFalse(m.isQueuedForDeletion("a1"))
        XCTAssertTrue(try cache.keptModificationDates().isEmpty)
        XCTAssertFalse(try cache.labels().contains { $0.source == "viewer-swap" })
        let pairs = try await cache.trainingPairsAsync()
        XCTAssertFalse(pairs.contains { $0.source == "viewer-swap" })
    }

    func test_undo_severalSteps_inReverseOrder() async throws {
        let (m, _, _) = try makeModel()
        await m.analyse()
        m.toggle("b1")
        m.toggle("b2")
        XCTAssertTrue(m.undo())
        XCTAssertTrue(m.ticked.contains("b2"))
        XCTAssertFalse(m.ticked.contains("b1"))
        XCTAssertTrue(m.undo())
        XCTAssertTrue(m.ticked.contains("b1"))
    }

    func test_undo_clearedByDeleteAndAnalyse() async throws {
        let (m, _, _) = try makeModel()
        await m.analyse()
        m.toggle("b1")
        await m.analyse()
        XCTAssertFalse(m.canUndo)
        m.toggle("b1")
        await m.deleteTicked()
        XCTAssertFalse(m.canUndo)
        XCTAssertFalse(m.undo())
    }

    func test_deleteBoth_queuesPhotoAndKeeper() async throws {
        let (m, _, _) = try makeModel()
        await m.analyse()
        let before = m.recoverableBytes
        XCTAssertTrue(m.deleteBoth("b1"))
        let ids = Set(m.toDeleteItems.map(\.id))
        XCTAssertTrue(ids.isSuperset(of: ["a1", "b1"]))
        let a1 = try XCTUnwrap(suggestion(m, "a1"))
        XCTAssertEqual(a1.reason, "You chose to delete both copies")
        XCTAssertEqual(a1.keeperID, "b1")
        XCTAssertEqual(m.recoverableBytes, before + 1000)
        XCTAssertTrue(m.isQueuedForDeletion("a1"))
    }

    func test_deleteBoth_thenDelete_deletesBoth() async throws {
        let (m, lib, _) = try makeModel()
        await m.analyse()
        m.deleteBoth("b1")
        if m.ticked.contains("b2") { m.toggle("b2") }
        await m.deleteTicked()
        let last = await lib.deleteRequests.last
        XCTAssertEqual(Set(last ?? []), ["a1", "b1"])
    }

    func test_deleteBoth_twice_noDuplicateKeeper() async throws {
        let (m, _, _) = try makeTripleModel()
        await m.analyse()
        XCTAssertEqual(suggestion(m, "c1")?.keeperID, "a1", "fixture: c1 must share a1's group")
        m.deleteBoth("b1")
        m.deleteBoth("c1")
        XCTAssertEqual(m.suggestions.filter { $0.id == "a1" }.count, 1)
        XCTAssertTrue(Set(m.toDeleteItems.map(\.id)).isSuperset(of: ["a1", "b1", "c1"]))
    }

    func test_swap_keepsPhotoAndQueuesKeeper() async throws {
        let (m, lib, cache) = try makeModel()
        await m.analyse()
        XCTAssertTrue(m.swapKeeper("b1"))
        XCTAssertTrue(m.keptItems.map(\.id).contains("b1"))
        let a1 = try XCTUnwrap(m.toDeleteItems.first { $0.id == "a1" })
        XCTAssertEqual(a1.reason, "You preferred the other copy")
        XCTAssertEqual(a1.keeperID, "b1")
        XCTAssertEqual(m.keeper(for: a1)?.id, "b1")
        XCTAssertTrue(try cache.labels().contains { $0.assetID == "b1" && $0.label == "keep" && $0.source == "viewer-swap" })
        if m.ticked.contains("b2") { m.toggle("b2") }
        await m.deleteTicked()
        let last = await lib.deleteRequests.last
        XCTAssertEqual(Set(last ?? []), ["a1"])
    }

    func test_swap_repointsNearDuplicatesToMaybe() async throws {
        let (m, _, _) = try makeTripleModel()
        await m.analyse()
        XCTAssertEqual(suggestion(m, "c1")?.keeperID, "a1", "fixture: c1 must share a1's group")
        m.swapKeeper("b1")
        XCTAssertEqual(suggestion(m, "c1")?.keeperID, "b1")
        XCTAssertTrue(m.maybeItems.map(\.id).contains("c1"))
    }

    func test_swap_exactDuplicatesStayTicked() async throws {
        // Seed 4: the JPEG copy has no quality edge, so a3 stays the keeper (seed 3's aesthetics would flip it).
        let p3 = FixtureImages.noisePattern(seed: 4)
        let bytes = Data("same original".utf8)
        let (m, _, _) = try makeModel(
            extraAssets: [info("e1", offset: 5000, size: 500), info("e2", offset: 5001, size: 500), info("e3", offset: 5002, size: 500)],
            extraThumbnails: ["e1": p3, "e2": p3, "e3": p3],
            originals: ["e1": bytes, "e2": bytes, "e3": bytes])
        await m.analyse()
        XCTAssertEqual(suggestion(m, "e3")?.keeperID, "e1", "fixture: e1 keeps an exact group")
        XCTAssertEqual(suggestion(m, "e3")?.isExactDuplicate, true)
        m.swapKeeper("e2")
        XCTAssertEqual(suggestion(m, "e3")?.keeperID, "e2")
        XCTAssertTrue(m.toDeleteItems.map(\.id).contains("e3"))
        XCTAssertTrue(m.toDeleteItems.map(\.id).contains("e1"))
    }

    func test_favouriteKeeper_refused() async throws {
        let p4 = FixtureImages.noisePattern(seed: 4)
        let (m, _, _) = try makeModel(
            extraAssets: [info("f1", offset: 8000, size: 900, fav: true), info("g1", offset: 8001, size: 900)],
            extraThumbnails: ["f1": p4, "g1": FixtureImages.jpegRoundTrip(p4, quality: 0.8)])
        await m.analyse()
        XCTAssertEqual(suggestion(m, "g1")?.keeperID, "f1")
        let before = m.suggestions
        XCTAssertFalse(m.deleteBoth("g1"))
        XCTAssertEqual(m.noticeMessage, Self.notFavouriteNotice)
        XCTAssertFalse(m.swapKeeper("g1"))
        XCTAssertEqual(m.suggestions, before)
        XCTAssertFalse(m.isQueuedForDeletion("f1"))
    }

    func test_bothSwap_notInResults_noop() async throws {
        let (m, _, _) = try makeModel()
        XCTAssertFalse(m.deleteBoth("b1"))
        XCTAssertFalse(m.swapKeeper("b1"))
    }

    func test_deleteBoth_inTriple_otherMemberGoesToMaybe_notDeleted() async throws {
        let (m, lib, _) = try makeTripleModel()
        await m.analyse()
        XCTAssertEqual(suggestion(m, "c1")?.keeperID, "a1", "fixture: c1 must share a1's group")
        m.deleteBoth("b1")
        XCTAssertTrue(m.maybeItems.map(\.id).contains("c1"))
        if m.ticked.contains("b2") { m.toggle("b2") }
        await m.deleteTicked()
        let last = await lib.deleteRequests.last
        XCTAssertEqual(Set(last ?? []), ["a1", "b1"])
    }

    func test_deleteTicked_skipsPhotoWhoseKeeperIsInSameBatch_unlessPaired() async throws {
        let (m, lib, _) = try makeModel()
        await m.analyse()
        m.swapKeeper("b1")            // a1 queued, compared against b1
        m.move("b1", to: .toDelete)   // now b1's kept copy is queued too, without Delete both
        if m.ticked.contains("b2") { m.toggle("b2") }
        await m.deleteTicked()
        let deleted = Set(await lib.deleteRequests.last ?? [])
        XCTAssertFalse(deleted.isSuperset(of: ["a1", "b1"]), "never delete both copies without Delete both")
        XCTAssertNotNil(m.noticeMessage)
    }

    // MARK: - Keeper-less (clutter) suggestions

    private func clutter(_ id: String, group: UUID = UUID(), asset: AssetInfo) -> Suggestion {
        Suggestion(id: id, asset: asset, groupID: group, keeperID: nil, reason: "Very dark",
                   startsTicked: true, kind: .clutter(.dark))
    }

    func test_clutterSuggestion_deletesWithoutKeeper() async throws {
        let (m, lib, _) = try makeModel()
        let b2 = info("b2", offset: 1001, size: 1500)
        m.applyForTesting(AnalysisResult(suggestions: [clutter("b2", asset: b2)], unavailableCount: 0, analyzedCount: 1))
        XCTAssertNil(m.keeper(for: m.suggestions[0]))
        XCTAssertEqual(m.ticked, ["b2"])
        await m.deleteTicked()
        let requests = await lib.deleteRequests
        XCTAssertEqual(requests, [["b2"]])
        XCTAssertNil(m.noticeMessage)
    }

    func test_diagnosticsRows_includeUnsuggestedPhotos() throws {
        let (m, _, _) = try makeModel()
        let b2 = info("b2", offset: 1001, size: 1500)
        let c3 = info("c3", offset: 5, size: 900)
        m.applyForTesting(AnalysisResult(suggestions: [clutter("b2", asset: b2)], unavailableCount: 0, analyzedCount: 2,
                                         quality: ["c3": QualitySignals(sharpness: 0.01, meanLuma: 0.5, darkFraction: 0, brightFraction: 0)],
                                         analyzedAssets: [b2, c3]))
        let rows = m.diagnosticsRows()
        XCTAssertEqual(rows.map(\.asset.id), ["c3", "b2"]) // date order
        XCTAssertEqual(rows.map(\.tab), ["-", "To Delete"])
        XCTAssertEqual(rows[1].kind, "clutter:dark")
        XCTAssertEqual(rows[0].quality?.sharpness, 0.01)
        let csv = CleanUpModel.diagnosticsCSV(rows)
        let lines = csv.split(separator: "\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[0].hasPrefix("index,date,tab,kind,reason"))
        XCTAssertTrue(lines[2].contains("\"Very dark\""))
    }

    func test_clutterSuggestion_bothAndSwapRefused() throws {
        let (m, _, _) = try makeModel()
        let b2 = info("b2", offset: 1001, size: 1500)
        m.applyForTesting(AnalysisResult(suggestions: [clutter("b2", asset: b2)], unavailableCount: 0, analyzedCount: 1))
        XCTAssertFalse(m.deleteBoth("b2"))
        XCTAssertFalse(m.swapKeeper("b2"))
        XCTAssertNil(m.noticeMessage)
    }

    func test_groupsSortedWithoutKeeper() throws {
        let (m, _, _) = try makeModel()
        let early = info("b1", offset: 1, size: 800)
        let late = info("b2", offset: 1001, size: 1500)
        let dup = Suggestion(id: "b1x", asset: info("b1x", offset: 500, size: 1), groupID: UUID(), keeperID: "a1",
                             reason: "r", startsTicked: true, kind: .nearDuplicate)
        let keeperInfo = info("a1", offset: 500, size: 2)
        let sugs = [clutter("b1", asset: early), dup, clutter("b2", asset: late)]
        m.applyForTesting(AnalysisResult(suggestions: sugs, unavailableCount: 0, analyzedCount: 3, keepers: ["a1": keeperInfo]))
        m.sortOrder = .newestFirst
        XCTAssertEqual(m.groups.map { $0.suggestions[0].id }, ["b2", "b1x", "b1"], "newest first")
        m.sortOrder = .oldestFirst
        XCTAssertEqual(m.groups.map { $0.suggestions[0].id }, ["b1", "b1x", "b2"])
    }

    // MARK: Preference labels

    private func learnedSuggestion(_ id: String, ticked: Bool = true) -> Suggestion {
        Suggestion(id: id, asset: info(id, offset: 6000, size: 100), groupID: UUID(), keeperID: nil,
                   reason: "learned", startsTicked: ticked, kind: .learned)
    }

    private func features(_ ids: [String]) -> [String: [Float]] {
        Dictionary(uniqueKeysWithValues: ids.enumerated().map { i, id in (id, preferenceVector(remove: i % 2 == 0, i)) })
    }

    /// clutter c (ticked), learned lr (ticked), duplicate d of k, duplicate x of y (to be paired via Delete both),
    /// clutter u (ticked, to be unticked).
    private func labelModel(deleteBehavior: FakeDeleteBehavior = .succeed, preferences: PreferenceService? = nil,
                            features withFeatures: Bool = true)
        throws -> (CleanUpModel, FakePhotoLibrary, AnalysisCache) {
        let ids = ["k", "d", "y", "x", "c", "lr", "u"]
        let lib = FakePhotoLibrary(assets: ids.map { info($0, offset: 0, size: 1) }, deleteBehavior: deleteBehavior)
        let cache = try AnalysisCache(path: ":memory:")
        let m = CleanUpModel(library: lib, pipeline: AnalysisPipeline(library: lib, cache: cache, worker: VisionWorker()),
                             cache: cache, preferences: preferences)
        m.applyForTesting(AnalysisResult(
            suggestions: [dup("d", keeper: "k"), dup("x", keeper: "y"), clutter("c", .dark, ticked: true),
                          learnedSuggestion("lr"), clutter("u", .screenshot, ticked: true)],
            unavailableCount: 0, analyzedCount: ids.count,
            keepers: ["k": info("k", offset: 0, size: 1), "y": info("y", offset: 0, size: 1)],
            features: withFeatures ? features(ids) : [:]))
        return (m, lib, cache)
    }

    func test_deleteTicked_writesExpectedLabels() async throws {
        let (m, lib, cache) = try labelModel()
        XCTAssertTrue(m.deleteBoth("x"))
        m.toggle("u")
        await m.deleteTicked()
        let requests = await lib.deleteRequests
        XCTAssertEqual(requests.map(Set.init), [["d", "x", "y", "c", "lr"]])

        let singles = try await cache.trainingSinglesAsync()
        let bySource = Dictionary(grouping: singles, by: \.source).mapValues { Set($0.map(\.assetID)) }
        XCTAssertEqual(bySource["cleanup-delete"], ["c", "lr"])
        XCTAssertEqual(bySource["delete-both"], ["x", "y"])
        XCTAssertEqual(bySource["cleanup-untick"], ["u"])
        XCTAssertTrue(singles.filter { $0.source != "cleanup-untick" }.allSatisfy(\.isRemove))
        // Snapshots are stored as Float16.
        let stored = try XCTUnwrap(singles.first { $0.assetID == "c" }?.features.values)
        let expected = try XCTUnwrap(features(["k", "d", "y", "x", "c"])["c"])
        XCTAssertEqual(stored.count, expected.count)
        for (x, y) in zip(stored, expected) { XCTAssertEqual(x, y, accuracy: 1e-3) }

        let pairs = try await cache.trainingPairsAsync()
        XCTAssertEqual(pairs.map { "\($0.winnerID)>\($0.loserID)/\($0.source)" }, ["k>d/cleanup-delete"])

        let latest = try await cache.latestLabelsAsync()
        XCTAssertEqual(latest, ["c": true, "lr": true, "x": true, "y": true, "u": false],
                       "deleted duplicates get a pair only, no single label")
    }

    func test_deleteTicked_withoutFeatures_writesLabelsWithoutSnapshots() async throws {
        let (m, _, cache) = try labelModel(features: false)
        m.toggle("u")
        await m.deleteTicked()
        let latest = try await cache.latestLabelsAsync()
        XCTAssertEqual(latest, ["c": true, "lr": true, "u": false])
        let singles = try await cache.trainingSinglesAsync()
        XCTAssertTrue(singles.isEmpty)
        let pairs = try await cache.trainingPairsAsync()
        XCTAssertTrue(pairs.isEmpty)
    }

    func test_deleteCancelled_writesNoLabels() async throws {
        let (m, lib, cache) = try labelModel(deleteBehavior: .cancel)
        XCTAssertTrue(m.deleteBoth("x"))
        m.toggle("u")
        await m.deleteTicked()
        let requests = await lib.deleteRequests
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(try cache.labels().isEmpty)
        let pairs = try await cache.trainingPairsAsync()
        XCTAssertTrue(pairs.isEmpty)
    }

    func test_keepAll_andUnkeep_labels() async throws {
        let (m, _, cache) = try labelModel()
        m.toggle("u")                      // u moves to Maybe
        m.keepAll(.maybe)
        XCTAssertEqual(m.keptItems.map(\.id), ["u"])
        XCTAssertTrue(m.move("c", to: .kept))
        var labels = try cache.labels()
        XCTAssertEqual(Set(labels.map(\.assetID)), ["u", "c"])
        XCTAssertTrue(labels.allSatisfy { $0.source == "cleanup-keepall" && $0.label == "keep" })
        let singles = try await cache.trainingSinglesAsync()
        XCTAssertEqual(Set(singles.map(\.assetID)), ["u", "c"], "keep labels carry snapshots")

        m.unkeep("u")
        labels = try cache.labels()
        XCTAssertEqual(labels.map(\.assetID), ["c"])
    }

    func test_swap_writesPair() async throws {
        let (m, _, cache) = try labelModel()
        XCTAssertTrue(m.swapKeeper("d"))
        let singles = try await cache.trainingSinglesAsync()
        XCTAssertEqual(singles.map(\.assetID), ["d"])
        XCTAssertEqual(singles.first?.source, "viewer-swap")
        XCTAssertEqual(singles.first?.isRemove, false)
        XCTAssertEqual(Set(try cache.labels().map(\.source)), ["viewer-swap"], "no cleanup-keepall for the swap")
        let pairs = try await cache.trainingPairsAsync()
        XCTAssertEqual(pairs.map { "\($0.winnerID)>\($0.loserID)/\($0.source)" }, ["d>k/viewer-swap"])
    }

    func test_filterLearned() throws {
        let (m, _, _) = try labelModel()
        XCTAssertEqual(m.count(.toDelete, .learned), 1)
        XCTAssertEqual(m.count(.toDelete, .all), 5)
        XCTAssertEqual(m.count(.toDelete, .duplicates), 2)
        m.filter = .learned
        XCTAssertEqual(m.visibleItems.map(\.id), ["lr"])
    }

    func test_learnedScore() async throws {
        let cache = try AnalysisCache(path: ":memory:")
        try recordTrainLabels(cache)
        let service = PreferenceService(cache: cache)
        await service.retrainNow()
        let (m, _, _) = try labelModel(preferences: service)
        // features(): even indices lean "remove"; "k" is index 0, "d" is index 1.
        let remove = try XCTUnwrap(m.learnedScore(for: "k"))
        let keep = try XCTUnwrap(m.learnedScore(for: "d"))
        XCTAssertGreaterThan(remove, 0.5)
        XCTAssertLessThan(keep, 0.5)
        XCTAssertNil(m.learnedScore(for: "missing"))
        let (plain, _, _) = try labelModel()
        XCTAssertNil(plain.learnedScore(for: "k"))
    }

    func test_learnedSinceAnalysis_analyseBeforeLaunchRetrain() async throws {
        let (_, lib, cache) = try makeModel()
        let service = PreferenceService(cache: cache)
        let m = CleanUpModel(library: lib, pipeline: AnalysisPipeline(library: lib, cache: cache, worker: VisionWorker()),
                             cache: cache, preferences: service)
        m.range = range
        await m.analyse()
        XCTAssertEqual(m.state, .results)
        XCTAssertFalse(m.learnedSinceAnalysis)
        await service.retrainNow() // the launch retrain publishes after Analyse
        XCTAssertFalse(m.learnedSinceAnalysis)
        try cache.recordLabel(assetID: "z", isRemove: true, source: "train", features: nil)
        await service.retrainNow()
        XCTAssertTrue(m.learnedSinceAnalysis)
    }

    func test_learnedSinceAnalysis_flag() async throws {
        let (m, lib, cache) = try makeModel()
        let service = PreferenceService(cache: cache)
        await service.retrainNow()
        let withPrefs = CleanUpModel(library: lib, pipeline: AnalysisPipeline(library: lib, cache: cache, worker: VisionWorker()),
                                     cache: cache, preferences: service)
        withPrefs.range = range
        XCTAssertFalse(withPrefs.learnedSinceAnalysis)
        await withPrefs.analyse()
        XCTAssertEqual(withPrefs.state, .results)
        XCTAssertFalse(withPrefs.learnedSinceAnalysis)
        try cache.recordLabel(assetID: "z", isRemove: true, source: "train", features: nil)
        await service.retrainNow()
        XCTAssertTrue(withPrefs.learnedSinceAnalysis)
        await withPrefs.analyse()
        XCTAssertFalse(withPrefs.learnedSinceAnalysis)

        // Without a preference service the note never shows.
        await m.analyse()
        XCTAssertFalse(m.learnedSinceAnalysis)
    }
}
