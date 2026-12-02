import AnalysisKit
import CleanUpFeature
import Foundation
import HalcyonStore
import LibraryKit
import Observation
import PreferenceKit

public enum TrainCard: Equatable, Sendable {
    case single(AssetInfo)
    case pair(AssetInfo, AssetInfo)
}

/// Drives the Train screen: picks cards, records answers, keeps marks and runs "Delete marked".
@MainActor @Observable
public final class TrainModel {
    public enum State: Equatable {
        case loading, modelMissing, needsAnalysis, card(TrainCard), deleting
    }

    public private(set) var state: State = .loading
    public private(set) var markedCount = 0
    public private(set) var noticeMessage: String?

    /// "n answers · …" line for the header; n counts single and pair Train answers.
    public var statusText: String { Self.statusText(for: preferences.status) }

    static func statusText(for s: PreferenceStatus) -> String {
        let n = s.trainKeep + s.trainRemove + s.trainPairs
        let need = PreferenceThresholds.qualifiedPerClass
        if !s.suggestionsActive {
            let k = PreferenceThresholds.suggestionsPerClass
            return "\(n) answers · learning · suggestions start at \(k) keep and \(k) remove answers"
        }
        if s.qualified { return "\(n) answers · auto-tick on" }
        if s.trainKeep < need {
            return "\(n) answers · learning · auto-tick off — needs \(need) keep answers (\(s.trainKeep) so far)"
        }
        if s.trainRemove < need {
            return "\(n) answers · learning · auto-tick off — needs \(need) remove answers (\(s.trainRemove) so far)"
        }
        return "\(n) answers · learning · auto-tick off — not accurate enough yet"
    }

    // MARK: Internals

    private struct Candidate {
        let asset: AssetInfo
        let embedding: [Float]
        let features: [Float]
    }

    private struct Action {
        enum Kind {
            /// Keep/remove labels from a single card or a "keep both" / "delete both" pair answer.
            case labels([RecordedLabel])
            /// A pair choice; the loser is labelled remove (and marked) in `removed`.
            case pair(winnerID: String, loserID: String, removed: [RecordedLabel])
        }
        let kind: Kind
        let card: TrainCard
        let candidates: [Candidate]
    }

    private struct RecordedLabel {
        let labelID: Int64
        let assetID: String
        let marked: Bool
    }

    static let poolSize = 200
    static let undoLimit = 20
    static let pairEvery = 8
    static let pairSeeds = 10
    static let pairWindow: TimeInterval = 10 * 60

    @ObservationIgnored private let library: any PhotoLibrary
    @ObservationIgnored private let cache: AnalysisCache
    @ObservationIgnored private let preferences: PreferenceService
    @ObservationIgnored private let embedderID: String?
    /// Feature version of the snapshots this model writes (the active image model's).
    private var featureVersion: Int { PreferenceFeatures.version(forEmbedder: embedderID) }
    @ObservationIgnored private var rng: SplitMix64

    @ObservationIgnored private var embeddedIDs: Set<String> = []
    @ObservationIgnored private var pool: [Candidate] = []
    @ObservationIgnored private var current: [Candidate] = []
    @ObservationIgnored private var skippedIDs: Set<String> = []
    @ObservationIgnored private var skippedPairKeys: Set<String> = []
    @ObservationIgnored private var cardNumber = 0
    @ObservationIgnored private var undoStack: [Action] = []
    @ObservationIgnored private var isBusy = false
    @ObservationIgnored private var markedSet: Set<String> = []
    /// AssetInfo as of the last `markedItems()` call, for the album comparison in `deleteMarked`.
    @ObservationIgnored private var markedSnapshot: [String: AssetInfo] = [:]
    @ObservationIgnored private var unmarkTask: Task<Void, Never>?

    /// `seed` nil = system random.
    public init(library: any PhotoLibrary, cache: AnalysisCache, preferences: PreferenceService,
                embedderID: String?, seed: UInt64? = nil) {
        self.library = library
        self.cache = cache
        self.preferences = preferences
        self.embedderID = embedderID
        self.rng = SplitMix64(seed: seed ?? UInt64.random(in: .min ... .max))
    }

    public func clearNotice() { noticeMessage = nil }

    // MARK: Start

    public func start() async {
        state = .loading
        guard embedderID != nil else { state = .modelMissing; return }
        do {
            embeddedIDs = Set(try await cache.embeddedAssetIDsAsync(embedderID: embedderID!))
        } catch {
            state = .needsAnalysis
            return
        }
        await refreshMarked()
        pool = []; current = []; undoStack = []; cardNumber = 0
        await nextCard()
    }

    // MARK: Answers

