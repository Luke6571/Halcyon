import Foundation
import Observation
import AnalysisKit
import CleanUpFeature
import HalcyonStore
import LibraryKit
import PreferenceKit
import Recommender
import VideoKit

public enum VideoFilter: Sendable, CaseIterable {
    case all, duplicates, accidental, takes, screenRecordings, longBoring

    public var title: String {
        switch self {
        case .all: "All"
        case .duplicates: "Duplicates"
        case .accidental: "Short & accidental"
        case .takes: "Takes"
        case .screenRecordings: "Screen recordings"
        case .longBoring: "Long & boring"
        }
    }

    public func matches(_ s: Suggestion) -> Bool {
        if self == .all { return true }
        guard case .video(let kind) = s.kind else { return false }
        switch kind {
        case .exactDuplicate: return self == .duplicates
        case .accidental, .veryShort, .poorPoster: return self == .accidental
        case .take, .likelyTake: return self == .takes
        case .screenRecording: return self == .screenRecordings
        case .longBoring: return self == .longBoring
        }
    }
}

/// Mirrors `CleanUpModel` for videos: the same tabs, ticks, keeper safety and shared Kept list, plus a
/// "Largest" list for deleting big videos by hand. Label writes carry no feature snapshots.
@MainActor @Observable
public final class VideoCleanUpModel {
    public enum State: Equatable { case needsAccess, idle, analysing(VideoProgress), results, deleting }
    public enum SortOrder: Sendable { case newestFirst, oldestFirst }

    public var range: DateRange
    public var sortOrder: SortOrder = .newestFirst { didSet { regroup() } }
    public private(set) var state: State = .idle
    public private(set) var suggestions: [Suggestion] = []
    public private(set) var groups: [SuggestionGroup] = []
    public private(set) var ticked: Set<String> = []
    public var tab: ResultsTab = .toDelete
    public var filter: VideoFilter = .all
    /// Showing the Largest list instead of the suggestion tabs.
    public var showingLargest = false
    /// Passed to the analysis pipeline; the app binds this to the "downloadPreviews" setting.
    public var allowNetworkPreviews = true
    public private(set) var errorMessage: String?
    public private(set) var noticeMessage: String?
    public private(set) var notCheckedInside = 0
    public private(set) var stoppedFetchingEarly = false
    private var notCheckedIDs: Set<String> = []
    public private(set) var analyzedCount = 0
    /// Every video in the range, largest file first.
    public private(set) var largest: [AssetInfo] = []
    /// How long each phase of the last completed Analyse took (for the diagnostics export).
    public private(set) var lastTimings: [PhaseTiming] = []
    public private(set) var largestTicked: Set<String> = []
    public private(set) var keptTotalCount = 0

    private var keepers: [String: AssetInfo] = [:]
    private var signalsByID: [String: VideoSignals] = [:]
    private var keptMap: [String: TimeInterval?] = [:]
    private var userRemoved: Set<String> = []
    private var pairedForDeletion: Set<String> = []
    /// Review states to go back to with ⌘Z, most recent last.
    private var undoStack: [ReviewCheckpoint] = []
    private static let undoLimit = 100
    private var task: Task<Void, Never>?
    private var draining: Task<Void, Never>?
    private var runID = 0
    private let library: any PhotoLibrary
    private let pipeline: VideoPipeline
    private let cache: AnalysisCache

    public init(library: any PhotoLibrary, pipeline: VideoPipeline, cache: AnalysisCache) {
        self.library = library
        self.pipeline = pipeline
        self.cache = cache
        self.keptTotalCount = (try? cache.keptCount()) ?? 0
        let end = Date()
        self.range = DateRange(start: Calendar.current.date(byAdding: .month, value: -12, to: end) ?? end, end: end)
    }

    // MARK: Lists

    public var recoverableBytes: Int64 {
        suggestions.filter { ticked.contains($0.id) && !isKept($0) }.reduce(0) { $0 + ($1.asset.fileSize ?? 0) }
    }

    public var toDeleteItems: [Suggestion] { groups.flatMap(\.suggestions).filter { ticked.contains($0.id) && !isKept($0) } }
    public var maybeItems: [Suggestion] { groups.flatMap(\.suggestions).filter { !ticked.contains($0.id) && !isKept($0) } }
    public var keptItems: [Suggestion] { groups.flatMap(\.suggestions).filter { isKept($0) } }

    private func items(_ tab: ResultsTab, _ filter: VideoFilter) -> [Suggestion] {
        let base: [Suggestion]
        switch tab {
        case .toDelete: base = toDeleteItems
        case .maybe: base = maybeItems
        case .kept: base = keptItems
        }
        return filter == .all ? base : base.filter(filter.matches)
    }

    public func count(_ tab: ResultsTab, _ filter: VideoFilter) -> Int { items(tab, filter).count }
    public var visibleItems: [Suggestion] { items(tab, filter) }

