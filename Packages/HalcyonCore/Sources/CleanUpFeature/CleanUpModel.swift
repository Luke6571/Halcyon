import Foundation
import Observation
import AnalysisKit
import HalcyonStore
import LibraryKit
import PreferenceKit
import Recommender

public struct SuggestionGroup: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let keeper: AssetInfo?
    public let suggestions: [Suggestion]

    public init(id: UUID, keeper: AssetInfo?, suggestions: [Suggestion]) {
        self.id = id; self.keeper = keeper; self.suggestions = suggestions
    }
}

public enum ResultsTab: Sendable, Equatable { case toDelete, maybe, kept }

public enum ResultsFilter: Sendable, CaseIterable {
    case all, duplicates, screens, documents, savedImages, foodScenery, blurryDark, other, learned

    public var title: String {
        switch self {
        case .all: "All"
        case .duplicates: "Duplicates"
        case .screens: "Screens"
        case .documents: "Documents"
        case .savedImages: "Saved images"
        case .foodScenery: "Food & scenery"
        case .blurryDark: "Blurry & dark"
        case .other: "Other"
        case .learned: "Learned"
        }
    }
}

extension ResultsFilter {
    public func matches(_ s: Suggestion) -> Bool {
        switch s.kind {
        case .exactDuplicate, .nearDuplicate: return self == .all || self == .duplicates
        case .learned: return self == .all || self == .learned
        case .video: return self == .all
        case .clutter(let k):
            if self == .all { return true }
            switch k {
            case .screenshot, .screen: return self == .screens
            case .receipt, .document, .note, .ticketSign, .utility: return self == .documents
            case .savedImage: return self == .savedImages
            case .food, .scenery: return self == .foodScenery
            case .dark, .veryBlurry, .blurry, .accidental: return self == .blurryDark
            case .plainSurface, .lowQuality: return self == .other
            }
        }
    }
}

@MainActor @Observable
public final class CleanUpModel {
    public enum State: Equatable { case needsAccess, idle, analysing(AnalysisProgress), results, deleting }
    public enum SortOrder: Sendable { case mostLikelyToDelete, newestFirst, oldestFirst }

    public var range: DateRange
    public var sortOrder: SortOrder = .mostLikelyToDelete { didSet { regroup() } }
    public private(set) var state: State = .idle
    public private(set) var suggestions: [Suggestion] = []
    public private(set) var groups: [SuggestionGroup] = []
    public private(set) var ticked: Set<String> = []
    public var tab: ResultsTab = .toDelete
    public var filter: ResultsFilter = .all
    /// Passed to the analysis pipeline; the app binds this to the "downloadPreviews" setting.
    public var allowNetworkPreviews = true
    public private(set) var errorMessage: String?
    /// Informational, not an error (e.g. items skipped because they changed since the analysis).
    public private(set) var noticeMessage: String?
    public private(set) var unavailableCount = 0
    public private(set) var analyzedCount = 0

    private var keepers: [String: AssetInfo] = [:]
    private var semanticByID: [String: SemanticMatch] = [:]
    private var qualityByID: [String: QualitySignals] = [:]
    /// In-memory copy of the store's kept list (id -> modification date when kept).
    private var keptMap: [String: TimeInterval?] = [:]
    /// Ids that started ticked and were then toggled off by the user (the only keep labels we record).
    private var userRemoved: Set<String> = []
    /// Ids the user queued together with "Delete both": the only case where a photo and its kept copy may go in one batch.
    private var pairedForDeletion: Set<String> = []
    /// Review states to go back to with ⌘Z, most recent last.
    private var undoStack: [ReviewCheckpoint] = []
    private static let undoLimit = 100
    private var task: Task<Void, Never>?
    /// The most recently cancelled run, which may still be finishing; a new run waits for it.
    private var draining: Task<Void, Never>?
    private var runID = 0
    private let library: any PhotoLibrary
    private let pipeline: AnalysisPipeline
    private let cache: AnalysisCache
    private let preferences: PreferenceService?
    /// assetID -> preference feature vector from the last analysis (label snapshots and learned scores).
    private var features: [String: [Float]] = [:]
    func hasFeatures(_ assetID: String) -> Bool { features[assetID] != nil }
    /// Preference generation the last analysis is measured against. When Analyse ran before the first
    /// snapshot published, this is 1: the launch retrain (generation 1) reflects existing answers, not new ones.
    private var analysedGeneration: Int?

