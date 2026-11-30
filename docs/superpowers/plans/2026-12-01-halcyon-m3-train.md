# M3 Train Mode Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Train mode (keep/remove and pair cards) plus learning from Clean Up, feeding a local preference model back into Clean Up as learned suggestions, learned keeper choice and clutter adjustment.

**Architecture:**
- **Embeddings:** MobileCLIP-S2 runs through a new `ImageEmbedder` on `VisionWorker`'s queue, and embeddings are cached (v4).
- **Labels:** every label stores a feature snapshot.
- **PreferenceKit (new, pure):** feature vectors, weighted L2 logistic regression, Bradley-Terry pairs, qualification by cross-validation, card picking.
- **PreferenceService (CleanUpFeature):** retrains on label changes and hands a `PreferenceSnapshot` to the pipeline at Analyse.
- **Recommender:** uses the snapshot's scores through closures.
- **TrainFeature (new):** owns the Train screen model, marks and "Delete marked".

**Tech Stack:** Swift 6, SwiftUI, Core ML, Vision, Accelerate, GRDB 7, XCTest, XcodeGen.

**Spec:** `docs/superpowers/specs/2026-12-01-halcyon-m3-train-design.md`. Read it in full: the "Builder-check answers" section is binding.

## Global Constraints
- **Platform:** macOS 15+, Swift 6 strict concurrency. Always write plain `Suggestion` (the module is also named Recommender).
- **Threading:** Core ML, Vision and dHash run only on `VisionWorker`'s `OperationQueue`. GRDB in async code uses `dbQueue.read`/`write` with `await`. Never block the cooperative pool.
- **Model file:**
  - Model: `apple/coreml-mobileclip`, revision `3e0a7bfb9fe83da8a3efaa3fd8f7df24214bb947`, file `mobileclip_s2_image.mlpackage`.
  - Install path: `Models/MobileCLIP-S2-Image.mlpackage` (git-ignored).
  - SHA-256: weight.bin `6cbc7fb06b6072c1cae9c4496d67e0e6217adbf726dfeb82e44d4efe87c34c00`, model.mlmodel `2aeb3359f6cde65e9f9248ec2a742e9939bd4bbf48c2f55fcd255b4504d96a1b`, Manifest.json `6a1a3f93b8dca6c237dbb5dc7b19bb3c987042d14860288304986c099d8796b6`.
  - Model I/O: input `image` (256×256 colour), output `final_emb_1` (Float32 1×512).
  - `MobileCLIPEmbedder.identifier = "mobileclip-s2-image@3e0a7bf"`.
- **Feature vector (`PreferenceFeatures.version = 1`, dimension 526):** the 512 L2-normalised embedding values, followed by these 14 values in order:
  `log10(sharpness + 1e-6)`, meanLuma, darkFraction, brightFraction, aesthetics ?? 0, aestheticsMissing (0/1), isUtility (0/1, nil = 0), min(faceCount, 5), eyesClosedCount, faceQuality ?? 0, qualityMissing (0/1; when 1 all quality slots are 0), isScreenshot, hasAdjustments, `log2(megapixels + 0.01)`.
- **Label sources and weights:**

  | Source | Kind | Weight |
  |---|---|---|
  | `train` | single | 1.0 |
  | `train-pair` | pair | 1.0 |
  | `train-unmark` | keep | 0.5 |
  | `cleanup-untick` | keep | 0.5 |
  | `cleanup-keepall` | keep | 0.5 |
  | `viewer-swap` | keep and pair | 0.5 (keep), 1.0 (pair) |
  | `cleanup-delete` | remove; also pairs from deleted duplicates | 0.5 (remove), 0.25 (pair) |
  | `delete-both` | remove for both photos | 0.5 |
- **Thresholds:**
  - Learned suggestions need ≥ 20 keep and ≥ 20 remove answers with source `train`.
  - Auto-tick (qualified) needs ≥ 50 keep and ≥ 50 remove `train` answers, and held-out precision ≥ 0.95 at p ≥ 0.90 over ≥ 10 held-out `train` predictions (stratified 5-fold).
  - The pair model is active at ≥ 20 deliberate pairs (`train-pair`, `viewer-swap`). It is confident at P ≥ 0.75.
  - Learned Maybe: p ≥ 0.75.
  - Learned ticked: p ≥ 0.90, qualified, and not in an album.
  - Clutter promote: Maybe clutter with p ≥ 0.90, qualified, not in an album → ticked.
  - Clutter demote: ticked clutter with p ≤ 0.20, qualified → Maybe.
  - λ = 1.0. Debounce 1 s.
