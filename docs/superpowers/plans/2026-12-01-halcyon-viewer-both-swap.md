# Viewer "Delete both" and "Swap" Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Two viewer actions, Delete both (B) and Swap (S), which re-arrange the To Delete list without deleting anything.

**Architecture:**
- `Suggestion` gains `isExactDuplicate`.
- `CleanUpModel` gains `deleteBoth(_:)` and `swapKeeper(_:)`, which add or rewrite `Suggestion`s and `keepers` and then `regroup()`.
- `PhotoViewer` binds B/S keys and buttons.

**Tech Stack:** Swift 6, SwiftUI, XCTest, HalcyonCore package.

**Spec:** `docs/superpowers/specs/2026-12-01-halcyon-viewer-both-swap-design.md`

## Global Constraints
- Nothing is deleted by these actions. Only `deleteTicked()` deletes, after the system dialog.
- Never put a favourite into To Delete. If the keeper `isFavorite`, both actions return false and set `noticeMessage` to exactly: "The other copy is a favourite, so Halcyon won't delete it. Unfavourite it in Photos first."
- Reasons, exactly: "You chose to delete both copies" and "You preferred the other copy".
- Keep-label source for swaps: `"viewer-swap"`.
- Shortcuts: B = delete both, S = swap (case-insensitive). Footer hint: "D delete · M maybe · K keep · B delete both · S swap · Esc close".
- Always write plain `Suggestion` (the module is also named Recommender).

## Review Focus
- Delete both pressed twice in the same group (two members, same keeper) → keeper appears once in To Delete.
- Swap in a 3-member near-duplicate group → the third member moves to Maybe and points at the new keeper; nothing is left pointing at a photo in To Delete without an existing keeper.
- Delete both, then `deleteTicked()` → both ids are passed to `library.delete` (the keeper-exists check must not skip them).
- Actions while `state != .results` → no-op, return false.
- Swap on an item from the Kept or Maybe tab behaves the same as from To Delete.

---

### Task 1: Model support

**Files:**
- Modify: `Packages/HalcyonCore/Sources/Recommender/Suggestion.swift`. Add `public let isExactDuplicate: Bool`, with an init parameter defaulting to `false`.
- Modify: `Packages/HalcyonCore/Sources/Recommender/Recommender.swift`. Pass `isExactDuplicate: group.kind == .exact`.
- Modify: `Packages/HalcyonCore/Sources/CleanUpFeature/CleanUpModel.swift`
- Test: `Packages/HalcyonCore/Tests/CleanUpFeatureTests/CleanUpModelTests.swift` and `RecommenderTests.swift`

**Interfaces (produces):**
- `@discardableResult public func deleteBoth(_ id: String) -> Bool`
- `@discardableResult public func swapKeeper(_ id: String) -> Bool`
- `public func isQueuedForDeletion(_ assetID: String) -> Bool`: true when the id is a ticked, non-kept suggestion. The viewer uses it for the "Also deleting" label.