    public func answerKeep() async { await answerSingle(remove: false) }
    public func answerRemove() async { await answerSingle(remove: true) }

    private func answerSingle(remove: Bool) async {
        guard !isBusy, case .card(.single(let asset)) = state, let c = current.first else { return }
        await answer(card: .single(asset), candidates: [c], remove: remove)
    }

    /// Pair card: both photos are worth keeping. Records a keep answer for each; no "better" preference.
    public func keepBoth() async { await answerBoth(remove: false) }

    /// Pair card: neither photo is worth keeping. Records a remove answer for each and marks both.
    public func removeBoth() async { await answerBoth(remove: true) }

    private func answerBoth(remove: Bool) async {
        guard !isBusy, case .card(.pair(let l, let r)) = state, current.count == 2 else { return }
        await answer(card: .pair(l, r), candidates: current, remove: remove)
    }

    /// Labels every candidate keep or remove, then shows the next card.
    private func answer(card: TrainCard, candidates: [Candidate], remove: Bool) async {
        isBusy = true
        defer { isBusy = false }
        noticeMessage = nil
        guard let (recorded, sawFavourite) = await recordLabels(candidates, remove: remove) else {
            noticeMessage = "Couldn't save that answer."
            await refreshMarked()
            return
        }
        if sawFavourite { noticeMessage = "Favourite — Halcyon won't remove it" }
        push(Action(kind: .labels(recorded), card: card, candidates: candidates))
        await refreshMarked()
        await nextCard()
    }