- **Copy (exact):**
  - Learned reasons: "You usually remove photos like this (NN%)" (ticked) and "Might be one you'd remove (NN%)" (Maybe), plus " · in an album" when the photo is in an album.
  - Clutter suffixes: " · you usually remove these" (promoted) and " · you often keep photos like this" (demoted).
  - Keeper detail: "you usually prefer shots like the kept one".
  - Clean Up note: "Halcyon learned from your answers — Analyse again to use it".
  - Viewer score line suffix: " · Learned NN% remove", or " · Learned –".
  - Train hints: "← remove · → keep · Space skip · ⌘Z undo" and "← left is better · → right is better · Space skip".
  - Favourite card: "Favourite — Halcyon won't remove it".
  - Empty Train pool: "Run Analyse in Clean Up first — Train learns from photos Halcyon has analysed."
  - Missing model: "Learning model missing — run scripts/fetch-models.sh and rebuild."
  - Header: see Task 7.
- **Safety:** favourites are never suggested, marked or deleted. Album photos are never auto-ticked and start unticked in the Delete marked sheet. All deletion goes through `library.delete` (system dialog) after a live re-check.
- **Subagent models:** sonnet for routine tasks; opus for Tasks 3 and 4 and the final review; never fable.

## Review Focus
1. **Photo without an embedding** (model missing, preview unreadable): it gets no learned score; keeper choice and clutter behave exactly as in M2. Tested in Task 5.
2. **Model file absent at runtime:** the app runs, the pipeline skips embeddings, and Train shows the missing-model text. Tested in Tasks 1, 7 and 8.
3. **One-class labels** (only keeps so far): no single model, no crash, status explains. Tested in Task 3.
4. **Undo of a remove answer:** deletes the label row and unmarks the photo; the next retrain no longer sees it. Tested in Task 7.
5. **Delete marked when a photo became a favourite, joined an album or vanished:** skipped with a notice, never deleted. Tested in Task 7.

---

### Task 1: Embedder and model fetch

**Files:**
- Create: `scripts/fetch-models.sh`, `Packages/HalcyonCore/Sources/AnalysisKit/ImageEmbedder.swift`, `Packages/HalcyonCore/Sources/AnalysisKit/MobileCLIPEmbedder.swift`, `Packages/HalcyonCore/Tests/AnalysisKitTests/EmbedderTests.swift`
- Modify: `.gitignore` (add `Models/`), `Packages/HalcyonCore/Sources/AnalysisKit/VisionWorker.swift`

**Interfaces (produces):**
- `public protocol ImageEmbedder: Sendable { var identifier: String { get }; var dimension: Int { get }; func embed(_ image: CGImage) throws -> [Float] }`
- `public final class MobileCLIPEmbedder: ImageEmbedder`:
  - `init(compiledModelURL: URL) throws`;
  - `static func compile(packageURL: URL) throws -> URL`;
  - output L2-normalised, 512 values.
- `public enum EmbeddingMath`:
  - `normalized(_:) -> [Float]`;
  - `cosine(_:_:) -> Float`;
  - `float16Data(_:) -> Data`;
  - `floats(fromFloat16 data: Data) -> [Float]?` (nil when the byte count is odd).
- `VisionWorker`:
  - `init(maxConcurrent: Int = 4, embedder: (any ImageEmbedder)? = nil)`;
  - `public var embedderID: String? { get }`;
  - `public func embed(_ image: CGImage) async throws -> [Float]?` (nil when there is no embedder; same cancellation behaviour as `quality`).

- [ ] **Step 1: Write `scripts/fetch-models.sh`.**
  - Bash, `set -euo pipefail`.
  - Download the three files at the pinned revision via `https://huggingface.co/apple/coreml-mobileclip/resolve/<rev>/mobileclip_s2_image.mlpackage/<file>` into a temp directory.
  - Verify the three SHA-256 values; on a mismatch, exit 1 and install nothing.
  - Move the package to `Models/MobileCLIP-S2-Image.mlpackage`.
  - If the package is already present and verified, it's a no-op.
  - Run it. Expected: it prints "verified", and `Models/MobileCLIP-S2-Image.mlpackage` exists.
