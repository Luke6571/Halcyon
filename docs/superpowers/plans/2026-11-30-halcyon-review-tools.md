# Halcyon Review Tools Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Fewer "unavailable" photos via a local-then-iCloud preview fallback; Keep all; a persistent kept list with a Kept tab and a confirmed reset; a large side-by-side viewer; a Settings screen.

**Architecture:** LibraryKit gains a network-aware thumbnail call. HalcyonStore gains a `kept` table. CleanUpModel filters out kept photos and manages three tabs. App gains a viewer sheet and a Settings view.

**Tech Stack:** Swift 6, SwiftUI, PhotoKit, GRDB, XCTest.

**Spec:** `docs/superpowers/specs/2026-11-30-halcyon-review-tools-design.md` (plus the earlier Halcyon specs)

## Global Constraints
- Never suggest a favorite. Delete only after the user presses Delete and confirms the macOS dialog. The keeper is never deletable.
- Full originals are downloaded only for exact-duplicate checksums. Previews are downloaded only when the setting is on.
- No network use beyond PhotoKit.
- Reset of kept photos requires an explicit confirmation dialog.

## Review Focus
1. Download setting off → no thumbnail request uses network (`test_networkOff_neverRequestsNetworkPreview`).
2. A kept photo whose modificationDate changed reappears (`test_keptButEdited_reappears`).
3. Keep all on an empty tab is a no-op; Keep all while `.deleting` is impossible.
4. Reset kept only after confirmation; the model API itself performs the reset, so the confirmation lives in the view (verify visually).
5. A kept photo serving as a keeper still makes its duplicates suggestible (`test_keptPhoto_canStillBeKeeper`).

---

### Task 1: Local-then-iCloud preview fallback

**Files:** modify `Sources/LibraryKit/{PhotoLibrary,PhotoKitLibrary}.swift`, `Sources/LibraryKitTesting/FakePhotoLibrary.swift`, `Sources/CleanUpFeature/AnalysisPipeline.swift`; tests in `Tests/CleanUpFeatureTests/AnalysisPipelineTests.swift` and `Tests/LibraryKitTests/`.

**Interfaces:**
- Replace `thumbnail(for:maxPixel:)` with `func thumbnail(for id: String, maxPixel: Int, allowNetwork: Bool) async throws -> CGImage?` (nil = unavailable). Update all callers, including App views (they pass the setting).
- PhotoKit order: (a) `.highQualityFormat`, network off; (b) if nil, `.fastFormat`/`.opportunistic` with network off, accepting whatever local image exists (degraded allowed); (c) if still nil and `allowNetwork`, `.highQualityFormat` with network on. Each request is cancellable via `cancelImageRequest` in `withTaskCancellationHandler`, and its continuation resumes exactly once.
- Fake: add init param `networkOnlyThumbnails: [String: CGImage] = [:]`, returned only when `allowNetwork == true`. Record `networkThumbnailRequests: [String: Int]`.
- `AnalysisPipeline.run(range:allowNetworkPreviews:onProgress:)`. The default for `allowNetworkPreviews` is not allowed: the caller must pass it.

- [ ] Tests:
  - `test_networkOff_neverRequestsNetworkPreview` (network-only asset → unavailable, and `networkThumbnailRequests` is empty)
  - `test_networkOn_usesNetworkPreview` (same asset → analysed)
- [ ] Run them. Expected: FAIL. Implement. Run them. Expected: PASS. Run the full suite.
- [ ] Commit: `feat(library): local-then-iCloud preview fallback`

### Task 2: Kept list in the store

**Files:** modify `Sources/HalcyonStore/{Schema,AnalysisCache}.swift`; tests in `Tests/HalcyonStoreTests/AnalysisCacheTests.swift`.

**Interfaces:** migration `"v2"` creates `kept(assetID TEXT PRIMARY KEY, modificationDate REAL, createdAt REAL)`.
```swift
public func markKept(_ items: [(assetID: String, modificationDate: Date?)]) throws   // upsert
public func unmarkKept(assetIDs: [String]) throws
public func keptModificationDates() throws -> [String: Date?]
public func keptCount() throws -> Int
public func resetKept() throws
```
- [ ] Tests:
  - `test_markKept_thenRead`
  - `test_markKept_upsertsNewModDate`
  - `test_unmarkKept`
  - `test_resetKept_clearsAll`
  - `test_v1Database_migratesToV2` (open a v1-only database file created by the test, reopen it, and check the kept table exists while the analysis rows survive)