    public init(library: any PhotoLibrary, pipeline: AnalysisPipeline, cache: AnalysisCache,
                preferences: PreferenceService? = nil) {
        self.library = library
        self.pipeline = pipeline
        self.cache = cache
        self.preferences = preferences
        self.keptTotalCount = (try? cache.keptCount()) ?? 0
        let end = Date()
        self.range = DateRange(start: Calendar.current.date(byAdding: .month, value: -12, to: end) ?? end, end: end)
    }

    public var recoverableBytes: Int64 {
        suggestions.filter { ticked.contains($0.id) && !isKept($0) }.reduce(0) { $0 + ($1.asset.fileSize ?? 0) }
    }

    /// Ticked suggestions, ordered like `groups` flattened.
    public var toDeleteItems: [Suggestion] { groups.flatMap(\.suggestions).filter { ticked.contains($0.id) && !isKept($0) } }
    /// Unticked suggestions, same ordering.
    public var maybeItems: [Suggestion] { groups.flatMap(\.suggestions).filter { !ticked.contains($0.id) && !isKept($0) } }
    /// Kept suggestions whose modification date still matches what was kept.
    public var keptItems: [Suggestion] { groups.flatMap(\.suggestions).filter { isKept($0) } }
    private func items(_ tab: ResultsTab, _ filter: ResultsFilter) -> [Suggestion] {
        let base: [Suggestion]
        switch tab {
        case .toDelete: base = toDeleteItems
        case .maybe: base = maybeItems
        case .kept: base = keptItems
        }
        return filter == .all ? base : base.filter(filter.matches)
    }

    public func count(_ tab: ResultsTab, _ filter: ResultsFilter) -> Int { items(tab, filter).count }

    /// Current tab and filter, in group order.
    public var visibleItems: [Suggestion] { items(tab, filter) }

    func semanticMatch(for assetID: String) -> SemanticMatch? { semanticByID[assetID] }

    public func quality(for assetID: String) -> QualitySignals? { qualityByID[assetID] }
    /// Every asset analysed in the last run (for diagnostics export).
    public private(set) var analyzedAssets: [AssetInfo] = []
    /// How long each phase of the last completed Analyse took (for the diagnostics export).
    public private(set) var lastTimings: [PhaseTiming] = []

    /// The current preference model's P(remove) for an analysed photo; nil without a model or features.
    public func learnedScore(for assetID: String) -> Double? {
        guard let f = features[assetID] else { return nil }
        return preferences?.snapshot?.pRemove(f).map(Double.init)
    }

    /// How likely you are to want this suggestion deleted (0...1); drives the "Most likely to delete" sort.
    public func deleteLikelihood(_ s: Suggestion) -> Double {
        DeleteLikelihood.score(s, quality: qualityByID[s.id], semantic: semanticByID[s.id], learned: learnedScore(for: s.id))
    }

    /// True when Halcyon has learned from new answers since the last Analyse (the view shows a note).
    public var learnedSinceAnalysis: Bool {
        guard state == .results, let analysed = analysedGeneration,
              let current = preferences?.snapshot?.generation else { return false }
        return current != analysed
    }

    // MARK: Labels

    private func featureSnapshot(_ assetID: String) -> FeatureSnapshot? {
        features[assetID].map { FeatureSnapshot(version: pipeline.featureVersion, values: $0) }
    }

