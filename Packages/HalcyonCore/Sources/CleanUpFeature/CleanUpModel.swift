import Foundation
import Observation
import HalcyonStore
import LibraryKit
import Recommender

public struct SuggestionGroup: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let keeper: AssetInfo?
    public let suggestions: [Suggestion]
}

public enum ResultsTab: Sendable, Equatable { case toDelete, maybe, kept }

@MainActor @Observable
public final class CleanUpModel {
    public enum State: Equatable { case needsAccess, idle, analysing(AnalysisProgress), results, deleting }
    public enum SortOrder: Sendable { case newestFirst, oldestFirst }

    public var range: DateRange
    public var sortOrder: SortOrder = .newestFirst { didSet { regroup() } }
    public private(set) var state: State = .idle
    public private(set) var suggestions: [Suggestion] = []
    public private(set) var groups: [SuggestionGroup] = []
    public private(set) var ticked: Set<String> = []
    public var tab: ResultsTab = .toDelete
    /// Passed to the analysis pipeline; the app binds this to the "downloadPreviews" setting.
    public var allowNetworkPreviews = true
    public private(set) var errorMessage: String?
    /// Informational, not an error (e.g. items skipped because they changed since the analysis).
    public private(set) var noticeMessage: String?
    public private(set) var unavailableCount = 0
    public private(set) var analyzedCount = 0

    private var keepers: [String: AssetInfo] = [:]
    /// In-memory copy of the store's kept list (id -> modification date when kept).
    private var keptMap: [String: Date?] = [:]
    /// Ids that started ticked and were then toggled off by the user (the only keep labels we record).
    private var userRemoved: Set<String> = []
    private var task: Task<Void, Never>?
    /// The most recently cancelled run, which may still be finishing; a new run waits for it.
    private var draining: Task<Void, Never>?
    private var runID = 0
    private let library: any PhotoLibrary
    private let pipeline: AnalysisPipeline
    private let cache: AnalysisCache

    public init(library: any PhotoLibrary, pipeline: AnalysisPipeline, cache: AnalysisCache) {
        self.library = library
        self.pipeline = pipeline
        self.cache = cache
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
    /// Number of kept photos in the store (for confirmation text); 0 if the store can't be read.
    public private(set) var keptTotalCount: Int = 0
    /// Reset is only offered when it will actually run: not while analysing or deleting.
    public var canResetKept: Bool { (state == .results || state == .idle) && keptTotalCount > 0 }

    private func refreshKeptTotal() { keptTotalCount = (try? cache.keptCount()) ?? 0 }

    private func isKept(_ s: Suggestion) -> Bool {
        guard let stored = keptMap[s.id] else { return false }
        return stored == s.asset.modificationDate
    }

    private func markKept(_ items: [Suggestion]) -> Bool {
        do {
            try cache.markKept(items.map { (assetID: $0.id, modificationDate: $0.asset.modificationDate) })
            for s in items { keptMap[s.id] = .some(s.asset.modificationDate) }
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
            for id in ids { keptMap.removeValue(forKey: id) }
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
        case .toDelete: items = toDeleteItems
        case .maybe: items = maybeItems
        case .kept: return
        }
        guard !items.isEmpty, markKept(items) else { return }
        ticked.subtract(items.map(\.id))
    }

    public func unkeep(_ id: String) {
        guard state == .results, let s = suggestions.first(where: { $0.id == id }), isKept(s) else { return }
        if unmarkKept([id]) { ticked.remove(id) }
    }

    public func resetKept() {
        guard state == .results || state == .idle else { return }
        do {
            let wasKept = keptItems.map(\.id)
            try cache.resetKept()
            keptMap = [:]
            refreshKeptTotal()
            ticked.subtract(wasKept)
        } catch {
            errorMessage = "Couldn't reset kept photos: \(error.localizedDescription)"
        }
    }

    /// Returns true only if the item actually changed tabs.
    @discardableResult
    public func move(_ id: String, to tab: ResultsTab) -> Bool {
        guard state == .results, let s = suggestions.first(where: { $0.id == id }) else { return false }
        switch tab {
        case .kept:
            guard !isKept(s), markKept([s]) else { return false }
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

    public func keeper(for s: Suggestion) -> AssetInfo? { keepers[s.keeperID] }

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
        state = .analysing(AnalysisProgress(processed: 0, total: 0, phase: .fingerprinting))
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
        let run = Task { [self] in
            do {
                let result = try await pipeline.run(range: normalised, allowNetworkPreviews: allowNetworkPreviews) { progress in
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
        regroup()
        state = .idle
    }

    public func toggle(_ id: String) {
        guard state == .results else { return }
        guard let s = suggestions.first(where: { $0.id == id }), !isKept(s) else { return }
        if ticked.contains(id) {
            ticked.remove(id)
            if s.startsTicked { userRemoved.insert(id) }
        } else {
            ticked.insert(id)
            userRemoved.remove(id)
        }
    }

    public func deleteTicked() async {
        guard state == .results, suggestions.contains(where: { ticked.contains($0.id) && !isKept($0) }) else { return }
        let candidates = suggestions.filter { ticked.contains($0.id) && !isKept($0) }
        state = .deleting

        // Re-check against the live library: the analysis may be stale.
        let current: [String: AssetInfo]
        do {
            let lookup = Set(candidates.map(\.id)).union(candidates.map(\.keeperID))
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
        for s in candidates {
            let now = current[s.id]
            if now == nil || now?.isFavorite == true { noLongerSuggestible.insert(s.id) }
            if let now, !now.isFavorite, !(now.isInUserAlbum && !s.asset.isInUserAlbum), current[s.keeperID] != nil {
                safe.append(s.id)
            } else {
                skipped.insert(s.id)
            }
        }
        if !skipped.isEmpty {
            ticked.subtract(skipped)
            suggestions.removeAll { noLongerSuggestible.contains($0.id) }
            noticeMessage = skipped.count == 1
                ? "1 item changed since the analysis and was skipped. Analyse again to refresh."
                : "\(skipped.count) items changed since the analysis and were skipped. Analyse again to refresh."
        }
        guard !safe.isEmpty else {
            regroup()
            state = .results
            return
        }

        do {
            _ = try await library.delete(ids: safe)
            let removed = Set(safe)
            suggestions.removeAll { removed.contains($0.id) }
            ticked.subtract(removed)
            // Only items the user deliberately removed from the delete list are labelled as keeps.
            let keptNow = suggestions.filter { userRemoved.contains($0.id) && !ticked.contains($0.id) && !skipped.contains($0.id) && !isKept($0) }
            try? cache.recordKeep(assetIDs: keptNow.map(\.id), source: "cleanup-untick")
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

    public func clearNotice() { noticeMessage = nil }

    public func clearError() { errorMessage = nil }

    private func apply(_ result: AnalysisResult) {
        suggestions = result.suggestions
        keepers = result.keepers
        unavailableCount = result.unavailableCount
        analyzedCount = result.analyzedCount
        keptMap = (try? cache.keptModificationDates()) ?? [:]
        refreshKeptTotal()
        ticked = Set(result.suggestions.filter { $0.startsTicked && !isKept($0) }.map(\.id))
        userRemoved = []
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
            return SuggestionGroup(id: gid, keeper: keepers[members[0].keeperID], suggestions: members)
        }
        let newest = sortOrder == .newestFirst
        groups = built.sorted { a, b in
            switch (a.keeper?.creationDate, b.keeper?.creationDate) {
            case let (x?, y?): return newest ? x > y : x < y
            case (_?, nil): return true
            default: return false
            }
        }
    }
}