- [ ] **Step 2: Write failing tests** in `EmbedderTests`:
  - `test_float16_roundTrip`: [0.5, -1, 0.25] round-trips within 1e-3; odd byte count → nil.
  - `test_normalized_unitLength`.
  - `test_cosine_identicalIsOne`.
  - `test_worker_withoutEmbedder_returnsNil`.
  - `test_worker_fakeEmbedder_runsOffCooperativePool`: a fake embedder records `Thread.isMainThread == false`, and that the current OperationQueue name is "com.halcyon.vision-worker".
  - `test_mobileCLIP_realModel`:
    - locate `Models/MobileCLIP-S2-Image.mlpackage` from `#filePath` (five levels up to the repo root); `XCTSkip` if it's absent;
    - compile, then embed `FixtureImages` checkerboard, its `jpegRoundTrip(_, quality: 0.6)` and the noise fixture;
    - expect 512 values, unit length, cosine(original, round-trip) > 0.95, and cosine(original, round-trip) > cosine(original, noise).
- [ ] **Step 3: Run the tests.** `cd Packages/HalcyonCore && swift test --filter EmbedderTests`. Expected: they fail to compile.
- [ ] **Step 4: Implement.**
  - `MobileCLIPEmbedder` loads `MLModel` once with `computeUnits = .all`.
  - It builds input with `MLFeatureValue(cgImage:constraint:options:)`, using the `image` input's `imageConstraint` and `.cropAndScale: VNImageCropAndScaleOption.centerCrop.rawValue`.
  - It reads `final_emb_1` and normalises.
  - Predictions are serialised with an `NSLock`.
- [ ] **Step 5: Run all package tests.** `swift test`. Expected: 0 failures.
- [ ] **Step 6: Commit.** `feat(analysis): MobileCLIP image embedder and model fetch script`

### Task 2: Store v4 (embeddings, label snapshots, pairs, marks)

**Files:**
- Modify: `Sources/HalcyonStore/Schema.swift`, `Sources/HalcyonStore/AnalysisCache.swift`
- Create: `Sources/HalcyonStore/LearningStore.swift` (an `AnalysisCache` extension)
- Test: `Tests/HalcyonStoreTests/LearningStoreTests.swift`

**Interfaces (produces):**
- Migration `v4`:
  - `embedding(assetID PK, modificationDate, embedderID, vector BLOB float16, createdAt)`;
  - `labelFeatures(labelID INTEGER PK REFERENCES labels(id) ON DELETE CASCADE, featureVersion, vector BLOB float16)`;
  - `pairLabels(id PK, winnerID, loserID, source, createdAt, featureVersion, winnerVector BLOB, loserVector BLOB, UNIQUE(winnerID, loserID))`;
  - `marked(assetID PK, createdAt)`.
- `public struct FeatureSnapshot: Sendable, Hashable { public let version: Int; public let values: [Float] }`
- `public struct SingleSample: Sendable { public let labelID: Int64; public let assetID: String; public let isRemove: Bool; public let source: String; public let features: FeatureSnapshot }`
- `public struct PairSample: Sendable { public let winnerID: String; public let loserID: String; public let source: String; public let winner: FeatureSnapshot; public let loser: FeatureSnapshot }`
- **Embeddings:**
  - `fetchEmbeddingAsync(assetID:modificationDate:embedderID:) async throws -> [Float]?`, which is valid only when the modificationDate and embedderID match;
  - `upsertEmbeddingAsync(assetID:modificationDate:embedderID:_ vector: [Float]) async throws`;
  - `embeddedAssetIDsAsync(embedderID:) async throws -> [String]`.
- **Labels:**
  - `@discardableResult recordLabel(assetID:isRemove:source:features: FeatureSnapshot?) throws -> Int64`, plus `recordLabelAsync` with the same signature;
  - `deleteLabel(id: Int64) throws`;
  - `deleteLabels(assetID:source:) throws`;
  - `trainingSinglesAsync() async throws -> [SingleSample]`: the latest label per asset (by createdAt, then id), included only if that latest label has a snapshot. Labels written before v4 have no snapshot and are therefore skipped;
  - `latestLabelsAsync() async throws -> [String: Bool]`: assetID → isRemove, the latest label per asset, with or without a snapshot;
  - `labelledAssetIDsAsync(source:) async throws -> Set<String>`.
- **Pairs:**
  - `recordPair(winnerID:loserID:source:winner:loser:) throws`, which ignores an existing identical (winner, loser);
  - `trainingPairsAsync() async throws -> [PairSample]`;
  - `pairKeysAsync() async throws -> Set<String>` (unordered key "a|b" with a < b).
- **Marks:** `mark(_:)`, `unmark(_:)`, `markedIDs() throws -> [String]` (oldest first), and `markedIDsAsync`.
- **Compatibility:** `recordKeep(assetIDs:source:)` stays (it writes keep labels without a snapshot).
- **Change signal:** `public let labelsDidChange: AsyncStream<Void>`, which yields after every label, pair or mark write or delete. It is created with `makeStream` in `init`.

