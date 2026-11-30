# Halcyon: "Delete both" and "Swap" in the viewer (short design)

## Intent
In the side-by-side viewer the user sometimes wants **neither** copy, or thinks Halcyon kept the **wrong** copy. Today they can only send the left photo to To Delete, Maybe or Kept. They want two extra actions with keyboard shortcuts.

## Goals
- **Delete both (B):** the photo *and* the copy being kept go to To Delete.
- **Swap (S):** the photo is kept and the other copy goes to To Delete instead.
- Shortcuts next to the existing ←/→ D M K Esc, plus visible buttons.

## Anti-goals
- Deleting anything immediately. Both actions only change the To Delete list; the user still presses Delete and confirms the system dialog. All of `deleteTicked`'s live re-checks still apply.
- Ever deleting a favourite. If the copy being kept is a favourite, both actions are refused with a notice.

## Approaches
- **Queue into To Delete (chosen by the user):** consistent with D/M/K and the single Delete press; reuses the existing safety checks.
- Delete immediately from the viewer: faster, but adds a second deletion path and bypasses the review list. Rejected.

## Design (decided)
- **Delete both** on suggestion A whose keeper is K:
  - A goes to To Delete (unkept if needed).
  - K becomes a suggestion in the same group: reason "You chose to delete both copies", keeperID = A, ticked.
  - If K is already a suggestion, it is just ticked; no duplicates.
- **Swap** on A with keeper K:
  - A is marked kept (persisted, like K) and recorded as a keep label with source `viewer-swap`.
  - K becomes a ticked suggestion: reason "You preferred the other copy", keeperID = A.
  - Other members of the group pointing at K are re-pointed at A.
    - Exact duplicates keep their tick (identical bytes).
    - Near-duplicates are unticked into Maybe, since they were only compared with K. These don't count as user-removed.
- Favourite keeper → refuse, notice: "The other copy is a favourite, so Halcyon won't delete it. Unfavourite it in Photos first."
- Viewer: after either action, advance to the next item (or close if none), as D/M/K do. If the shown "Keeping" copy is itself in To Delete, label that pane "Also deleting".
- Footer hint gains "B delete both · S swap".
- Re-analysis resets these choices, except A's persisted Kept mark from a swap.

## Left to the builder
How `Suggestion` records exact vs near (a new field set by the Recommender); exact button styling.
