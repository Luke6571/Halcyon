# Halcyon M2: Clutter detection and quality-based keeper choice (design)

## Intent and why
Halcyon's user cares equally about storage and about clutter that buries good photos (main spec: `2026-11-30-halcyon-design.md`). M0–M1 found duplicates. M2 adds two things:
- **Clutter:** screenshots, blurry shots, accidental shots (pocket shots, near-black frames, floor/ceiling), and "utility" photos (receipts, whiteboards, parking spots, documents).
- **A better choice of which copy to keep.** The user reports that in duplicate groups Halcyon often keeps the wrong copy. Today the keeper is chosen by favourite → most pixels → largest file → earliest date. The user asked for eyes open/closed and lighting to count. M2 computes exactly those quality signals, so the keeper choice uses them now. M3's learned preferences refine it later.

## Goals
- Per-photo **quality signals**, computed locally on the existing ~512 px preview, in the same pass as the feature print, and cached:
  - sharpness;
  - exposure (mean brightness, near-black fraction, blown-highlight fraction);
  - Apple Vision aesthetics (`VNCalculateImageAestheticsScoresRequest`: `overallScore`, `isUtility`);
  - faces: count, `VNDetectFaceCaptureQualityRequest` quality, and eye openness from `VNDetectFaceLandmarksRequest` eye landmarks, giving a count of faces with eyes closed.
- **Clutter suggestions** in the existing To Delete and Maybe tabs, each with a plain reason, counted in the storage estimate.
- **Balanced boldness (chosen by the user):**
  - *Ticked (To Delete), near-certain junk only:* almost-black frames, extremely blurry shots, accidental shots (very low aesthetics with no faces and not a utility photo, plus very blurry or very dark).
  - *Maybe (unticked):* screenshots, utility photos, mildly blurry shots, low-quality shots.
  - Favourites are never suggested. Album photos are never ticked automatically (existing rule).
- **Quality-aware keeper in duplicate groups:** after favourites, prefer the copy with eyes open, better face quality, sharper, better exposed and with higher aesthetics. Resolution still wins when one copy is clearly a downscaled version of another (same shot). Members get a reason naming the difference, e.g. "Eyes closed — the kept shot has eyes open", "Blurrier than the kept shot", "Darker than the kept shot".
- **Visible scores for calibration:** the viewer shows a small line of the signals for each photo (sharpness, quality, brightness, faces, eyes closed). Thresholds need tuning on the user's real library, and this lets the user and Claude see why a call was made.
- **Filter in results:** a small filter (All · Duplicates · Screenshots · Blurry · Other clutter) with counts, applying to the current tab.

## Non-goals (M2)
Videos (M4); learned preferences / Train mode (M3); semantic tags such as "receipt" vs "whiteboard" beyond Vision's utility flag (M3 with MobileCLIP); burst/scene grouping beyond today's near-duplicates.

## Anti-goals
- Treating blurry, old, low-quality or screenshot as automatically deletable. Only the near-certain junk listed above starts ticked; everything else is Maybe.
- Suggesting a duplicate group's keeper as clutter, or suggesting one photo twice. Duplicate suggestions take precedence over clutter for the same photo.
- Making existing duplicate results worse: when quality signals are missing (unavailable preview, analysis failure), the keeper falls back to today's rule.
- Sending anything off the Mac. Blocking Swift's cooperative pool (all Vision work stays on `VisionWorker`'s queue; GRDB stays async).

## Approaches
- **A. Extend the existing analysis pass (chosen):** `VisionWorker` runs the extra Vision requests on the same preview in the same `perform`. Signals live in a new cache table with an algorithm revision. Recommender gains clutter rules and a quality-aware keeper. Cheapest and consistent with M1.
- B. A separate second pass over the library after duplicates: simpler to bolt on, but it reads every preview twice and doubles iCloud preview traffic. Rejected.
- C. A Core ML model now (e.g. MobileCLIP) for clutter: richer, but that is M3's job, and Vision's built-ins cover M2's categories. Rejected for M2.