- [ ] **Step 1: Write failing tests:**
  - `test_embedding_roundTripAndInvalidation`: a different date or embedderID → nil.
  - `test_latestLabelWins_andUndoRestoresPrevious`: keep, then remove → remove; `deleteLabel(removeID)` → keep.
  - `test_labelWithoutSnapshot_skippedForTraining_butCountsAsLatest`.
  - `test_pair_uniqueAndOrdered`: the same pair twice → 1 row; the reverse pair is a separate row.
  - `test_marks_persistAndUnmark`.
  - `test_labelsDidChange_yieldsOnWrite`.
  - `test_migration_fromV3_keepsExistingLabels`: open a v3 database built with the v1–v3 migrations only (use `Schema.migrator()` with `migrate(_:upTo: "v3")`), insert a label, migrate fully, and the label is still there.
- [ ] **Step 2: Run.** `swift test --filter LearningStoreTests`. Expected: they fail to compile.
- [ ] **Step 3: Implement.** Float16 via `EmbeddingMath`.
- [ ] **Step 4: Run all package tests.** Expected: 0 failures.
- [ ] **Step 5: Commit.** `feat(store): v4 embeddings, label snapshots, pair labels and marks`

### Task 3: PreferenceKit (features, models, qualification)

**Files:**
- Modify: `Packages/HalcyonCore/Package.swift`. Add the library and target `PreferenceKit` (deps AnalysisKit, LibraryKit, HalcyonStore) and the test target `PreferenceKitTests`.
- Create: `Sources/PreferenceKit/PreferenceFeatures.swift`, `LogisticRegression.swift`, `PreferenceModels.swift`, `Tests/PreferenceKitTests/PreferenceKitTests.swift`

**Interfaces (produces):**
- `public enum PreferenceFeatures`:
  - `static let version = 1`;
  - `static let dimension = 526`;
  - `static func vector(embedding: [Float], quality: QualitySignals?, asset: AssetInfo) -> [Float]`, laid out exactly as in Global Constraints.
- `public struct LogisticRegression: Sendable`:
  - `static func fit(x: [[Float]], y: [Float], weights: [Float], lambda: Float, fitBias: Bool) -> LogisticRegression`. It standardises internally (stores mean and std; a std of 0 becomes 1) and uses Accelerate;
  - `func probability(_ v: [Float]) -> Float`.
- `public struct SingleModel: Sendable`:
  - `func pRemove(_ features: [Float]) -> Float`;
  - `static func train(_ samples: [SingleSample]) -> SingleModel?`: nil unless at least 5 keep and 5 remove samples (of any source); the weights come from the table.
- `public struct PairModel: Sendable`:
  - `func pBetter(_ a: [Float], than b: [Float]) -> Float`;
  - `static func train(_ pairs: [PairSample]) -> PairModel?`: nil when there are no pairs. It trains on (winner − loser → 1) and the mirrored (loser − winner → 0), with no bias.
- `public struct PreferenceStatus: Sendable, Equatable`, with fields:
  - `trainKeep`, `trainRemove`, `deliberatePairs: Int`;
  - `suggestionsActive`, `qualified`, `pairActive: Bool`;
  - `heldOutPrecision: Double?`.
- `public struct PreferenceSnapshot: Sendable`:
  - `single: SingleModel?`, `pair: PairModel?`, `status: PreferenceStatus`, `protectedKeeps: Set<String>`, `generation: Int`;
  - `func pRemove(_ f: [Float]) -> Float?`: nil unless `status.suggestionsActive`;
  - `func pBetter(_ a: [Float], _ b: [Float]) -> Float?`: nil unless `status.pairActive`.
- Test construction (used by Tasks 4–7): `@_spi(Testing) public init(fixedProbability: Float)` on `SingleModel` and `PairModel`, and public memberwise inits on `PreferenceStatus` and `PreferenceSnapshot`.
- `public enum Qualification { static func evaluate(_ samples: [SingleSample], folds: Int = 5) -> (precision: Double?, qualified: Bool) }`. Stratified by label, with a deterministic fold assignment (sorted by labelID, round-robin within each class).
- `public enum PreferenceTrainer { static func snapshot(singles: [SingleSample], pairs: [PairSample], latest: [String: Bool], generation: Int) -> PreferenceSnapshot }`. `protectedKeeps` = ids whose latest label is keep.