- [ ] **Step 1: Write failing tests**
  - In `RecommenderTests`: the exact group's suggestions have `isExactDuplicate == true`, and the near group's have `false`.
  - In `CleanUpModelTests`, using the existing `makeModel()` with pairs (a1 keeper, b1) and (a2 keeper, b2):
    - `test_deleteBoth_queuesPhotoAndKeeper`: after `deleteBoth("b1")`, `toDeleteItems` ids ⊇ {"b1","a1"}. The a1 suggestion has reason "You chose to delete both copies" and `keeperID == "b1"`. `recoverableBytes` grows by 1000.
    - `test_deleteBoth_thenDelete_deletesBoth`: `deleteBoth("b1")`, untick b2, `deleteTicked()` → `lib.deleteRequests.last` as a Set == {"a1","b1"}.
    - `test_deleteBoth_twice_noDuplicateKeeper`: needs a 3-member group; add a third asset `c1` (`FixtureImages.jpegRoundTrip(p1, quality: 0.9)`) via `extraAssets`/`extraThumbnails`. If the fixtures don't put c1 in a1's group, build it so they do. Calling `deleteBoth("b1")` and `deleteBoth("c1")` → "a1" appears exactly once in `suggestions`.
    - `test_swap_keepsPhotoAndQueuesKeeper`: `swapKeeper("b1")` → "b1" in `keptItems`; the a1 suggestion is in `toDeleteItems` with reason "You preferred the other copy" and `keeperID == "b1"`; `keeper(for:)` of a1 is b1; `cache.labels()` contains ("b1","keep","viewer-swap"). Then `deleteTicked()` with b2 unticked → deleted set == {"a1"}.
    - `test_swap_repointsNearDuplicatesToMaybe`: in the 3-member group, `swapKeeper("b1")` → c1's `keeperID == "b1"`, and c1 is in `maybeItems`.
    - `test_swap_exactDuplicatesStayTicked`: build an exact group. Add `originals:` to `makeModel` (forwarded to the fake), with identical Data for three assets of equal size and dimensions. After `swapKeeper` on one member, the third member stays in `toDeleteItems` with the new keeperID.
    - `test_favouriteKeeper_refused`: make a1 a favourite (`fav: true`, via a variant of the fixture). `deleteBoth("b1")` and `swapKeeper("b1")` both return false, `noticeMessage` equals the exact text above, and `suggestions` are unchanged.
    - `test_bothSwap_notInResults_noop`: before analysing, both return false.
- [ ] **Step 2: Run tests and see them fail.** `cd Packages/HalcyonCore && swift test --filter "CleanUpModelTests|RecommenderTests"`. They fail to compile or assert.
- [ ] **Step 3: Implement.**
  - `deleteBoth`:
    - guard `.results`, the suggestion exists, `keepers[s.keeperID]` exists and is not a favourite (else set the notice and return false);
    - `move(id, to: .toDelete)`;
    - if the keeper is already in `suggestions`, `move(keeperID, to: .toDelete)`;
    - else append `Suggestion(id: K.id, asset: K, groupID: s.groupID, keeperID: s.id, reason: "You chose to delete both copies", startsTicked: true, isExactDuplicate: s.isExactDuplicate)`, set `keepers[s.id] = s.asset` and insert into `ticked`;
    - `regroup()`.
  - `swapKeeper`:
    - same guards;
    - `markKept([s])`, then remove it from `ticked`, `recordKeep(assetIDs: [s.id], source: "viewer-swap")` and `keepers[s.id] = s.asset`;
    - replace each other suggestion with `keeperID == K.id` by a copy pointing at `s.id`. Exact copies keep their tick; near ones are removed from `ticked` and `userRemoved`;
    - add or replace K as a suggestion (reason "You preferred the other copy", keeperID `s.id`, ticked, unkept if it was kept);
    - `regroup()`.
- [ ] **Step 4: Run all package tests; all pass.** `swift test`. Expected: 0 failures.
- [ ] **Step 5: Commit.** `feat(cleanup): delete-both and swap-keeper actions`

### Task 2: Viewer keys and buttons

**Files:** Modify `App/CleanUp/PhotoViewer.swift`.

**Consumes:** `deleteBoth`, `swapKeeper`, `isQueuedForDeletion` from Task 1.

- [ ] **Step 1:** Add `.onKeyPress(characters: ["b","B"])` and `["s","S"]`. They call a helper that, like `moveCurrent`, captures `next` first, runs the action in `withAnimation(.snappy)`, and advances (or dismisses) only on true.
- [ ] **Step 2:** Add footer buttons "Delete both (B)" and "Swap (S)", disabled when the current item has no keeper. Change the footer hint to the exact text in Global Constraints.
- [ ] **Step 3:** Title the right pane "Also deleting" when `model.isQueuedForDeletion(keeper.id)`, else "Keeping".
- [ ] **Step 4:** Build. `xcodebuild -project Halcyon.xcodeproj -scheme Halcyon -configuration Debug build`. Expected: `** BUILD SUCCEEDED **`.
- [ ] **Step 5: Commit.** `feat(viewer): B/S shortcuts and buttons for delete both and swap`