    /// Label writes are best-effort: a failure must never block the user's action.
    private func recordLabel(_ assetID: String, isRemove: Bool, source: String, features: FeatureSnapshot?) {
        _ = try? cache.recordLabel(assetID: assetID, isRemove: isRemove, source: source, features: features)
    }

    private func recordPair(winner: String, loser: String, source: String,
                            winnerFeatures: FeatureSnapshot?, loserFeatures: FeatureSnapshot?) {
        // Pairs are only useful with both snapshots.
        guard let w = winnerFeatures, let l = loserFeatures else { return }
        try? cache.recordPair(winnerID: winner, loserID: loser, source: source, winner: w, loser: l)
    }

    private func recordKeepAll(_ items: [Suggestion]) {
        for s in items {
            recordLabel(s.id, isRemove: false, source: PreferenceSources.cleanupKeepAll, features: featureSnapshot(s.id))
        }
    }

    /// Number of kept photos in the store (for confirmation text); 0 if the store can't be read.
    public private(set) var keptTotalCount: Int = 0
    /// Reset is only offered when it will actually run: not while analysing or deleting.
    public var canResetKept: Bool { (state == .results || state == .idle) && keptTotalCount > 0 }

    private func refreshKeptTotal() { keptTotalCount = (try? cache.keptCount()) ?? 0 }

    private func isKept(_ s: Suggestion) -> Bool {
        guard let stored = keptMap[s.id] else { return false }
        return stored == s.asset.modificationDate?.timeIntervalSince1970
    }

    private func markKept(_ items: [Suggestion]) -> Bool {
        do {
            try cache.markKept(items.map { (assetID: $0.id, modificationDate: $0.asset.modificationDate) })
            for s in items { keptMap[s.id] = .some(s.asset.modificationDate?.timeIntervalSince1970) }
            refreshKeptTotal()
            return true
        } catch {
            errorMessage = "Couldn't save kept photos: \(error.localizedDescription)"
            return false
        }
    }

    private func unmarkKept(_ ids: [String]) -> Bool {
        do {
            try cache.unmarkKept(assetIDs: ids)
            for id in ids {
                keptMap.removeValue(forKey: id)
                try? cache.deleteLabels(assetID: id, source: PreferenceSources.cleanupKeepAll)
            }
            refreshKeptTotal()
            return true
        } catch {
            errorMessage = "Couldn't update kept photos: \(error.localizedDescription)"
            return false
        }
    }

    public func keepAll(_ tab: ResultsTab) {
        guard state == .results else { return }
        let items: [Suggestion]
        switch tab {
        case .toDelete, .maybe: items = self.items(tab, filter)
        case .kept: return
        }
        guard !items.isEmpty else { return }
        let checkpoint = makeCheckpoint()
        guard markKept(items) else { return }
        recordKeepAll(items)
        ticked.subtract(items.map(\.id))
        pushUndo(checkpoint)
    }

    public func unkeep(_ id: String) {
        guard state == .results, let s = suggestions.first(where: { $0.id == id }), isKept(s) else { return }
        let checkpoint = makeCheckpoint()
        if unmarkKept([id]) {
            ticked.remove(id)
            pushUndo(checkpoint)
        }
    }

    public func resetKept() {
        guard state == .results || state == .idle else { return }
        do {
            let wasKept = keptItems.map(\.id)
            try cache.resetKept()
            keptMap = [:]
            refreshKeptTotal()
            ticked.subtract(wasKept)
            undoStack = []
        } catch {
            errorMessage = "Couldn't reset kept photos: \(error.localizedDescription)"
        }
    }

    /// Returns true only if the item actually changed tabs.
    @discardableResult
    public func move(_ id: String, to tab: ResultsTab) -> Bool {
        let checkpoint = makeCheckpoint()
        guard moveWithoutUndo(id, to: tab) else { return false }
        pushUndo(checkpoint)
        return true
    }