- [ ] **Step 1: Write failing tests** (synthetic data with a fixed-seed generator):
  - `test_vector_layoutAndMissingQuality`: dimension 526; `qualityMissing` slot = 1 and the quality slots are 0 when the quality is nil; isScreenshot is at index 523.
  - `test_logistic_separatesLinearData`: 200 points, accuracy > 0.95.
  - `test_logistic_weightsMatter`: a sample duplicated vs weighted 2.0 gives the same probability within 1e-3.
  - `test_single_oneClass_returnsNil`: Review Focus 3.
  - `test_status_thresholds_countTrainOnly`: 60 `cleanup-untick` keeps + 19/19 `train` → `suggestionsActive == false`; 20/20 `train` → true.
  - `test_qualification_needs50_50_andPrecision`:
    - separable train-source data at 49/60 → not qualified;
    - at 60/60 → qualified, precision ≥ 0.95;
    - label-noise data (30% flipped) at 60/60 → not qualified.
  - `test_pair_learnsDirection`: winners have feature[0] high → `pBetter(high, low) > 0.75`.
  - `test_pair_activeOnlyWithDeliberatePairs`: 30 `cleanup-delete` pairs → `pairActive == false`; 20 `train-pair` → true.
  - `test_protectedKeeps_fromLatest`.
- [ ] **Step 2: Run.** `swift test --filter PreferenceKitTests`. Expected: they fail to compile.
- [ ] **Step 3: Implement.** Batch gradient descent or L-BFGS with Accelerate (vDSP) on standardised features: at most 500 iterations, stopping when the gradient norm is below 1e-4.
- [ ] **Step 4: Run all package tests.** Expected: 0 failures. Training 200×526 takes under 200 ms in a debug build (`measure` is not required; assert with a timer, under 2 s).
- [ ] **Step 5: Commit.** `feat(preference): features, logistic and pair models, qualification`

### Task 4: Recommender: learned keeper step, learned suggestions, clutter adjustment

**Files:**
- Modify: `Sources/Recommender/Suggestion.swift` (add `case learned` to `SuggestionKind`), `Sources/Recommender/Recommender.swift`
- Create: `Sources/Recommender/LearnedSuggester.swift`, `Sources/Recommender/LearningThresholds.swift`
- Test: `Tests/RecommenderTests/LearnedTests.swift`

**Interfaces (produces):**
- `Recommender.suggestions(for:quality:similarity:pairPreference: (_ a: String, _ b: String) -> Double?)`:
  - the existing signatures delegate with `{ _, _ in nil }`;
  - `pairPreference(a, b)` = P(a is better than b).