    public func keeper(for s: Suggestion) -> AssetInfo? { s.keeperID.flatMap { keepers[$0] } }
    public func signals(for assetID: String) -> VideoSignals? { signalsByID[assetID] }

    public func isQueuedForDeletion(_ assetID: String) -> Bool {
        guard ticked.contains(assetID), let s = suggestions.first(where: { $0.id == assetID }) else { return false }
        return !isKept(s)
    }

    /// Every video of the last run, in date order, with its current placement and signals.
    public func diagnosticsRows() -> [VideoDiagnosticsRow] {
        let byID = Dictionary(suggestions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let videos = largest.sorted { ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast) }
        return videos.enumerated().map { i, a in
            let s = byID[a.id], sig = signalsByID[a.id]
            return VideoDiagnosticsRow(
                index: i + 1, asset: a, kind: s.map { Self.videoKindName($0.kind) } ?? "-", reason: s?.reason ?? "",
                ticked: ticked.contains(a.id) && !(s.map(isKept) ?? false), signals: sig,
                notCheckedInside: notCheckedIDs.contains(a.id))
        }
    }

    // MARK: Labels and Kept

    /// Label writes are best-effort and snapshot-less: a failure must never block the user's action.
    private func recordLabel(_ assetID: String, isRemove: Bool, source: String) {
        _ = try? cache.recordLabel(assetID: assetID, isRemove: isRemove, source: source, features: nil)
    }