    private func moveWithoutUndo(_ id: String, to tab: ResultsTab) -> Bool {
        guard state == .results, let s = suggestions.first(where: { $0.id == id }) else { return false }
        switch tab {
        case .kept:
            guard !isKept(s), markKept([s]) else { return false }
            recordKeepAll([s])
            ticked.remove(id)
        case .toDelete:
            if keptMap[id] != nil, !unmarkKept([id]) { return false }
            ticked.insert(id)
            userRemoved.remove(id)
        case .maybe:
            if keptMap[id] != nil, !unmarkKept([id]) { return false }
            if ticked.remove(id) != nil, s.startsTicked { userRemoved.insert(id) }
        }
        return true
    }

    public func keeper(for s: Suggestion) -> AssetInfo? { s.keeperID.flatMap { keepers[$0] } }

    /// True when the asset is a ticked, non-kept suggestion (it will go when the user presses Delete).
    public func isQueuedForDeletion(_ assetID: String) -> Bool {
        guard ticked.contains(assetID), let s = suggestions.first(where: { $0.id == assetID }) else { return false }
        return !isKept(s)
    }

    /// The suggestion and its keeper, if both actions may proceed; sets a notice when the keeper is a favourite.
    private func pairForKeeperChange(_ id: String) -> (Suggestion, AssetInfo)? {
        guard state == .results, let s = suggestions.first(where: { $0.id == id }),
              let keeperID = s.keeperID, let keeper = keepers[keeperID] else { return nil }
        guard !keeper.isFavorite else {
            noticeMessage = "The other copy is a favourite, so Halcyon won't delete it. Unfavourite it in Photos first."
            return nil
        }
        return (s, keeper)
    }

    /// Queues the photo and the copy being kept. Nothing is deleted until `deleteTicked()`.
    @discardableResult
    public func deleteBoth(_ id: String) -> Bool {
        guard let (s, keeper) = pairForKeeperChange(id) else { return false }
        let checkpoint = makeCheckpoint()
        // A half-done deleteBoth is rolled back, so it is one step either way.
        guard deleteBoth(s, keeper) else { restore(checkpoint); return false }
        pushUndo(checkpoint)
        return true
    }

    private func deleteBoth(_ s: Suggestion, _ keeper: AssetInfo) -> Bool {
        let id = s.id
        // Other copies compared against this keeper would lose their kept copy: never delete them implicitly.
        for other in suggestions where other.id != s.id && other.id != keeper.id && other.keeperID == keeper.id
            && !pairedForDeletion.contains(other.id) {
            ticked.remove(other.id)
            userRemoved.remove(other.id)
        }
        pairedForDeletion.formUnion([s.id, keeper.id])
        if let existing = suggestions.first(where: { $0.id == keeper.id }) {
            guard moveWithoutUndo(existing.id, to: .toDelete) else { return false }
        } else {
            if keptMap[keeper.id] != nil, !unmarkKept([keeper.id]) { return false }
            suggestions.append(Suggestion(
                id: keeper.id, asset: keeper, groupID: s.groupID, keeperID: s.id,
                reason: "You chose to delete both copies", startsTicked: true,
                kind: s.kind))
            keepers[s.id] = s.asset
            ticked.insert(keeper.id)
        }
        guard moveWithoutUndo(id, to: .toDelete) else { regroup(); return false }
        regroup()
        return true
    }