- **Keeper chain:**
  1. favourite pool;
  2. downscale;
  3. fewer eyes closed (only when both have signals);
  4. pair model: P ≥ 0.75 for either side decides;
  5. the remaining M2 steps (faces, sharpness, exposure, aesthetics, today's rule).
- **Member reason detail:** when step 4 decided, "you usually prefer shots like the kept one".
- `public enum LearnedSuggester`:
  - `static func suggestions(for assets: [AssetInfo], pRemove: (String) -> Double?, qualified: Bool, protected: Set<String>, excluding: Set<String>) -> [Suggestion]`. Skips favourites, excluded and protected photos. Kind `.learned`, its own groupID, keeperID nil.
  - `static func adjust(_ clutter: [Suggestion], pRemove: (String) -> Double?, qualified: Bool, protected: Set<String>) -> [Suggestion]`:
    - promote and demote as in Global Constraints, re-creating the `Suggestion` with a new `startsTicked` and the reason suffix;
    - never promote a protected photo;
    - non-clutter suggestions pass through unchanged.
- `LearningThresholds`: `maybe = 0.75`, `tick = 0.90`, `demote = 0.20`, `pairConfident = 0.75`.

- [ ] **Step 1: Write failing tests:**
  - `test_pairStep_overridesSharpness_butNotEyes`:
    - copy A is sharper, but the pair model prefers B at 0.8 → B is kept, and A's reason contains "you usually prefer shots like the kept one";
    - with B's eyes closed → A is kept.
  - `test_pairStep_ignoredBelowConfidence`: 0.6 → M2 result.
  - `test_pairStep_doesNotBeatDownscale`.
  - `test_learned_tickedOnlyWhenQualified_notAlbum`:
    - p 0.95 qualified → ticked, reason "You usually remove photos like this (95%)";
    - p 0.95 in an album → Maybe, reason "Might be one you'd remove (95%) · in an album";
    - p 0.95 not qualified → Maybe;
    - p 0.80 → Maybe; p 0.5 → none.
  - `test_learned_skipsFavouritesProtectedExcluded`.
  - `test_adjust_promotesAndDemotes`: Maybe blurry at 0.92 → ticked with " · you usually remove these"; ticked dark at 0.1 → Maybe with " · you often keep photos like this"; not qualified → unchanged.
  - `test_nilScores_changeNothing`: all closures nil → output identical to M2 (compare to `suggestions(for:quality:similarity:)`).
- [ ] **Step 2: Run.** `swift test --filter LearnedTests`. Expected: they fail.
- [ ] **Step 3: Implement.** Percentages are `Int((p * 100).rounded())`. Update every exhaustive switch over `SuggestionKind` in the package (for example `ResultsFilter.matches`: `.learned` matches only `.all` for now; Task 6 adds `.learned`).
- [ ] **Step 4: Run all package tests.** Expected: 0 failures.
- [ ] **Step 5: Commit.** `feat(recommender): learned keeper step, learned suggestions and clutter adjustment`

### Task 5: Pipeline: embeddings and learned scoring

**Files:**
- Modify: `Sources/CleanUpFeature/AnalysisPipeline.swift`; Package.swift (CleanUpFeature depends on PreferenceKit)
- Test: `Tests/CleanUpFeatureTests/AnalysisPipelineTests.swift`

**Interfaces:**
- **Consumes:** Tasks 1–4.
- **Produces:**
  - `run(range:allowNetworkPreviews:preference: PreferenceSnapshot? = nil, onProgress:)`;
  - `AnalysisResult` gains `embeddings: [String: [Float]]` and `features: [String: [Float]]` (the full vector, for assets with an embedding) and `preferenceGeneration: Int?`.

- [ ] **Step 1: Write failing tests,** using a deterministic fake embedder (mean RGB of 4 quadrants repeated to 512 values, then normalised) on the `VisionWorker`:
  - `test_embeddings_cachedAndReused`: the second run doesn't call the embedder (count calls).
  - `test_cachedWithoutEmbedding_readsPreviewOnce`.
  - `test_noEmbedder_resultMatchesM2`: Review Focus 1–2; suggestions are equal to a run without a snapshot.
  - `test_learnedSuggestion_appearsForUngroupedPhoto`: a snapshot stub whose single model returns 0.95 for one fixture → a `.learned` suggestion.
  - `test_protectedKeep_notSuggested`.
- [ ] **Step 2: Run.** Expected: they fail.
- [ ] **Step 3: Implement.**
  - `fingerprint` also returns the embedding:
    - cache hit → use it;
    - otherwise, if there is an embedder, embed from the same preview that is read for quality or analysis;
    - a cached analysis plus quality but no embedding → read the preview once for the embedding.
  - Build features with `PreferenceFeatures.vector`.
  - Pass `pairPreference` (via the snapshot's `pBetter` on features) into the Recommender.
  - Then `ClutterClassifier` → `LearnedSuggester.adjust` → append `LearnedSuggester.suggestions`, excluding grouped and clutter ids.
- [ ] **Step 4: Run all package tests.** Expected: 0 failures.
- [ ] **Step 5: Commit.** `feat(pipeline): cache embeddings and apply learned preferences`

### Task 6: PreferenceService and Clean Up labels

**Files:**
- Create: `Sources/CleanUpFeature/PreferenceService.swift`
- Modify: `Sources/CleanUpFeature/CleanUpModel.swift`
- Test: `Tests/CleanUpFeatureTests/PreferenceServiceTests.swift`, `CleanUpModelTests.swift`

**Interfaces (produces):**
- `@MainActor @Observable public final class PreferenceService`:
  - `init(cache: AnalysisCache, debounce: Duration = .seconds(1))`;
  - `public private(set) var snapshot: PreferenceSnapshot?`;
  - `public var status: PreferenceStatus`;
  - `public private(set) var generation: Int`;
  - `public func start()`: listens to `labelsDidChange` and retrains after the debounce;
  - `public func retrainNow() async`: reads samples with the async store APIs, and the CPU training runs in a `Task.detached`.
- `CleanUpModel.init(library:pipeline:cache:preferences: PreferenceService? = nil)`:
  - `analyse()` passes `preferences?.snapshot`;
  - `public var learnedSinceAnalysis: Bool`: the generation changed since the last Analyse; the view shows the note.
- `ResultsFilter` gains `.learned`.
- `CleanUpModel.learnedScore(for:) -> Double?`: the snapshot's pRemove on `result.features`, or nil.
- **Label writes** (snapshots are built from `result.features`; with no features, write the label without a snapshot):
  - `deleteTicked`: snapshots are computed before the delete; rows are written only after the delete succeeds:
    - non-kept deleted `.clutter` and `.learned` items → remove, `cleanup-delete`;
    - deleted duplicate members → a pair (keeper beats member), `cleanup-delete`;
    - photos paired via Delete both → remove for both, `delete-both`;
    - the existing untick keeps → `cleanup-untick`, now with snapshots.
  - `keepAll` and `move(_, to: .kept)` → keep `cleanup-keepall`. `unkeep` → `deleteLabels(assetID:, source: "cleanup-keepall")`.
  - `swapKeeper` → its keep label (`viewer-swap`, now with a snapshot) plus a pair (the new keeper beats the old), `viewer-swap`.

- [ ] **Step 1: Write failing tests:**
  - `test_service_retrainsAfterDebounce`: with debounce 50 ms, writing 20/20 train labels makes `status.suggestionsActive` true within 2 s (use `withTimeout`).
  - `test_learnedSinceAnalysis_flag`.
  - `test_deleteTicked_writesExpectedLabels`: covers clutter remove, the duplicate pair, delete-both removes and untick keep; check sources via `trainingSinglesAsync`, `trainingPairsAsync` and `latestLabelsAsync`.
  - `test_deleteCancelled_writesNoLabels`: the fake library throws `userCancelled`.
  - `test_keepAll_andUnkeep_labels`.
  - `test_swap_writesPair`.
  - `test_filterLearned`.
- [ ] **Step 2: Run.** Expected: they fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run all package tests.** Expected: 0 failures.
- [ ] **Step 5: Commit.** `feat(cleanup): preference service and learning from Clean Up`

### Task 7: TrainFeature model (cards, answers, undo, marks, Delete marked)

**Files:**
- Modify: Package.swift (library and target `TrainFeature`, deps CleanUpFeature, PreferenceKit, HalcyonStore, LibraryKit, AnalysisKit; test target `TrainFeatureTests` with LibraryKitTesting and TestSupport)
- Create: `Sources/PreferenceKit/CardPicker.swift`, `Sources/TrainFeature/TrainModel.swift`, `Tests/TrainFeatureTests/TrainModelTests.swift`

**Interfaces (produces):**
- `public enum TrainCard: Equatable, Sendable { case single(AssetInfo); case pair(AssetInfo, AssetInfo) }`
- `public enum CardPicker`:
  - `static func pickSingle(candidates: [(id: String, features: [Float])], pRemove: (([Float]) -> Float)?, random: inout some RandomNumberGenerator) -> String?`:
    - without a model: uniform random;
    - with a model: 70% of the time the candidate with the smallest |p − 0.5|, 30% random.
  - `static func pickPair(seed: (id: String, embedding: [Float]), neighbours: [(id: String, embedding: [Float])], excludedKeys: Set<String>) -> String?`: the neighbour with the highest cosine ≥ 0.85 whose unordered key isn't excluded.
- `@MainActor @Observable public final class TrainModel`:
  - `init(library: any PhotoLibrary, cache: AnalysisCache, preferences: PreferenceService, embedderID: String?, random: some RandomNumberGenerator & Sendable = SystemRandomNumberGenerator())`;
  - `public enum State: Equatable { case loading, modelMissing, needsAnalysis, card(TrainCard), deleting }`;
  - `state`, `markedCount`, `noticeMessage`, `statusText`;
  - `public func start() async`;
  - `public func answerKeep() async`, `answerRemove() async`, `skip() async`, `choose(left: Bool) async`, `undo() async`;
  - `public func markedItems() async -> [AssetInfo]`;
  - `public func deleteMarked(_ ids: [String]) async`;
  - `public func unmark(_ id: String)`: records a `train-unmark` keep label.
- **Card flow:**
  - Load embedded ids (`embeddedAssetIDsAsync`) minus labelled `train` ids.
  - Sample 200, fetch `AssetInfo` (drop favourites, missing assets and videos), build features from the cache (embedding and quality).
  - Every 8th card tries a pair: up to 10 seeds; neighbours = embedded assets within ±10 minutes via `library.assets(in:)`; skip pairs already in `pairKeysAsync`.
  - Undo keeps a stack of the last 20 actions (label id or pair key, plus whether a mark was added).
  - A favourite single card: `answerRemove` records the label but doesn't mark, and sets the notice "Favourite — Halcyon won't remove it".
- **`statusText` (exact):**
  - `"\(n) answers · learning · suggestions start at 20 keep and 20 remove answers"` while not `suggestionsActive`;
  - `"\(n) answers · learning · auto-tick off — needs 50 keep answers (\(k) so far)"`, the same with "remove", or `"\(n) answers · learning · auto-tick off — not accurate enough yet"` while not qualified (keep is checked first);
  - `"\(n) answers · auto-tick on"` once qualified.

  Here `n` = trainKeep + trainRemove + `train-pair` answers.
- **`deleteMarked`:** re-fetch the live assets; skip vanished, favourite or newly-in-album photos (album relative to `markedItems` at sheet open). The notice is "N marked photos changed and were skipped." Then `library.delete`; on success unmark the deleted ones; on `userCancelled` nothing changes.

- [ ] **Step 1: Write failing tests,** using `FakePhotoLibrary`, an in-memory cache with seeded embeddings and quality, and a seeded generator:
  - `test_noEmbeddings_needsAnalysis`.
  - `test_nilEmbedderID_modelMissing`.
  - `test_answerRemove_marksAndLabels`.
  - `test_undoRemove_unmarksAndDeletesLabel`: Review Focus 4.
  - `test_favouriteRemove_notMarked_notice`.
  - `test_pairCard_everyEighth_whenNeighbourExists`.
  - `test_choose_recordsTrainPair`.
  - `test_statusText_stages`.
  - `test_deleteMarked_skipsChanged`: Review Focus 5.
  - `test_deleteMarked_cancelled_keepsMarks`.
  - `test_cardPicker_uncertaintyAndPairRules`.
- [ ] **Step 2: Run.** Expected: they fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run all package tests.** Expected: 0 failures.
- [ ] **Step 5: Commit.** `feat(train): Train model with active learning, undo, marks and Delete marked`

### Task 8: App UI and wiring

**Files:**
- Create: `App/Train/TrainView.swift`, `App/Train/TrainCardView.swift`, `App/Train/MarkedReviewSheet.swift`
- Modify:
  - `App/HalcyonApp.swift`:
    - load the embedder from `Bundle.main.url(forResource: "MobileCLIP-S2-Image", withExtension: "mlmodelc")`, nil if absent (log it);
    - create `PreferenceService` and `start()` it;
    - pass the embedder to `VisionWorker` and the service to `CleanUpModel` and `TrainModel`.
  - `App/RootView.swift`: the `.train` case shows `TrainView`.
  - `App/CleanUp/CleanUpView.swift`: the learned note and the "Learned" filter.
  - `App/CleanUp/SuggestionCell.swift`: `.learned` badge with `brain.head.profile`.
  - `App/CleanUp/PhotoViewer.swift`: score-line suffix.
  - `project.yml`: add `Models/MobileCLIP-S2-Image.mlpackage` as an optional resource of the Halcyon target, and the TrainFeature and PreferenceKit products.

- [ ] **Step 1: TrainView.**
  - **Header:** `statusText`, a marked-count capsule and a "Delete marked…" button (disabled at 0).
  - **Body by state:** the missing-model or empty-pool texts (exact copy), or the card.
  - **Card:** quick-then-sharp preview as in `SuggestionCell`, with the date below. Pair cards show two side by side.
  - **Keys:**
    - single cards: ← and D remove, → and K keep, Space skip, ⌘Z undo;
    - pair cards: ← and → choose, Space skip.
  - **Swipe:** a horizontal drag beyond 120 pt triggers the same action.
  - **Animation:** the card slides off with `.snappy`.
  - **Footer:** the exact hint.
  - **Notice:** a banner with OK, as in the viewer.
- [ ] **Step 2: MarkedReviewSheet.**
  - A grid of the marked photos with tick boxes (album photos unticked) and an "Unmark" context action.
  - "Delete N" calls `deleteMarked(tickedIDs)`; "Cancel" closes.
- [ ] **Step 3: Clean Up touches.**
  - The note under the header when `learnedSinceAnalysis`.
  - The filter entry "Learned" with its count.
  - The badge.
  - The score-line suffix from `learnedScore(for:)`.
- [ ] **Step 4: Build.**
  - `./scripts/fetch-models.sh && xcodegen generate && xcodebuild -project Halcyon.xcodeproj -scheme Halcyon -configuration Debug build`. Expected: `** BUILD SUCCEEDED **`.
  - The built app bundle contains `MobileCLIP-S2-Image.mlmodelc` (check with `ls`).
  - Temporarily moving `Models/` aside also builds (Review Focus 2). Restore it afterwards.
- [ ] **Step 5: Commit.** `feat(app): Train screen, Delete marked sheet and learned results in Clean Up`
