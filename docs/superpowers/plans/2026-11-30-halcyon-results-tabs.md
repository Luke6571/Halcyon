# Halcyon Results Tabs Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Results split into To Delete / Maybe tabs; deliberately ticked album items can be deleted; correct notice pluralisation; keep labels only for user-removed items.

**Architecture:** Model changes in `CleanUpModel` (UI-free, TDD), view changes in `App/CleanUp/`.

**Tech Stack:** Swift 6, SwiftUI, XCTest.

**Spec:** `docs/superpowers/specs/2026-11-30-halcyon-results-tabs-design.md` (addendum to `2026-11-30-halcyon-design.md`)

## Global Constraints
- Never suggest a favorite. Nothing is deleted unless it is in To Delete and the user confirms the system dialog.
- The keeper is never deletable and never shown as a full tile.

## Review Focus
1. Toggling while `.deleting` is impossible (existing guard must hold).
2. A deliberately ticked item already in an album at analysis time gets deleted; one added to an album after analysis is skipped (`test_delete_tickedAlbumItem_isDeleted`, `test_delete_newlyAlbumed_isSkipped`).
3. An empty To Delete tab shows "Nothing to delete — check Maybe" and disables Delete.
4. Keep labels exclude untouched Maybe items (`test_deleteTicked_recordsOnlyUserRemovedAsKeep`).
5. Tab counts stay in sync after a delete removes items.

---

### Task 1: Tabs, album fix, labels, notice

**Files:**
- Modify: `Packages/HalcyonCore/Sources/CleanUpFeature/CleanUpModel.swift`
- Modify: `Packages/HalcyonCore/Tests/CleanUpFeatureTests/CleanUpModelTests.swift`
- Modify: `App/CleanUp/CleanUpView.swift`, `App/CleanUp/SuggestionCell.swift` (new small view files allowed)

**Interfaces (Produces):**
```swift
public enum ResultsTab: Sendable, Equatable { case toDelete, maybe }
// on CleanUpModel:
public var tab: ResultsTab                        // default .toDelete; reset to .toDelete on each new analysis
public var toDeleteItems: [Suggestion] { get }    // ticked, ordered like `groups` flattening
public var maybeItems: [Suggestion] { get }       // unticked, same ordering
public func keeper(for s: Suggestion) -> AssetInfo?
public private(set) var noticeMessage: String?    // existing; wording fixed
```
Removed-by-user tracking: an internal `Set<String>` of ids that started ticked and were toggled off; toggling back on removes the id from it.

- [ ] **Step 1: Failing tests** in CleanUpModelTests:
  - `test_toDeleteItems_areTickedOnly_maybeItems_areUnticked`
  - `test_toggle_movesBetweenTabs`
  - `test_delete_tickedAlbumItem_isDeleted` (album item at analysis time, user ticks it → passed to delete)
  - `test_delete_newlyAlbumed_isSkipped` (not in album at analysis, in album at re-check → skipped)
  - `test_deleteTicked_recordsOnlyUserRemovedAsKeep` (one auto-ticked item unticked by the user and one untouched Maybe item → labels contain only the first)
  - `test_skipNotice_singular` → "1 item changed since the analysis and was skipped. Analyse again to refresh."; plural form → "N items changed since the analysis and were skipped. Analyse again to refresh."
  - `test_newAnalysis_resetsTabToDelete`
- [ ] **Step 2:** Run `swift test --package-path Packages/HalcyonCore --filter CleanUpModelTests`. Expected: FAIL.
- [ ] **Step 3:** Implement the model changes. Update existing tests whose expectations change (the old "records unticked as keep" test now follows the user-removed rule).
- [ ] **Step 4:** Run the tests. Expected: PASS. Then run the full suite.
- [ ] **Step 5: UI.**
  - Segmented `Picker` with "To Delete (N)" and "Maybe (M)".
  - The grid shows the current tab's items as 160 pt tiles: the thumbnail, a 44 pt keeper inset in the bottom-right corner (rounded, white border, tooltip "Keeping this copy"), and the reason caption.
  - To Delete tiles show a checkmark badge; Maybe tiles show a "+" badge. Clicking a tile toggles it, with an animated move.
  - Header: "N to delete · X recoverable (estimate)" (+ unavailable).
  - Empty To Delete tab: "Nothing to delete — check Maybe".
  - Remove the old group sections and the keeper tiles.
  - Build: `xcodegen && xcodebuild -scheme Halcyon -destination 'platform=macOS' build` → `** BUILD SUCCEEDED **`. Launch check only.
- [ ] **Step 6: Commit** `feat(cleanup): To Delete / Maybe tabs; deliberate album deletes; user-removed keep labels`.
