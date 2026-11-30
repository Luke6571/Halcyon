# M2 Clutter Detection and Quality-Based Keeper Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Per-photo quality signals (sharpness, exposure, aesthetics, faces/eyes) that drive (a) clutter suggestions and (b) a better choice of which duplicate to keep.

**Architecture:**
- `AnalysisKit` computes `QualitySignals` on the existing ≤512 px preview, inside `VisionWorker`'s queue.
- `HalcyonStore` caches them in a new `quality` table (migration v3).
- `Recommender` picks keepers with a margin-based priority chain and classifies clutter.
- `AnalysisPipeline` wires it together.
- `CleanUpModel` gains a results filter and handles keeper-less (clutter) suggestions.
- The SwiftUI views show the filter, single-pane clutter and a score line.

**Tech Stack:** Swift 6 (strict concurrency), SwiftUI macOS 15+, Apple Vision, Accelerate/CoreGraphics, GRDB 7, XCTest.

**Spec:** `docs/superpowers/specs/2026-12-01-halcyon-m2-clutter-quality-design.md` (main spec: `2026-11-30-halcyon-design.md`)

## Global Constraints
- All analysis is on-device. Never call Vision, dHash or GRDB synchronously on Swift's cooperative pool. Vision runs inside `VisionWorker`'s `OperationQueue`; the pipeline uses the async cache API.
- Favourites are never suggested. Album photos never start ticked. A duplicate group's keeper is never suggested as clutter. A photo gets at most one suggestion; duplicate suggestions win.
- **Screenshots and utility photos never start ticked** (a dark-mode screenshot must not become a "dark" junk tick). Ruling on the spec's precedence list: if `isScreenshot`, the primary kind is `.screenshot`; otherwise the precedence is dark > accidental > veryBlurry > utility > blurry > lowQuality.
- Only `.dark`, `.accidental` and `.veryBlurry` start ticked.
- Missing signals (nil) never produce a clutter suggestion and never change a keeper. Fall back to today's rule.
- Always write plain `Suggestion` (module and type share the name Recommender).
- Copy, exactly:
  - clutter reasons:
    - dark: "Almost completely black"
    - accidental: "Looks like an accidental shot"
    - veryBlurry: "Very blurry"
    - screenshot: "Screenshot"
    - utility: "Looks like a utility photo (receipt, document, note)"
    - blurry: "Blurry"
    - lowQuality: "Low quality"
  - keeper-difference details:
    - "eyes closed — the kept shot has eyes open"
    - "faces look better in the kept shot"
    - "blurrier than the kept shot"
    - "darker than the kept shot"
    - "more washed out than the kept shot"
    - "lower quality than the kept shot"
  - filter labels: "All", "Duplicates", "Screenshots", "Blurry", "Other clutter".
- Starting thresholds live in `Recommender/QualityThresholds.swift`, all as `public static let`:
  - `darkMeanLuma = 0.06`, `darkFraction = 0.9`
  - `veryBlurrySharpness = 0.0005`, `blurrySharpness = 0.0015`
  - `accidentalAesthetics = -0.5`, `accidentalMeanLuma = 0.12`, `lowQualityAesthetics = -0.3`
  - keeper margins: `faceQualityMargin = 0.1`, `sharpnessRatio = 1.3`, `exposureMargin = 0.15`, `aestheticsMargin = 0.15`, `downscaleAreaRatio = 1.5`
  - `eyeClosedRatio = 0.18`. This one lives in AnalysisKit as `EyeOpenness.closedRatio`, because the extractor uses it.
- Sharpness is defined as the variance of a 3×3 Laplacian over the luma (0…1) of the preview scaled so its long side is 256 px. This makes values comparable across sizes.
- `QualitySignals.revision` constant = 1, stored with every cache row.

