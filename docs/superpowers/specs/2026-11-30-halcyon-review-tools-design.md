# Halcyon — iCloud previews, Keep all, kept photos, large viewer (short design)

Approved by the user 2026-11-30, as an addendum to `2026-11-30-halcyon-design.md` and `2026-11-30-halcyon-results-tabs-design.md`.

## Why
On the user's real library (Optimize Mac Storage on), many photos were "unavailable offline". The user also wants:
- to clear a whole tab at once;
- photos they kept not to reappear on re-analysis;
- a way to reset that kept list;
- a large side-by-side view to compare a photo with the copy being kept.

## Decisions (made by the user)
- **Previews: local first, then download.** For each photo, the first match wins:
  1. A cached fingerprint (no image is loaded).
  2. A local high-quality preview (512 px).
  3. Any local preview, even a smaller one.
  4. If the setting "Download previews from iCloud when needed" is on (default on), a 512 px preview fetched through PhotoKit with network allowed.
  Full originals are still downloaded only for exact-duplicate checksums. A photo that fails all four steps counts as unavailable.
- **Keep all:** each tab (To Delete, Maybe) has a "Keep all" button that marks every photo in that tab as kept and removes them from the results.
- **Kept photos don't reappear:**
  - A photo marked kept (by Keep all, or by being moved out of To Delete and surviving a completed Delete) is never suggested again, unless its modificationDate changes.
  - A kept photo can still be another photo's keeper.
  - Untouched Maybe items and ticked-but-not-deleted items are not marked kept.
- **Kept tab and reset:**
  - A third tab, **Kept (K)**, lists kept photos found in the current analysis. Clicking one un-keeps it and moves it to Maybe.
  - "Reset kept photos…" (in the Kept tab and in Settings) clears ALL kept marks after a confirmation: "Reset all kept photos? N photos will be able to appear in results again. This can't be undone."
- **Large viewer:**
  - Double-click a tile or press Space to open it.
  - The photo and its keeper are shown side by side at large size (about 1600 px previews, downloaded if allowed), each with resolution, file size, date and the reason.
  - Keys: ← → next/previous item in the current tab; D → To Delete; M → Maybe; K → Kept; Esc closes.

## Claude's calls (for the builder)
- Kept marks live in the SQLite cache (migration "v2" table `kept(assetID PRIMARY KEY, modificationDate, createdAt)`). Existing keep labels stay as the learning record.
- The Settings screen replaces the "Coming soon" placeholder. It has the download switch and "Reset kept photos…".
- The viewer uses `thumbnail(for:maxPixel:allowNetwork:)` at 1600 and shows a spinner while loading.

## Non-goals
Clutter detection (next milestone), Train mode, and video.