- [ ] Run them. Expected: FAIL. Implement. Run them. Expected: PASS. Commit: `feat(store): persistent kept list`

### Task 3: Model — Keep all, Kept tab, filtering, reset

**Files:** modify `Sources/CleanUpFeature/CleanUpModel.swift`; tests in `Tests/CleanUpFeatureTests/CleanUpModelTests.swift`.

**Interfaces:**
- `ResultsTab` gains `.kept`.
- `public var keptItems: [Suggestion]`: suggestions from this analysis that are kept and whose modificationDate still matches.
- `toDeleteItems` and `maybeItems` exclude kept items.
- `public func keepAll(_ tab: ResultsTab)`: only for `.toDelete` and `.maybe`; a no-op when the tab is empty or state != `.results`. It marks every item in the tab kept in the store, unticks them, and they move to Kept.
- `public func unkeep(_ id: String)`: unmarks, and the item moves to Maybe.
- `public func resetKept()`: calls `store.resetKept()`, and all kept items in the current results move to Maybe.
- `public var keptTotalCount: Int`: the store count, for the confirmation text.
- On a successful delete, also `markKept` the user-removed ids (as well as recording the keep labels).
- `public var allowNetworkPreviews: Bool` (default true; the app binds it to `@AppStorage("downloadPreviews")`) is passed to `run`.
- `toggle` and the viewer's move actions use `public func move(_ id: String, to tab: ResultsTab)`: `.kept` marks kept, `.toDelete` ticks (and unkeeps), `.maybe` unticks (and unkeeps). `toggle` keeps its current meaning.

- [ ] Tests:
  - `test_keepAll_maybe_marksKept_andEmptiesTab`
  - `test_keptPhoto_notSuggestedOnReanalysis`
  - `test_keptButEdited_reappears`
  - `test_keptPhoto_canStillBeKeeper`
  - `test_unkeep_movesToMaybe`
  - `test_resetKept_movesAllToMaybe`
  - `test_successfulDelete_marksUserRemovedKept`
  - `test_keepAll_emptyTab_noop`
  - `test_move_toEachTab`
- [ ] Run them. Expected: FAIL. Implement. Run them. Expected: PASS. Commit: `feat(cleanup): keep all, kept tab, reset`

### Task 4: UI — Kept tab, Keep all, large viewer, Settings

**Files:** modify `App/CleanUp/CleanUpView.swift` and `App/RootView.swift`; create `App/CleanUp/PhotoViewer.swift` and `App/Settings/SettingsView.swift`.
- Segmented picker with three tabs: To Delete (N), Maybe (M), Kept (K).
- "Keep all" button in the To Delete and Maybe tab bars, disabled when the tab is empty.
- In the Kept tab: a "Reset kept photos…" button with a `.confirmationDialog` or alert, worded exactly: title "Reset all kept photos?", message "\(n) photos will be able to appear in results again. This can't be undone.", buttons "Reset" (destructive) and "Cancel".
- **PhotoViewer** (a sheet sized about 80% of the window):
  - Left: the suggestion. Right: the keeper (labelled "Keeping"). Images at maxPixel 1600, with network per the setting and a spinner while loading.
  - Under each image: pixel size, ByteCountFormatter file size, creation date. Above them: the reason.
  - Keys: ←/→ previous/next item in the current tab; D/M/K move the item, then advance; Esc closes.
  - Opened by double-click or Space on a tile.
- **SettingsView** replaces the placeholder: a Toggle "Download previews from iCloud when needed" bound to `@AppStorage("downloadPreviews")` (default true), plus "Reset kept photos…" with the same confirmation.
- [ ] Build: `xcodegen && xcodebuild -scheme Halcyon -destination 'platform=macOS' build` → `** BUILD SUCCEEDED **`, then a launch check.
- [ ] Commit: `feat(app): kept tab, keep all, photo viewer, settings`