## Review Focus
1. A dark-mode screenshot (mean luma 0.04) → `.screenshot`, unticked. Never `.dark`. Test in Task 4.
2. A duplicate group where one member has nil signals (preview unavailable) → keeper chosen by today's rule; no quality reason; no clutter for it. Test in Task 4.
3. A results filter is active and the user presses Delete → only the ticked items *visible under the filter* are deleted. Test in Task 5.
4. Upgrading a v2 cache that already holds feature prints → v3 migrates; first run re-reads the preview once per photo (no feature-print recompute); second run makes zero thumbnail requests. Test in Task 5.
5. A clutter suggestion (no keeper) → `deleteTicked` does not skip it for a "missing keeper"; `deleteBoth`/`swapKeeper` return false for it. Test in Task 3.

---

### Task 1: Quality signals extraction (AnalysisKit)

**Files:**
- Create: `Packages/HalcyonCore/Sources/AnalysisKit/QualitySignals.swift`, `Packages/HalcyonCore/Sources/AnalysisKit/QualityAnalyzer.swift`
- Modify: `Packages/HalcyonCore/Sources/AnalysisKit/VisionWorker.swift`
- Modify: `Packages/HalcyonCore/Sources/TestSupport/FixtureImages.swift` (add `solid(gray: Double, size:)` and `blurred(_:radius:)`)
- Test: `Packages/HalcyonCore/Tests/AnalysisKitTests/QualityAnalyzerTests.swift`, `VisionWorkerTests.swift`

**Interfaces (produces):**
```swift
public struct QualitySignals: Sendable, Hashable, Codable {
    public static let revision = 1
    public var sharpness: Double; public var meanLuma: Double
    public var darkFraction: Double      // luma < 0.06
    public var brightFraction: Double    // luma > 0.97
    public var aesthetics: Double?       // VNCalculateImageAestheticsScoresRequest overallScore, -1…1
    public var isUtility: Bool?
    public var faceCount: Int
    public var faceQuality: Double?      // mean VNDetectFaceCaptureQualityRequest quality; nil when no faces
    public var eyesClosedCount: Int      // faces whose both eyes are closed
    // memberwise public init
}
public enum EyeOpenness {
    public static let closedRatio = 0.18
    /// Height/width of the bounding box of an eye's landmark points; 0 for < 3 points.
    public static func ratio(_ points: [CGPoint]) -> Double
    public static func isClosed(left: [CGPoint], right: [CGPoint]) -> Bool  // both ratios < closedRatio
}
public struct QualityAnalyzer: Sendable {
    public init()
    /// Synchronous; call only from VisionWorker's queue. Pixel stats always; Vision parts nil/0 if a request fails.
    public func signals(for image: CGImage) -> QualitySignals
}
// VisionWorker (replaces the old analyse):
public func analyse(_ image: CGImage) async throws -> (featurePrint: FeaturePrint, dHash: UInt64, quality: QualitySignals)
public func quality(_ image: CGImage) async throws -> QualitySignals
```

- [ ] **Step 1: Write failing tests.** In `QualityAnalyzerTests`:
  - `test_sharpness_checkerboardSharperThanBlurred`: `signals(for: checkerboard()).sharpness > 3 * signals(for: blurred(checkerboard(), radius: 4)).sharpness`.
  - `test_exposure_black`: `solid(gray: 0)` gives meanLuma < 0.01, darkFraction > 0.99, brightFraction == 0.
  - `test_exposure_white`: `solid(gray: 1)` gives brightFraction > 0.99.
  - `test_sharpness_scaleInvariant`: noisePattern at 512 vs resized to 1024 → sharpness within 2× of each other.
  - `test_noFaces_onNoise`: faceCount == 0, faceQuality == nil, eyesClosedCount == 0.
  - `test_aesthetics_inRange`: if non-nil, in -1…1.
  - `test_eyeOpenness_ratio`: points of a 10×1 box → 0.1; 10×5 → 0.5; fewer than 3 points → 0.
  - `test_isClosed_bothEyesRequired`: one open and one closed → false.

  In `VisionWorkerTests`: `analyse` returns quality with the same sharpness as `QualityAnalyzer().signals` for the same image, and `quality(_:)` matches too.
