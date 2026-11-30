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

public enum ResultsTab: Sendable, Equatable { case toDelete, maybe }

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
    public private(set) var errorMessage: String?
    /// Informational, not an error (e.g. items skipped because they changed since the analysis).
    public private(set) var noticeMessage: String?
    public private(set) var unavailableCount = 0
    public private(set) var analyzedCount = 0

    private var keepers: [String: AssetInfo] = [:]
    /// Ids that started ticked and were then toggled off by the user (the only keep labels we record).
    private var userRemoved: Set<String> = []
    private var task: Task<Void, Never>?
    private var runID = 0
    private let library: any PhotoLibrary
    private let pipeline: AnalysisPipeline
    private let cache: AnalysisCache

    public init(library: any PhotoLibrary, pipeline: AnalysisPipeline, cache: AnalysisCache) {
        self.library = library
        self.pipeline = pipeline
        self.cache = cache
        let end = Date()
        self.range = DateRange(start: Calendar.current.date(byAdding: .month, value: -12, to: end) ?? end, end: end)
    }

    public var recoverableBytes: Int64 {
        suggestions.filter { ticked.contains($0.id) }.reduce(0) { $0 + ($1.asset.fileSize ?? 0) }
    }

    /// Ticked suggestions, ordered like `groups` flattened.
    public var toDeleteItems: [Suggestion] { groups.flatMap(\.suggestions).filter { ticked.contains($0.id) } }
    /// Unticked suggestions, same ordering.
    public var maybeItems: [Suggestion] { groups.flatMap(\.suggestions).filter { !ticked.contains($0.id) } }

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
        let pipeline = self.pipeline
        let run = Task { [self] in
            do {
                let result = try await pipeline.run(range: normalised, allowNetworkPreviews: true) { progress in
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
        task?.cancel()
        task = nil
        suggestions = []
        ticked = []
        keepers = [:]
        regroup()
        state = .idle
    }

    public func toggle(_ id: String) {
        guard state == .results else { return }
        guard let s = suggestions.first(where: { $0.id == id }) else { return }
        if ticked.contains(id) {
            ticked.remove(id)
            if s.startsTicked { userRemoved.insert(id) }
        } else {
            ticked.insert(id)
            userRemoved.remove(id)
        }
    }

    public func deleteTicked() async {
        guard state == .results, !ticked.isEmpty else { return }
        let candidates = suggestions.filter { ticked.contains($0.id) }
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
            let kept = suggestions.map(\.id).filter { userRemoved.contains($0) && !ticked.contains($0) && !skipped.contains($0) }
            try? cache.recordKeep(assetIDs: kept, source: "cleanup-untick")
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
        ticked = Set(result.suggestions.filter(\.startsTicked).map(\.id))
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