    /// Keeps the photo and queues the copy that was being kept instead.
    @discardableResult
    public func swapKeeper(_ id: String) -> Bool {
        guard let (s, keeper) = pairForKeeperChange(id) else { return false }
        var checkpoint = makeCheckpoint()
        checkpoint.swap = (winner: s.id, loser: keeper.id)
        if !isKept(s) {
            guard markKept([s]) else { return false }
        }
        ticked.remove(s.id)
        userRemoved.remove(s.id)
        recordLabel(s.id, isRemove: false, source: PreferenceSources.viewerSwap, features: featureSnapshot(s.id))
        recordPair(winner: s.id, loser: keeper.id, source: PreferenceSources.viewerSwap,
                   winnerFeatures: featureSnapshot(s.id), loserFeatures: featureSnapshot(keeper.id))
        keepers[s.id] = s.asset

        // Re-point the rest of the group at the new keeper. Near-duplicates were only compared
        // with the old keeper, so they go to Maybe; exact copies are identical and keep their tick.
        suggestions = suggestions.map { other in
            guard other.id != s.id, other.id != keeper.id, other.keeperID == keeper.id else { return other }
            if !other.isExactDuplicate {
                ticked.remove(other.id)
                userRemoved.remove(other.id)
            }
            return Suggestion(id: other.id, asset: other.asset, groupID: other.groupID, keeperID: s.id,
                              reason: other.reason, startsTicked: other.startsTicked,
                              kind: other.kind)
        }
        if keptMap[keeper.id] != nil { _ = unmarkKept([keeper.id]) }
        let queued = Suggestion(id: keeper.id, asset: keeper, groupID: s.groupID, keeperID: s.id,
                                reason: "You preferred the other copy", startsTicked: true,
                                kind: s.kind)
        if let i = suggestions.firstIndex(where: { $0.id == keeper.id }) {
            suggestions[i] = queued
        } else {
            suggestions.append(queued)
        }
        ticked.insert(keeper.id)
        regroup()
        pushUndo(checkpoint)
        return true
    }

    public func onAppear() async {
        var status = library.authorizationStatus()
        if status == .notDetermined { status = await library.requestAuthorization() }
        switch status {
        case .authorized:
            if state == .needsAccess { state = .idle }
        case .limited, .denied, .notDetermined:
            // Limited access would hide most duplicates, so Halcyon asks for full access.
            state = .needsAccess
        }
    }

    public func analyse() async {
        if case .analysing = state { return }
        if state == .deleting || state == .needsAccess { return }
        state = .analysing(AnalysisProgress(processed: 0, total: 0, phase: .readingLibrary))
        undoStack = []
        errorMessage = nil
        noticeMessage = nil
        runID += 1
        let id = runID
        let cal = Calendar.current
        let start = cal.startOfDay(for: range.start)
        let endDay = cal.startOfDay(for: range.end)
        let end = cal.date(byAdding: .day, value: 1, to: endDay) ?? endDay
        let normalised = DateRange(start: start, end: max(start, end))
        if let old = draining {
            await old.value
            if draining == old { draining = nil }
            // Cancelled (or superseded) while waiting for the previous run to finish.
            guard runID == id else { return }
        }
        let pipeline = self.pipeline
        let allowNetworkPreviews = self.allowNetworkPreviews
        let preference = preferences?.snapshot
        let run = Task { [self] in
            do {
                let result = try await pipeline.run(range: normalised, allowNetworkPreviews: allowNetworkPreviews,
                                                    preference: preference) { progress in
                    Task { @MainActor in
                        guard self.runID == id, case .analysing = self.state else { return }
                        self.state = .analysing(progress)
                    }
                }
                try Task.checkCancellation()
                guard runID == id else { return }
                apply(result)
            } catch {
                // Errors from a cancelled or superseded run are treated as cancellation.
                guard runID == id, !Task.isCancelled, !(error is CancellationError) else { return }
                suggestions = []
                ticked = []
                keepers = [:]
                qualityByID = [:]
                features = [:]
                regroup()
                if case LibraryError.notAuthorized = error {
                    state = .needsAccess
                } else {
                    errorMessage = "Analysis failed: \(error.localizedDescription)"
                    state = .idle
                }
            }
        }
        task = run
        await run.value
        if runID == id { task = nil }
    }