- [ ] **Step 2: Run** `swift test --filter "QualityAnalyzerTests|VisionWorkerTests"`. Expected: compile failure / FAIL.
- [ ] **Step 3: Implement.**
  - Pixel stats: draw into a 256-long-side 8-bit gray `CGContext`, then compute Laplacian variance and the luma stats.
  - Vision: one `VNImageRequestHandler.perform([aesthetics, faceQuality, landmarks])`. Landmarks give `leftEye`/`rightEye` `normalizedPoints`.
  - If the aesthetics request is unavailable or fails, aesthetics and isUtility are nil.
  - `VisionWorker.analyse` computes the quality in the same operation; `quality(_:)` uses the same job/cancellation pattern as today.
  - Update existing callers of `analyse` (`AnalysisPipeline.fingerprint`) to destructure the 3-tuple, ignoring quality for now.
- [ ] **Step 4: Run** `swift test`. Expected: all pass.
- [ ] **Step 5: Commit** `feat(analysis): quality signals (sharpness, exposure, aesthetics, faces, eyes)`

### Task 2: Quality cache (HalcyonStore)

**Files:** Modify `Sources/HalcyonStore/Schema.swift`, `Sources/HalcyonStore/AnalysisCache.swift`. Test: `Tests/HalcyonStoreTests/AnalysisCacheTests.swift`.

**Interfaces (produces):**
```swift
public func fetchQuality(assetID: String, modificationDate: Date?) throws -> QualitySignals?
public func fetchQualityAsync(assetID: String, modificationDate: Date?) async throws -> QualitySignals?
public func upsertQuality(assetID: String, modificationDate: Date?, _ q: QualitySignals) throws
public func upsertQualityAsync(assetID: String, modificationDate: Date?, _ q: QualitySignals) async throws
```

- **Migration `v3`:** table `quality`:
  - `assetID` text primary key;
  - `modificationDate` double;
  - `revision` integer not null;
  - one column per signal (nullable where the field is optional);
  - `createdAt` double.
- **Fetch rule:** returns nil when the modificationDate differs or `revision != QualitySignals.revision`. Use the same date comparison as `fetch`.

- [ ] **Step 1: Failing tests:**
  - `test_quality_roundTrip`: all fields, including nil aesthetics.
  - `test_quality_staleModificationDate_nil`
  - `test_quality_oldRevision_nil`: insert a row with revision 0 via raw SQL.
  - `test_migration_fromV2_keepsAnalysisRows`: create a DB file in a temp dir, migrate only up to v2 (`migrator.migrate(db, upTo: "v2")`), insert an analysis row, open `AnalysisCache(path:)`; the analysis row is still fetched and `fetchQuality` is nil.
- [ ] **Step 2: Run** `swift test --filter AnalysisCacheTests`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `swift test`. Expected: all pass.
- [ ] **Step 5: Commit** `feat(store): cache quality signals (migration v3)`

### Task 3: Suggestion kinds and keeper-less suggestions

**Files:**
- Modify: `Sources/Recommender/Suggestion.swift`, `Sources/Recommender/Recommender.swift` (call site only)
- Modify: `Sources/CleanUpFeature/CleanUpModel.swift`
- Modify: `App/CleanUp/SuggestionCell.swift`, `App/CleanUp/PhotoViewer.swift`, `App/CleanUp/CleanUpView.swift` (compile only: optional keeper)
- Test: `RecommenderTests.swift`, `CleanUpModelTests.swift`

**Interfaces (produces):**
```swift
public enum ClutterKind: String, Sendable, Hashable, CaseIterable { case dark, accidental, veryBlurry, screenshot, utility, blurry, lowQuality }
public enum SuggestionKind: Sendable, Hashable { case exactDuplicate, nearDuplicate, clutter(ClutterKind) }
// Suggestion: `keeperID: String?`, `kind: SuggestionKind`; `isExactDuplicate` becomes a computed `kind == .exactDuplicate`.
// init(id:asset:groupID:keeperID:reason:startsTicked:kind:) — `kind` replaces the `isExactDuplicate:` parameter.
```

