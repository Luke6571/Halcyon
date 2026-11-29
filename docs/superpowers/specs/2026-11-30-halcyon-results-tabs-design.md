# Halcyon — Results tabs & album-delete fix (short design)

Approved by the user 2026-11-30, as an addendum to `2026-11-30-halcyon-design.md`.

## Why
The user found a mixed ticked/unticked grid "no better than choosing the photos myself". The app should do the sorting: show what it will delete, and keep the borderline cases separate.

## Approaches
- **Two tabs, To Delete / Maybe (chosen by the user):** the main view holds only what will be deleted, and the borderline cases are one click away.
- One list with a "show more" button: simpler, but it hides the borderline cases behind a button. Rejected.

## Design
- Results show a segmented control: **To Delete (N)** (default) and **Maybe (M)**.
  - To Delete = ticked suggestions. Maybe = unticked suggestions (looser "Similar" matches, album items).
- **Tiles:**
  - Each tile shows the suggestion thumbnail, its reason (2 lines), and a small inset thumbnail of the keeper in the corner. The keeper is no longer shown as a full tile.
  - Clicking a tile toggles it, moving it to the other tab. Maybe tiles show a "+" affordance; To Delete tiles show a checkmark.
- **Header:** "N to delete · X recoverable (estimate)", plus "· K unavailable offline" when K > 0. The Delete button deletes the To Delete set only.
- **Ordering:** by keeper creationDate per sortOrder (as today), then the suggestion's own order.
- **Album fix:** the delete re-check skips an item for being in an album only if it is in an album now but was not at analysis time (`now.isInUserAlbum && !analysed.isInUserAlbum`). Items ticked deliberately that were already in an album are deleted.
- **Notice wording:** the skip notice pluralises correctly ("1 item … was skipped" / "N items … were skipped").
- **Keep labels (builder's call, Claude):** after a successful delete, record "keep" only for suggestions the user moved out of To Delete. Items that started in Maybe and were never touched are not labelled. Why: M3 learns from these labels.

## Non-goals
Train mode, new detectors, and changes to thresholds.