    public func cancelAnalysis() {
        runID += 1
        if let task {
            task.cancel()
            draining = task
        }
        task = nil
        suggestions = []
        ticked = []
        keepers = [:]
        qualityByID = [:]
        features = [:]
        regroup()
        state = .idle
    }

    public func toggle(_ id: String) {
        guard state == .results else { return }
        guard let s = suggestions.first(where: { $0.id == id }), !isKept(s) else { return }
        pushUndo(makeCheckpoint())
        if ticked.contains(id) {
            ticked.remove(id)
            if s.startsTicked { userRemoved.insert(id) }
        } else {
            ticked.insert(id)
            userRemoved.remove(id)
        }
    }

    public func deleteTicked() async {
        guard state == .results, suggestions.contains(where: { ticked.contains($0.id) && !isKept($0) && filter.matches($0) }) else { return }
        let candidates = suggestions.filter { ticked.contains($0.id) && !isKept($0) && filter.matches($0) }
        state = .deleting

        // Re-check against the live library: the analysis may be stale.
        let current: [String: AssetInfo]
        do {
            let lookup = Set(candidates.map(\.id)).union(candidates.compactMap(\.keeperID))
            let fresh = try await library.assets(withIDs: Array(lookup))
            current = Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        } catch {
            errorMessage = "Couldn't delete: \(error.localizedDescription)"
            state = .results
            return
        }
        var safe: [String] = []
        var skipped = Set<String>()
        var noLongerSuggestible = Set<String>()
        let candidateIDs = Set(candidates.map(\.id))
        var pairConflicts = 0
        for s in candidates {
            let now = current[s.id]
            if now == nil || now?.isFavorite == true { noLongerSuggestible.insert(s.id) }
            // Never delete a photo together with its kept copy unless the user paired them with "Delete both".
            // Keeper-less (clutter) suggestions skip the keeper checks.
            var keeperAlsoGoing = false
            var keeperOK = true
            if let keeperID = s.keeperID {
                keeperAlsoGoing = candidateIDs.contains(keeperID)
                    && !(pairedForDeletion.contains(s.id) && pairedForDeletion.contains(keeperID))
                keeperOK = current[keeperID] != nil
            }
            if keeperAlsoGoing { pairConflicts += 1 }
            if let now, !now.isFavorite, !(now.isInUserAlbum && !s.asset.isInUserAlbum), keeperOK,
               !keeperAlsoGoing {
                safe.append(s.id)
            } else {
                skipped.insert(s.id)
            }
        }
        if !skipped.isEmpty {
            ticked.subtract(skipped)
            suggestions.removeAll { noLongerSuggestible.contains($0.id) }
            if pairConflicts > 0 {
                noticeMessage = "Skipped \(pairConflicts == 1 ? "1 photo" : "\(pairConflicts) photos") whose kept copy was also being deleted. Use Delete both (B) in the viewer to delete both copies."
            } else {
                noticeMessage = skipped.count == 1
                    ? "1 item changed since the analysis and was skipped. Analyse again to refresh."
                    : "\(skipped.count) items changed since the analysis and were skipped. Analyse again to refresh."
            }
        }
        guard !safe.isEmpty else {
            regroup()
            state = .results
            return
        }

        // Snapshots are taken now, while the photos still exist; labels are written only if the delete succeeds.
        let snapshots = Dictionary(uniqueKeysWithValues: Set(safe + candidates.compactMap(\.keeperID) + userRemoved)
            .compactMap { id in featureSnapshot(id).map { (id, $0) } })
        let safeIDs = Set(safe)
        let safeSuggestions = candidates.filter { safeIDs.contains($0.id) }

        do {
            let reported = try await library.delete(ids: safe)
            undoStack = []
            let removed = Set(safe)
            recordDeleteLabels(safeSuggestions, deleted: reported.intersection(removed), snapshots: snapshots)
            suggestions.removeAll { removed.contains($0.id) }
            ticked.subtract(removed)
            // Only items the user deliberately removed from the delete list are labelled as keeps.
            let keptNow = suggestions.filter { userRemoved.contains($0.id) && !ticked.contains($0.id) && !skipped.contains($0.id) && !isKept($0) }
            for s in keptNow {
                recordLabel(s.id, isRemove: false, source: PreferenceSources.cleanupUntick, features: snapshots[s.id])
            }
            if !keptNow.isEmpty { _ = markKept(keptNow) }
            regroup()
            state = .results
        } catch LibraryError.userCancelled {
            regroup()
            state = .results
        } catch {
            errorMessage = "Couldn't delete: \(error.localizedDescription)"
            regroup()
            state = .results
        }
    }