**Model changes:**
- `keeper(for:)` returns nil when keeperID is nil.
- `deleteBoth`/`swapKeeper` return false (no notice) for keeper-less suggestions.
- In `deleteTicked`:
  - the keeper-exists check and the paired-deletion guard apply only when keeperID is non-nil;
  - the lookup set uses `compactMap` over keeperIDs.
- `regroup()` sorts groups by the keeper's creationDate, else the earliest member creationDate.
- **Test seam:** to test clutter before Task 5 wires the pipeline, add `CleanUpModel.applyForTesting(_ result: AnalysisResult)`, marked `@_spi(Testing) public`, that calls the private `apply`.

- [ ] **Step 1: Failing tests:**
  - `RecommenderTests`: existing exact/near assertions now check `kind`.
  - `CleanUpModelTests`:
    - `test_clutterSuggestion_deletesWithoutKeeper`: `applyForTesting` with one clutter Suggestion (keeperID nil, ticked) for asset "b2" in the fake library; `deleteTicked()` deletes ["b2"] and no notice is set.
    - `test_clutterSuggestion_bothAndSwapRefused`: both return false and `noticeMessage` is nil.
    - `test_groupsSortedWithoutKeeper`: the clutter group is placed by its own date.
- [ ] **Step 2: Run** `swift test --filter "CleanUpModelTests|RecommenderTests"`. Expected: FAIL.
- [ ] **Step 3: Implement.** Fix the app's compile sites (no behaviour change beyond nil handling).
- [ ] **Step 4: Run** `swift test` and `xcodebuild -project ../../Halcyon.xcodeproj -scheme Halcyon -configuration Debug build -quiet` from the repo root. Expected: pass and BUILD SUCCEEDED.
- [ ] **Step 5: Commit** `refactor(recommender): suggestion kinds; clutter suggestions have no keeper`

### Task 4: Quality-aware keeper and clutter rules (Recommender)

**Files:** Create `Sources/Recommender/QualityThresholds.swift` and `Sources/Recommender/ClutterClassifier.swift`. Modify `Sources/Recommender/Recommender.swift`. Test: `Tests/RecommenderTests/KeeperQualityTests.swift`, `ClutterClassifierTests.swift`.

**Interfaces (produces):**
```swift
// Recommender — new primary entry point (the old one stays, delegating with quality: { _ in nil }):
public static func suggestions(
    for groups: [DuplicateGroup],
    quality: (String) -> QualitySignals?,
    similarity: (_ keeperID: String, _ memberID: String) -> NearSimilarity?
) -> [Suggestion]
public enum ClutterClassifier {
    /// nil = not clutter. `info.isFavorite` → nil.
    public static func classify(_ info: AssetInfo, _ q: QualitySignals?) -> (kind: ClutterKind, reason: String, startsTicked: Bool)?
    public static func suggestions(for assets: [AssetInfo], quality: (String) -> QualitySignals?, excluding: Set<String>) -> [Suggestion]
}
```

**Keeper algorithm:**
- Favourites pool first (as today).
- Then a tournament over members in group order: `best = members[0]`, and for each next candidate `c`, `if isBetter(c, than: best) { best = c }`.
- `isBetter(a, than: b)` returns the first decisive step, in this order:
  1. **Downscale:** both are the same shot (exact group, or `similarity(a,b)` ≤ `Thresholds.autoTickDistance` and hamming ≤ `Thresholds.autoTickHamming`) and the area ratio ≥ `downscaleAreaRatio`. The larger wins.
  2. **Eyes:** if both have signals: fewer `eyesClosedCount` wins.
  3. **Faces:** both faceQuality non-nil, and the difference > `faceQualityMargin`.
  4. **Sharpness:** ratio ≥ `sharpnessRatio`.
  5. **Exposure:** badness = darkFraction + brightFraction; the difference > `exposureMargin`.
  6. **Aesthetics:** both non-nil, and the difference > `aestheticsMargin`.
  7. Today's `isBetterKeeper`.
