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
    public private(set) var errorMessage: String?
    public private(set) var unavailableCount = 0
    public private(set) var analyzedCount = 0

    private var keepers: [String: AssetInfo] = [:]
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

    public func onAppear() async {
        var status = library.authorizationStatus()
        if status == .notDetermined { status = await library.requestAuthorization() }
        switch status {
        case .authorized, .limited:
            if state == .needsAccess { state = .idle }
        case .denied, .notDetermined:
            state = .needsAccess
        }
    }

    public func analyse() async {
        if case .analysing = state { return }
        if state == .deleting || state == .needsAccess { return }
        state = .analysing(AnalysisProgress(processed: 0, total: 0, phase: .fingerprinting))
        errorMessage = nil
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
                let result = try await pipeline.run(range: normalised) { progress in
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
                errorMessage = "Analysis failed: \(error.localizedDescription)"
                state = .idle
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
        if ticked.contains(id) { ticked.remove(id) } else if suggestions.contains(where: { $0.id == id }) { ticked.insert(id) }
    }

    public func deleteTicked() async {
        guard state == .results, !ticked.isEmpty else { return }
        let ids = suggestions.map(\.id).filter { ticked.contains($0) }
        state = .deleting
        do {
            _ = try await library.delete(ids: ids)
            let removed = Set(ids)
            suggestions.removeAll { removed.contains($0.id) }
            ticked.subtract(removed)
            let kept = suggestions.map(\.id).filter { !ticked.contains($0) }
            try? cache.recordKeep(assetIDs: kept, source: "cleanup-untick")
            regroup()
            state = .results
        } catch LibraryError.userCancelled {
            state = .results
        } catch {
            errorMessage = "Couldn't delete: \(error.localizedDescription)"
            state = .results
        }
    }

    public func clearError() { errorMessage = nil }

    private func apply(_ result: AnalysisResult) {
        suggestions = result.suggestions
        keepers = result.keepers
        unavailableCount = result.unavailableCount
        analyzedCount = result.analyzedCount
        ticked = Set(result.suggestions.filter(\.startsTicked).map(\.id))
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