    /// Labels for photos the library confirmed deleted: removes for clutter and learned items, a pair
    /// (keeper beats copy) for deleted duplicates, and removes for both photos of a Delete both pair.
    private func recordDeleteLabels(_ items: [Suggestion], deleted: Set<String>, snapshots: [String: FeatureSnapshot]) {
        let gone = items.filter { deleted.contains($0.id) }
        let pairedGone = Set(gone.map(\.id)).intersection(pairedForDeletion)
        let keeperOf = Dictionary(gone.map { ($0.id, $0.keeperID) }, uniquingKeysWith: { a, _ in a })
        for s in gone {
            // Both photos of a Delete both pair went: each is a remove. (A stale pairing whose partner
            // was not deleted falls through to the ordinary rules.)
            let partnerGone = pairedGone.contains { other in
                other != s.id && (other == s.keeperID || keeperOf[other] == .some(s.id))
            }
            if pairedGone.contains(s.id), partnerGone {
                recordLabel(s.id, isRemove: true, source: PreferenceSources.deleteBoth, features: snapshots[s.id])
                continue
            }
            switch s.kind {
            case .clutter, .learned, .video:
                recordLabel(s.id, isRemove: true, source: PreferenceSources.cleanupDelete, features: snapshots[s.id])
            case .exactDuplicate, .nearDuplicate:
                guard let keeperID = s.keeperID, !deleted.contains(keeperID) else { continue }
                recordPair(winner: keeperID, loser: s.id, source: PreferenceSources.cleanupDelete,
                           winnerFeatures: snapshots[keeperID], loserFeatures: snapshots[s.id])
            }
        }
    }

    public func clearNotice() { noticeMessage = nil }

    public func clearError() { errorMessage = nil }

    @_spi(Testing) public func applyForTesting(_ result: AnalysisResult) { apply(result) }

    private func apply(_ result: AnalysisResult) {
        undoStack = []
        suggestions = result.suggestions
        keepers = result.keepers
        qualityByID = result.quality
        features = result.features
        semanticByID = result.semantic
        analyzedAssets = result.analyzedAssets
        lastTimings = result.timings
        analysedGeneration = preferences == nil ? nil : (result.preferenceGeneration ?? 1)
        filter = .all
        unavailableCount = result.unavailableCount
        analyzedCount = result.analyzedCount
        keptMap = (try? cache.keptModificationDates()) ?? [:]
        refreshKeptTotal()
        ticked = Set(result.suggestions.filter { $0.startsTicked && !isKept($0) }.map(\.id))
        userRemoved = []
        pairedForDeletion = []
        tab = .toDelete
        regroup()
        state = .results
    }