- If either side lacks signals, steps 2–6 are skipped.

**Member reason:**
- Exact: unchanged.
- Near (ticked bound): "Near-duplicate · <detail>".
- Near (loose): "Similar shot · <detail>".
- `<detail>` is the first quality step at which the keeper beats this member (comparing keeper vs member with the same margins); "darker"/"more washed out" is chosen by which fraction is larger on the member.
- If no quality step decides, keep today's reasons exactly.
- The album suffix and tick rules are unchanged.

**Clutter rules** (order; first match wins):
1. `isScreenshot` → screenshot, Maybe (no signals needed).
2. No signals → nil.
3. **dark:** meanLuma < darkMeanLuma and darkFraction ≥ darkFraction → ticked.
4. **accidental:** aesthetics < accidentalAesthetics, faceCount == 0, isUtility != true, and (sharpness < blurrySharpness or meanLuma < accidentalMeanLuma) → ticked.
5. **veryBlurry:** sharpness < veryBlurrySharpness and (aesthetics ?? 0) < 0 → ticked.
6. **utility:** isUtility == true → Maybe.
7. **blurry:** sharpness < blurrySharpness → Maybe.
8. **lowQuality:** aesthetics < lowQualityAesthetics → Maybe.

Album photos always start unticked and get " · in an album" appended. Each clutter suggestion gets its own fresh `groupID` and keeperID nil.

- [ ] **Step 1: Failing tests,** using synthetic `QualitySignals`.
  - `KeeperQualityTests`:
    - `test_eyesOpenBeatsHigherResolution_whenNotDownscale`: the similarity closure returns distance 0.3.
    - `test_downscaledCopy_resolutionWins`: distance 0.05, area 2×.
    - `test_smallSharpnessDifference_doesNotFlip`: ratio 1.1 → today's rule.
    - `test_missingSignals_fallsBackToTodaysRule`
    - `test_favouriteStillWins_evenWithEyesClosed`
    - `test_memberReason_namesEyes`: "Near-duplicate · eyes closed — the kept shot has eyes open".
    - `test_memberReason_darker`
    - `test_exactGroup_reasonUnchanged`
  - `ClutterClassifierTests`:
    - one test per kind;
    - `test_darkModeScreenshot_isScreenshotNotDark`;
    - `test_utilityNeverTicked`;
    - `test_favouriteNeverClutter`;
    - `test_albumPhotoUnticked_withSuffix`;
    - `test_nilSignals_notClutter_exceptScreenshot`;
    - `test_excludedIDs_skipped`;
    - `test_eachClutterHasOwnGroup_noKeeper`.
- [ ] **Step 2: Run** `swift test --filter "KeeperQualityTests|ClutterClassifierTests|RecommenderTests"`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `swift test`. Expected: all pass (the old `RecommenderTests` are unchanged in behaviour).
- [ ] **Step 5: Commit** `feat(recommender): quality-aware keeper and clutter classifier`

### Task 5: Pipeline wiring and results filter (CleanUpFeature)

**Files:**
- Modify: `Sources/CleanUpFeature/AnalysisPipeline.swift`, `Sources/CleanUpFeature/CleanUpModel.swift`
- Modify: `Sources/LibraryKitTesting/FakePhotoLibrary.swift` (only if needed)
- Test: `AnalysisPipelineTests.swift`, `CleanUpModelTests.swift`

**Interfaces (produces):**
```swift
// AnalysisResult gains: public let quality: [String: QualitySignals]  (init param, default [:])
public enum ResultsFilter: Sendable, CaseIterable { case all, duplicates, screenshots, blurry, otherClutter }
// CleanUpModel:
public var filter: ResultsFilter = .all
public func count(_ tab: ResultsTab, _ filter: ResultsFilter) -> Int
public var visibleItems: [Suggestion]   // current tab ∩ filter, in group order
public func quality(for assetID: String) -> QualitySignals?
```
- `blurry` = veryBlurry + blurry; `otherClutter` = dark, accidental, utility, lowQuality.