## Design (decided)
- **Cache:**
  - New GRDB migration `v3` with table `quality`, keyed by assetID: modificationDate, revision, the signal values, and createdAt.
  - A row counts only if modificationDate and revision match the current algorithm revision.
  - Photos with a cached feature print but no current quality row re-read their preview once. The first analysis after this update is therefore slower; the user has been told.
- **Pipeline:** unchanged phases. Fingerprinting also yields quality signals. Unavailable photos remain counted as unavailable.
- **Suggestions:**
  - `Suggestion` gains a kind: duplicate (exact or near) or clutter (screenshot, blurry, dark, accidental, utility, lowQuality).
  - The keeper becomes optional: clutter has none.
  - `deleteTicked`'s keeper-exists check applies only to duplicates. Its other live re-checks (favourite, newly in an album, vanished) apply to all.
  - The viewer shows a single pane for clutter. Tiles show no keeper inset for clutter.
- **Group ordering:** groups are sorted by the newest/oldest date of their own photos, so clutter (no keeper) sorts properly too.
- **Thresholds:** named constants in one place, with starting values chosen by the builder from Apple's documentation and fixture images, then calibrated on the real library using the viewer's score line.
- **Safety unchanged:** nothing is deleted without Delete + the system dialog; the Kept list hides clutter the same way as duplicates.

## Constraints
macOS 15+, Swift 6 strict concurrency, everything on-device, M1 with 8 GB RAM (keep per-photo memory small; previews are ≤512 px), existing test style (XCTest with `FakePhotoLibrary` and fixture images).

## Left to the builder
- Exact sharpness method (e.g. variance of Laplacian on the grayscale preview) and its normalisation.
- The eye-openness measure from landmarks.
- Starting threshold values.
- Exact quality-score weighting for the keeper.
- Filter control styling.
- How fixtures test face and eye logic: pure rule logic is tested with synthetic signal values; Vision extraction is tested for "runs and returns sane values" on fixture images.

## Builder-check answers (Claude's calls, for the user to check)
1. **Clutter and duplicate groups:**
   - Clutter rules run after grouping and keeper choice.
   - A duplicate group's keeper is never suggested as clutter. Since the keeper is now the best copy by quality, a group of all-bad copies keeps its best one; the user can still use Delete both.
   - Non-keeper members get duplicate suggestions; clutter never adds a second suggestion for them.
2. **"Clearly downscaled" test:** resolution beats quality only when the two copies are the same shot (near-duplicate distance ≤ 0.20 and hamming ≤ 6, the existing auto-tick bounds, or an exact group) **and** one has at least 1.5× the pixels. Otherwise quality decides.
3. **Keeper order:** a strict priority chain with margins, so noise never flips a keeper:
   - favourite;
   - downscale rule (2);
   - fewer faces with eyes closed;
   - face capture quality, by more than 0.1 (only when both have faces);
   - sharpness, sharper by ×1.3 or more;
   - exposure, by a clearly smaller near-black or blown-out fraction;
   - aesthetics overall score, by more than 0.15;
   - today's rule (pixels → file size → date → id).

   A member's reason names the first step that decided it. The exact margins are starting values, to calibrate later.
4. **Cache failures:**
   - A row is written whenever the Vision pass ran. A signal that wasn't produced is stored as null, and no faces means faceCount 0.
   - If the pass throws, no row is written and the photo retries next run (same as feature prints today).
   - `revision` is Halcyon's own algorithm version. OS Vision updates don't invalidate rows.
5. **One primary clutter kind per photo:** precedence dark > accidental > very blurry > screenshot > utility > blurry > low quality. The filter and counts use the primary kind. The reason may add one secondary note, e.g. "Screenshot · blurry".
6. **Delete safety:** no extra confirmation for ticked clutter. The tab shows what will go, and Delete still needs the system dialog.
7. **Clutter in the UI:** each clutter suggestion is its own one-photo group. The viewer shows one pane with the score line. B/S are disabled for clutter (no other copy). Kept and navigation work unchanged.
8. **First run after the update:** re-reading previews follows the existing "Download previews" setting. iCloud-only photos are downloaded again only if that setting is on, with the same 20 s timeout, and otherwise get no quality signals (keeper falls back to today's rule; no clutter suggestion).