    private func regroup() {
        var order: [UUID] = []
        var buckets: [UUID: [Suggestion]] = [:]
        for s in suggestions {
            if buckets[s.groupID] == nil { order.append(s.groupID) }
            buckets[s.groupID, default: []].append(s)
        }
        let built = order.map { gid -> SuggestionGroup in
            let members = buckets[gid]!
            return SuggestionGroup(id: gid, keeper: members[0].keeperID.flatMap { keepers[$0] }, suggestions: members)
        }
        let newest = sortOrder != .oldestFirst
        // Keeper-less (clutter) groups sort by their earliest member.
        func sortDate(_ g: SuggestionGroup) -> Date? {
            g.keeper?.creationDate ?? g.suggestions.compactMap(\.asset.creationDate).min()
        }
        func byDate(_ a: SuggestionGroup, _ b: SuggestionGroup) -> Bool {
            switch (sortDate(a), sortDate(b)) {
            case let (x?, y?): return newest ? x > y : x < y
            case (_?, nil): return true
            default: return false
            }
        }
        guard sortOrder == .mostLikelyToDelete else { groups = built.sorted(by: byDate); return }
        // Most likely first: members by score, groups by their best member; ties newest first.
        var score: [String: Double] = [:]
        for s in suggestions { score[s.id] = deleteLikelihood(s) }
        let ranked = built.map { g in
            SuggestionGroup(id: g.id, keeper: g.keeper,
                            suggestions: g.suggestions.sorted { score[$0.id]! > score[$1.id]! })
        }
        func best(_ g: SuggestionGroup) -> Double { g.suggestions.map { score[$0.id]! }.max() ?? 0 }
        groups = ranked.sorted { a, b in
            let x = best(a), y = best(b)
            return x != y ? x > y : byDate(a, b)
        }
    }

    // MARK: Undo

    /// Everything a review action can change, so ⌘Z can put it back.
    private struct ReviewCheckpoint {
        var suggestions: [Suggestion]
        var ticked: Set<String>
        var userRemoved: Set<String>
        var keepers: [String: AssetInfo]
        var pairedForDeletion: Set<String>
        var keptMap: [String: TimeInterval?]
        /// Set for a swap: its preference labels are removed on undo.
        var swap: (winner: String, loser: String)?
    }

    /// True when there is a review action to undo.
    public var canUndo: Bool { state == .results && !undoStack.isEmpty }

    private func makeCheckpoint() -> ReviewCheckpoint {
        ReviewCheckpoint(suggestions: suggestions, ticked: ticked, userRemoved: userRemoved, keepers: keepers,
                         pairedForDeletion: pairedForDeletion, keptMap: keptMap)
    }

    private func pushUndo(_ c: ReviewCheckpoint) {
        undoStack.append(c)
        if undoStack.count > Self.undoLimit { undoStack.removeFirst(undoStack.count - Self.undoLimit) }
    }

    /// Reverts the last review action (tick, move, keep all, delete both, swap). Returns false when there is
    /// nothing to undo or the kept list couldn't be restored.
    @discardableResult
    public func undo() -> Bool {
        guard canUndo, let c = undoStack.popLast() else { return false }
        guard restore(c) else { undoStack.append(c); return false }
        return true
    }

    /// Puts the review state back, including the stored kept list; false if the store couldn't be updated.
    @discardableResult
    private func restore(_ c: ReviewCheckpoint) -> Bool {
        let nowKept = Set(keptMap.keys), thenKept = Set(c.keptMap.keys)
        let unkeep = nowKept.subtracting(thenKept)
        let rekeep = c.suggestions.filter { thenKept.subtracting(nowKept).contains($0.id) }
        if !unkeep.isEmpty, !unmarkKept(Array(unkeep)) { return false }
        if !rekeep.isEmpty, !markKept(rekeep) { return false }
        if let swap = c.swap {
            try? cache.deleteLabels(assetID: swap.winner, source: PreferenceSources.viewerSwap)
            try? cache.deletePair(winnerID: swap.winner, loserID: swap.loser, source: PreferenceSources.viewerSwap)
        }
        suggestions = c.suggestions
        ticked = c.ticked
        userRemoved = c.userRemoved
        keepers = c.keepers
        pairedForDeletion = c.pairedForDeletion
        keptMap = c.keptMap
        refreshKeptTotal()
        regroup()
        return true
    }
}