**Pipeline `fingerprint`:**
- (a) Cached analysis **and** current quality → no preview request.
- (b) Cached analysis but no quality → request the preview (same `allowNetwork`) and run `worker.quality` only. On success `upsertQualityAsync`; if unavailable, keep the asset with nil quality. It is still analysed, not counted unavailable.
- (c) Nothing cached → `worker.analyse`, then upsert both.

**After grouping:**
- call `Recommender.suggestions(for:quality:similarity:)`;
- then `ClutterClassifier.suggestions(for: analyzed infos, quality:, excluding: every member id of every group)`;
- append the clutter suggestions;
- add keepers only for duplicate suggestions.

**Model:**
- `deleteTicked()` deletes only ticked, non-kept items matching `filter`.
- `keepAll(tab)` acts on the filtered items.
- `apply` resets `filter = .all`.
- `toDeleteItems`/`maybeItems`/`keptItems` stay unfiltered (they drive counts). Add filtered variants used by `visibleItems`.

- [ ] **Step 1: Failing tests.**
  - `AnalysisPipelineTests`:
    - `test_blackFrame_isTickedDarkClutter`: the fake asset's thumbnail is `solid(gray: 0)` with no duplicate partner.
    - `test_screenshot_isMaybeScreenshot`: AssetInfo `isScreenshot: true`.
    - `test_cachedAnalysisWithoutQuality_rereadsPreviewOnce`: pre-populate the cache with `upsert(CachedAnalysis)` for an asset; run twice; thumbnail requests == 1 total, and the analysis row is unchanged.
    - `test_secondRun_usesCache_noThumbnailRequests`: existing test, must still pass.
  - `CleanUpModelTests`:
    - `test_filter_counts`
    - `test_deleteWithFilter_onlyDeletesVisible`: a ticked duplicate and a ticked dark clutter exist; with filter `.blurry`/`.otherClutter`, Delete removes only the clutter one.
    - `test_keepAll_respectsFilter`
    - `test_quality_exposedForViewer`
- [ ] **Step 2: Run** `swift test --filter "AnalysisPipelineTests|CleanUpModelTests"`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `swift test`. Expected: all pass.
- [ ] **Step 5: Commit** `feat(cleanup): clutter suggestions, quality-aware keepers and results filter`

### Task 6: UI — filter, clutter tiles and viewer score line

**Files:** Modify `App/CleanUp/CleanUpView.swift`, `App/CleanUp/SuggestionCell.swift`, `App/CleanUp/PhotoViewer.swift`.

**Consumes:** `filter`, `count(_:_:)`, `visibleItems`, `quality(for:)` (Task 5), `Suggestion.kind`, optional keeper (Task 3).

- [ ] **Step 1:** CleanUpView: a segmented `Picker` under the tab picker with the exact labels from Global Constraints plus counts for the current tab (e.g. "Blurry 12"). The grid and the viewer's item list use `model.visibleItems`. The Delete button's count is the visible ticked count.
- [ ] **Step 2:** SuggestionCell: no keeper inset when `keeper(for:)` is nil. A small SF Symbol badge per clutter kind: screenshot `camera.viewfinder`, blurry/veryBlurry `drop`, dark `moon.fill`, accidental `hand.raised`, utility `doc.text`, lowQuality `wand.and.stars.inverse`.
- [ ] **Step 3:** PhotoViewer:
  - single pane (full width) when there is no keeper;
  - B/S buttons and keys disabled for keeper-less items;
  - under each pane's metadata, a caption score line from `model.quality(for:)`: `Sharpness <value formatted to 4 decimals> · Quality <aesthetics 2dp or "–"> · Brightness <meanLuma as %> · Faces <n> · Eyes closed <n>`;
  - "No quality data" when nil.
- [ ] **Step 4:** Build from the repo root: `xcodebuild -project Halcyon.xcodeproj -scheme Halcyon -configuration Debug build -quiet`. Expected: success, no errors.
- [ ] **Step 5: Commit** `feat(ui): results filter, clutter badges and viewer quality line`