    /// Labels every candidate keep or remove; a remove also marks it unless it is (now) a favourite.
    /// All-or-nothing: if any write fails, the ones already made are rolled back and nil is returned.
    private func recordLabels(_ candidates: [Candidate], remove: Bool) async
        -> (recorded: [RecordedLabel], sawFavourite: Bool)? {
        let cache = self.cache
        var recorded: [RecordedLabel] = []
        var sawFavourite = false
        do {
            // Re-check live: a photo may have been favourited since the card was loaded.
            let live: [String: AssetInfo]? = remove
                ? (try? await library.assets(withIDs: candidates.map(\.asset.id)))
                    .map { Dictionary($0.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
                : nil
            for c in candidates {
                let labelID = try await cache.recordLabelAsync(
                    assetID: c.asset.id, isRemove: remove, source: PreferenceSources.train,
                    features: FeatureSnapshot(version: featureVersion, values: c.features))
                var marked = false
                if remove {
                    let now = live?[c.asset.id]
                    if c.asset.isFavorite || now?.isFavorite == true {
                        sawFavourite = true
                    } else if now != nil {
                        do {
                            try await cache.markAsync(c.asset.id)
                            marked = true
                        } catch {
                            // Don't leave a label that undo can't reach.
                            try? await cache.deleteLabelAsync(id: labelID)
                            throw error
                        }
                    }
                }
                recorded.append(RecordedLabel(labelID: labelID, assetID: c.asset.id, marked: marked))
            }
        } catch {
            for r in recorded {
                try? await cache.deleteLabelAsync(id: r.labelID)
                if r.marked { try? await cache.unmarkAsync(r.assetID) }
            }
            return nil
        }
        return (recorded, sawFavourite)
    }

    public func choose(left: Bool) async {
        guard !isBusy, case .card(.pair(let l, let r)) = state, current.count == 2 else { return }
        isBusy = true
        defer { isBusy = false }
        noticeMessage = nil
        let (w, x) = left ? (current[0], current[1]) : (current[1], current[0])
        let cache = self.cache
        let version = featureVersion
        do {
            try await cache.recordPairAsync(
                winnerID: w.asset.id, loserID: x.asset.id, source: PreferenceSources.trainPair,
                winner: FeatureSnapshot(version: version, values: w.features),
                loser: FeatureSnapshot(version: version, values: x.features))
        } catch {
            noticeMessage = "Couldn't save that answer."
            return
        }
        // The photo not chosen is thrown away: labelled remove and marked (never a favourite).
        guard let (removed, sawFavourite) = await recordLabels([x], remove: true) else {
            try? await cache.deletePairAsync(winnerID: w.asset.id, loserID: x.asset.id, source: PreferenceSources.trainPair)
            noticeMessage = "Couldn't save that answer."
            await refreshMarked()
            return
        }
        if sawFavourite { noticeMessage = "Favourite — Halcyon won't remove it" }
        push(Action(kind: .pair(winnerID: w.asset.id, loserID: x.asset.id, removed: removed), card: .pair(l, r),
                    candidates: current))
        await refreshMarked()
        await nextCard()
    }

    public func skip() async {
        guard !isBusy, case .card(let card) = state else { return }
        noticeMessage = nil
        switch card {
        case .single(let a): skippedIDs.insert(a.id)
        case .pair(let a, let b): skippedPairKeys.insert(CardPicker.pairKey(a.id, b.id))
        }
        isBusy = true
        defer { isBusy = false }
        await nextCard()
    }

    public func undo() async {
        guard !isBusy, let action = undoStack.popLast() else { return }
        isBusy = true
        defer { isBusy = false }
        noticeMessage = nil
        let cache = self.cache
        do {
            switch action.kind {
            case .labels(let labels):
                for l in labels {
                    try await cache.deleteLabelAsync(id: l.labelID)
                    if l.marked { try await cache.unmarkAsync(l.assetID) }
                }
            case .pair(let w, let l, let removed):
                for r in removed {
                    try await cache.deleteLabelAsync(id: r.labelID)
                    if r.marked { try await cache.unmarkAsync(r.assetID) }
                }
                try await cache.deletePairAsync(winnerID: w, loserID: l, source: PreferenceSources.trainPair)
            }
        } catch {
            undoStack.append(action)
            noticeMessage = "Couldn't undo that answer."
            return
        }
        pool.insert(contentsOf: current, at: 0)
        current = action.candidates
        state = .card(action.card)
        await refreshMarked()
    }

    private func push(_ a: Action) {
        undoStack.append(a)
        if undoStack.count > Self.undoLimit { undoStack.removeFirst(undoStack.count - Self.undoLimit) }
    }

    // MARK: Card selection

    private func nextCard() async {
        current = []
        cardNumber += 1
        if cardNumber % Self.pairEvery == 0, let pair = await findPair() {
            current = [pair.0, pair.1]
            state = .card(.pair(pair.0.asset, pair.1.asset))
            return
        }
        if pool.isEmpty { await refillPool() }
        guard !pool.isEmpty else { state = .needsAnalysis; return }
        let pRemove: (([Float]) -> Float)? = {
            guard let snap = preferences.snapshot, preferences.status.suggestionsActive else { return nil }
            return { snap.pRemove($0) ?? 0.5 }
        }()
        let id = CardPicker.pickSingle(candidates: pool.map { ($0.asset.id, $0.features) },
                                       pRemove: pRemove, random: &rng)
        guard let i = pool.firstIndex(where: { $0.asset.id == id }) else { state = .needsAnalysis; return }
        let c = pool.remove(at: i)
        current = [c]
        state = .card(.single(c.asset))
    }

    private func refillPool() async {
        guard let embedderID else { return }
        let labelled = (try? await cache.labelledAssetIDsAsync(source: PreferenceSources.train)) ?? []
        let inUse = Set(pool.map(\.asset.id)).union(current.map(\.asset.id))
        let ids = embeddedIDs.subtracting(labelled).subtracting(skippedIDs).subtracting(inUse)
            .sorted().shuffled(using: &rng).prefix(Self.poolSize)
        guard !ids.isEmpty, let assets = try? await library.assets(withIDs: Array(ids)) else { return }
        let order = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        for a in assets.sorted(by: { order[$0.id]! < order[$1.id]! })
        where a.mediaType == .image && !a.isFavorite {
            if let c = await candidate(a, embedderID: embedderID) { pool.append(c) }
        }
    }

    private func candidate(_ a: AssetInfo, embedderID: String) async -> Candidate? {
        guard let e = try? await cache.fetchEmbeddingAsync(assetID: a.id, modificationDate: a.modificationDate,
                                                           embedderID: embedderID) else { return nil }
        let q = try? await cache.fetchQualityAsync(assetID: a.id, modificationDate: a.modificationDate)
        return Candidate(asset: a, embedding: e,
                         features: PreferenceFeatures.vector(embedding: e, quality: q, asset: a))
    }

    private func findPair() async -> (Candidate, Candidate)? {
        guard let embedderID else { return nil }
        if pool.isEmpty { await refillPool() }
        let seeds = pool.shuffled(using: &rng).prefix(Self.pairSeeds)
        guard !seeds.isEmpty else { return nil }
        let excluded = ((try? await cache.pairKeysAsync()) ?? []).union(skippedPairKeys)
        let labelled = (try? await cache.labelledAssetIDsAsync(source: PreferenceSources.train)) ?? []
        let barred = labelled.union(markedSet).union(skippedIDs)
        for seed in seeds {
            guard let date = seed.asset.creationDate else { continue }
            let range = DateRange(start: date.addingTimeInterval(-Self.pairWindow),
                                  end: date.addingTimeInterval(Self.pairWindow + 1))
            guard let near = try? await library.assets(in: range, mediaTypes: [.image]) else { continue }
            var neighbours: [Candidate] = []
            for a in near where a.id != seed.asset.id && embeddedIDs.contains(a.id)
                && a.mediaType == .image && !a.isFavorite && !barred.contains(a.id) {
                if let c = await candidate(a, embedderID: embedderID) { neighbours.append(c) }
            }
            guard let pickedID = CardPicker.pickPair(
                seed: (seed.asset.id, seed.embedding),
                neighbours: neighbours.map { ($0.asset.id, $0.embedding) },
                excludedKeys: excluded),
                  let other = neighbours.first(where: { $0.asset.id == pickedID }) else { continue }
            pool.removeAll { $0.asset.id == seed.asset.id || $0.asset.id == other.asset.id }
            return Bool.random(using: &rng) ? (seed, other) : (other, seed)
        }
        return nil
    }

    // MARK: Marks and Delete marked

    private func refreshMarked() async {
        markedSet = Set((try? await cache.markedIDsAsync()) ?? [])
        markedCount = markedSet.count
    }

    /// The marked photos that still exist, oldest mark first. Remembers their state for `deleteMarked`.
    public func markedItems() async -> [AssetInfo] {
        var ids = (try? await cache.markedIDsAsync()) ?? []
        markedSet = Set(ids)
        markedCount = ids.count
        // Only a successful fetch is authoritative; on failure leave the marks alone.
        guard let live = try? await library.assets(withIDs: ids) else { markedSnapshot = [:]; return [] }
        let byID = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Drop marks for photos deleted elsewhere, and for photos favourited since they were marked.
        let stale = ids.filter { byID[$0] == nil || byID[$0]?.isFavorite == true }
        for id in stale { try? await cache.unmarkAsync(id) }
        if !stale.isEmpty {
            let gone = Set(stale)
            ids.removeAll { gone.contains($0) }
            markedSet = Set(ids)
            markedCount = ids.count
        }
        markedSnapshot = byID.filter { !$0.value.isFavorite }
        return ids.compactMap { byID[$0] }
    }

    /// Removes the mark and records a `train-unmark` keep label (weight 0.5).
    public func unmark(_ id: String) {
        markedSet.remove(id)
        markedCount = markedSet.count
        let previous = unmarkTask
        let cache = self.cache
        let known = markedSnapshot[id]
        unmarkTask = Task { [weak self] in
            await previous?.value
            try? await cache.unmarkAsync(id)
            guard let self else { return }
            let features = await self.snapshot(assetID: id, known: known)
            _ = try? await cache.recordLabelAsync(assetID: id, isRemove: false,
                                                  source: PreferenceSources.trainUnmark, features: features)
        }
    }

    /// Waits for background work started by `unmark(_:)`.
    func settle() async { await unmarkTask?.value }

    private func snapshot(assetID: String, known: AssetInfo?) async -> FeatureSnapshot? {
        guard let embedderID else { return nil }
        let asset: AssetInfo?
        if let known { asset = known } else { asset = (try? await library.assets(withIDs: [assetID]))?.first }
        guard let asset, let c = await candidate(asset, embedderID: embedderID) else { return nil }
        return FeatureSnapshot(version: featureVersion, values: c.features)
    }

    public func deleteMarked(_ ids: [String]) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        let prior = state
        state = .deleting
        defer { if state == .deleting { state = prior } }
        let cache = self.cache
        noticeMessage = nil

        guard let live = try? await library.assets(withIDs: ids) else {
            noticeMessage = "Couldn't check the marked photos."
            return
        }
        let liveByID = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var allowed: [String] = [], vanished: [String] = []
        var skipped = 0
        for id in ids {
            guard let now = liveByID[id] else { skipped += 1; vanished.append(id); continue }
            let wasInAlbum = markedSnapshot[id]?.isInUserAlbum ?? false
            if now.isFavorite || (now.isInUserAlbum && !wasInAlbum) { skipped += 1; continue }
            allowed.append(id)
        }
        let skippedNotice = skipped > 0 ? "\(skipped) marked photos changed and were skipped." : nil
        noticeMessage = skippedNotice
        // A photo that no longer exists can't be deleted; drop its stale mark.
        for id in vanished { try? await cache.unmarkAsync(id) }
        if !allowed.isEmpty {
            do {
                let deleted = try await library.delete(ids: allowed)
                for id in deleted { try? await cache.unmarkAsync(id) }
            } catch LibraryError.userCancelled {
                // Nothing changes.
            } catch {
                noticeMessage = [skippedNotice, "Couldn't delete the marked photos."].compactMap { $0 }.joined(separator: " ")
            }
        }
        await refreshMarked()
    }

}