    private func recordKeepAll(_ items: [Suggestion]) {
        for s in items { recordLabel(s.id, isRemove: false, source: PreferenceSources.videosKeepAll) }
    }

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
            errorMessage = "Couldn't save kept videos: \(error.localizedDescription)"
            return false
        }
    }

    private func unmarkKept(_ ids: [String]) -> Bool {
        do {
            try cache.unmarkKept(assetIDs: ids)
            for id in ids {
                keptMap.removeValue(forKey: id)
                try? cache.deleteLabels(assetID: id, source: PreferenceSources.videosKeepAll)
            }
            refreshKeptTotal()
            return true
        } catch {
            errorMessage = "Couldn't update kept videos: \(error.localizedDescription)"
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

    // MARK: Keeper changes

    private func pairForKeeperChange(_ id: String) -> (Suggestion, AssetInfo)? {
        guard state == .results, let s = suggestions.first(where: { $0.id == id }),
              let keeperID = s.keeperID, let keeper = keepers[keeperID] else { return nil }
        guard !keeper.isFavorite else {
            noticeMessage = "The other video is a favourite, so Halcyon won't delete it. Unfavourite it in Photos first."
            return nil
        }
        return (s, keeper)
    }

    /// Queues the video and the one being kept. Nothing is deleted until `deleteTicked()`.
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
                reason: "You chose to delete both videos", startsTicked: true, kind: s.kind))
            keepers[s.id] = s.asset
            ticked.insert(keeper.id)
        }
        guard moveWithoutUndo(id, to: .toDelete) else { regroup(); return false }
        regroup()
        return true
    }

    /// Keeps the video and queues the one that was being kept instead.
    @discardableResult
    public func swapKeeper(_ id: String) -> Bool {
        guard let (s, keeper) = pairForKeeperChange(id) else { return false }
        var checkpoint = makeCheckpoint()
        checkpoint.swapWinner = s.id
        if !isKept(s) {
            guard markKept([s]) else { return false }
        }
        ticked.remove(s.id)
        userRemoved.remove(s.id)
        recordLabel(s.id, isRemove: false, source: PreferenceSources.videosSwap)
        keepers[s.id] = s.asset

        // Other copies were only compared with the old keeper: exact copies are identical and keep their tick,
        // anything else goes to Maybe.
        suggestions = suggestions.map { other in
            guard other.id != s.id, other.id != keeper.id, other.keeperID == keeper.id else { return other }
            if !other.isExactDuplicate {
                ticked.remove(other.id)
                userRemoved.remove(other.id)
            }
            return Suggestion(id: other.id, asset: other.asset, groupID: other.groupID, keeperID: s.id,
                              reason: other.reason, startsTicked: other.startsTicked, kind: other.kind)
        }
        if keptMap[keeper.id] != nil { _ = unmarkKept([keeper.id]) }
        let queued = Suggestion(id: keeper.id, asset: keeper, groupID: s.groupID, keeperID: s.id,
                                reason: "You preferred the other video", startsTicked: true, kind: s.kind)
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

    // MARK: Analysis

    public func onAppear() async {
        var status = library.authorizationStatus()
        if status == .notDetermined { status = await library.requestAuthorization() }
        switch status {
        case .authorized:
            if state == .needsAccess { state = .idle }
        case .limited, .denied, .notDetermined:
            state = .needsAccess
        }
    }

    public func analyse() async {
        if case .analysing = state { return }
        if state == .deleting || state == .needsAccess { return }
        state = .analysing(VideoProgress(phase: .readingLibrary, processed: 0, total: 0))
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
            guard runID == id else { return }
        }
        let pipeline = self.pipeline
        let allowNetwork = self.allowNetworkPreviews
        let run = Task { [self] in
            do {
                let result = try await pipeline.run(range: normalised, allowNetwork: allowNetwork) { progress in
                    Task { @MainActor in
                        guard self.runID == id, case .analysing = self.state else { return }
                        self.state = .analysing(progress)
                    }
                }
                try Task.checkCancellation()
                guard runID == id else { return }
                apply(result)
            } catch {
                guard runID == id, !Task.isCancelled, !(error is CancellationError) else { return }
                clearResults()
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
        clearResults()
        state = .idle
    }

    private func clearResults() {
        suggestions = []
        ticked = []
        keepers = [:]
        signalsByID = [:]
        largest = []
        largestTicked = []
        notCheckedIDs = []
        stoppedFetchingEarly = false
        regroup()
    }

    // MARK: Deleting

    /// Outcome of the live re-check shared by both delete paths.
    private func liveAssets(_ ids: Set<String>) async -> [String: AssetInfo]? {
        do {
            let fresh = try await library.assets(withIDs: Array(ids))
            return Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        } catch {
            errorMessage = "Couldn't delete: \(error.localizedDescription)"
            return nil
        }
    }

    private func skippedNotice(_ count: Int) -> String {
        count == 1
            ? "1 item changed since the analysis and was skipped. Analyse again to refresh."
            : "\(count) items changed since the analysis and were skipped. Analyse again to refresh."
    }

    public func deleteTicked() async {
        guard state == .results, suggestions.contains(where: { ticked.contains($0.id) && !isKept($0) && filter.matches($0) }) else { return }
        let candidates = suggestions.filter { ticked.contains($0.id) && !isKept($0) && filter.matches($0) }
        state = .deleting

        guard let current = await liveAssets(Set(candidates.map(\.id)).union(candidates.compactMap(\.keeperID))) else {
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
            // Never delete a video together with its kept copy unless the user paired them with "Delete both".
            var keeperAlsoGoing = false
            var keeperOK = true
            if let keeperID = s.keeperID {
                keeperAlsoGoing = candidateIDs.contains(keeperID)
                    && !(pairedForDeletion.contains(s.id) && pairedForDeletion.contains(keeperID))
                keeperOK = current[keeperID] != nil
            }
            if keeperAlsoGoing { pairConflicts += 1 }
            if let now, !now.isFavorite, !(now.isInUserAlbum && !s.asset.isInUserAlbum), keeperOK, !keeperAlsoGoing {
                safe.append(s.id)
            } else {
                skipped.insert(s.id)
            }
        }
        if !skipped.isEmpty {
            ticked.subtract(skipped)
            suggestions.removeAll { noLongerSuggestible.contains($0.id) }
            if pairConflicts > 0 {
                noticeMessage = "Skipped \(pairConflicts == 1 ? "1 video" : "\(pairConflicts) videos") whose kept copy was also being deleted. Use Delete both in the viewer to delete both copies."
            } else {
                noticeMessage = skippedNotice(skipped.count)
            }
        }
        guard !safe.isEmpty else {
            regroup()
            state = .results
            return
        }

        do {
            // Labels are written only once the library confirms the delete (a cancelled dialog writes none).
            let reported = try await library.delete(ids: safe)
            undoStack = []
            let removed = Set(safe)
            for id in reported.intersection(removed) {
                recordLabel(id, isRemove: true, source: PreferenceSources.videosDelete)
            }
            suggestions.removeAll { removed.contains($0.id) }
            ticked.subtract(removed)
            largest.removeAll { removed.contains($0.id) }
            largestTicked.subtract(removed)
            // Only items the user deliberately removed from the delete list are labelled as keeps.
            let keptNow = suggestions.filter { userRemoved.contains($0.id) && !ticked.contains($0.id) && !skipped.contains($0.id) && !isKept($0) }
            for s in keptNow { recordLabel(s.id, isRemove: false, source: PreferenceSources.videosUntick) }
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

    // MARK: Largest

    public func toggleLargest(_ id: String) {
        guard state == .results, let asset = largest.first(where: { $0.id == id }), !asset.isFavorite else { return }
        pushUndo(makeCheckpoint())
        if !largestTicked.insert(id).inserted { largestTicked.remove(id) }
    }

    /// Deletes the ticked Largest videos through the same live re-check and system dialog as `deleteTicked()`.
    public func deleteLargestTicked() async {
        guard state == .results else { return }
        let candidates = largest.filter { largestTicked.contains($0.id) }
        guard !candidates.isEmpty else { return }
        state = .deleting
        guard let current = await liveAssets(Set(candidates.map(\.id))) else {
            state = .results
            return
        }
        var safe: [String] = []
        var skipped = Set<String>()
        for a in candidates {
            if let now = current[a.id], !now.isFavorite, !(now.isInUserAlbum && !a.isInUserAlbum) {
                safe.append(a.id)
            } else {
                skipped.insert(a.id)
            }
        }
        let vanished = Set(candidates.map(\.id).filter { current[$0] == nil })
        if !skipped.isEmpty {
            largestTicked.subtract(skipped)
            noticeMessage = skippedNotice(skipped.count)
        }
        if !vanished.isEmpty {
            largest.removeAll { vanished.contains($0.id) }
            suggestions.removeAll { vanished.contains($0.id) }
            ticked.subtract(vanished)
        }
        guard !safe.isEmpty else {
            regroup()
            state = .results
            return
        }
        do {
            let reported = try await library.delete(ids: safe)
            undoStack = []
            let removed = reported.intersection(Set(safe))
            for id in removed { recordLabel(id, isRemove: true, source: PreferenceSources.videosDelete) }
            largest.removeAll { removed.contains($0.id) }
            largestTicked.subtract(removed)
            suggestions.removeAll { removed.contains($0.id) }
            ticked.subtract(removed)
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

    @_spi(Testing) public func applyForTesting(_ result: VideoAnalysisResult) { apply(result) }

    private func apply(_ result: VideoAnalysisResult) {
        undoStack = []
        suggestions = result.suggestions
        keepers = result.keepers
        signalsByID = result.signals
        largest = result.largest
        lastTimings = result.timings
        largestTicked = []
        notCheckedIDs = result.notCheckedInsideIDs
        notCheckedInside = result.notCheckedInside
        stoppedFetchingEarly = result.stoppedFetchingEarly
        analyzedCount = result.analyzedCount
        filter = .all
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
        let newest = sortOrder == .newestFirst
        func sortDate(_ g: SuggestionGroup) -> Date? {
            g.keeper?.creationDate ?? g.suggestions.compactMap(\.asset.creationDate).min()
        }
        groups = built.sorted { a, b in
            switch (sortDate(a), sortDate(b)) {
            case let (x?, y?): return newest ? x > y : x < y
            case (_?, nil): return true
            default: return false
            }
        }
    }

    // MARK: Undo

    /// Everything a review action can change, so ⌘Z can put it back.
    private struct ReviewCheckpoint {
        var suggestions: [Suggestion]
        var ticked: Set<String>
        var largestTicked: Set<String>
        var userRemoved: Set<String>
        var keepers: [String: AssetInfo]
        var pairedForDeletion: Set<String>
        var keptMap: [String: TimeInterval?]
        /// Set for a swap: its keep label is removed on undo.
        var swapWinner: String?
    }

    /// True when there is a review action to undo.
    public var canUndo: Bool { state == .results && !undoStack.isEmpty }

    private func makeCheckpoint() -> ReviewCheckpoint {
        ReviewCheckpoint(suggestions: suggestions, ticked: ticked, largestTicked: largestTicked,
                         userRemoved: userRemoved, keepers: keepers, pairedForDeletion: pairedForDeletion,
                         keptMap: keptMap)
    }

    private func pushUndo(_ c: ReviewCheckpoint) {
        undoStack.append(c)
        if undoStack.count > Self.undoLimit { undoStack.removeFirst(undoStack.count - Self.undoLimit) }
    }

    /// Reverts the last review action. Returns false when there is nothing to undo or the kept list couldn't be
    /// restored.
    @discardableResult
    public func undo() -> Bool {
        guard canUndo, let c = undoStack.popLast() else { return false }
        guard restore(c) else { undoStack.append(c); return false }
        return true
    }

    @discardableResult
    private func restore(_ c: ReviewCheckpoint) -> Bool {
        let nowKept = Set(keptMap.keys), thenKept = Set(c.keptMap.keys)
        let unkeep = nowKept.subtracting(thenKept)
        let rekeep = c.suggestions.filter { thenKept.subtracting(nowKept).contains($0.id) }
        if !unkeep.isEmpty, !unmarkKept(Array(unkeep)) { return false }
        if !rekeep.isEmpty, !markKept(rekeep) { return false }
        if let winner = c.swapWinner {
            try? cache.deleteLabels(assetID: winner, source: PreferenceSources.videosSwap)
        }
        suggestions = c.suggestions
        ticked = c.ticked
        largestTicked = c.largestTicked
        userRemoved = c.userRemoved
        keepers = c.keepers
        pairedForDeletion = c.pairedForDeletion
        keptMap = c.keptMap
        refreshKeptTotal()
        regroup()
        return true
    }
}
