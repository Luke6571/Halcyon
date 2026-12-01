# Halcyon M4: Videos (design)

## Intent and why
Videos take the most space in the user's library. The user wants five kinds gone:
- huge ones;
- accidental ones;
- several takes of the same thing;
- screen recordings;
- long boring clips.

Most originals live only in iCloud (Optimize Mac Storage is on), so how much Halcyon downloads matters.

## Decided by the user
- **Approach B: a separate Videos mode.** It gets its own sidebar item, date range, Analyse and results, rather than mixing videos into Clean Up.
- **Downloads (option B).**
  - Analysis looks inside a video only through a **small low-quality copy** from Photos, and only for **candidate** videos.
  - This follows the existing "Download previews" setting.
  - Originals are never downloaded for analysis.
- **Opening a video** from the results plays a **good-quality version**, streamed through Photos, on the user's click only. Several takes play side by side.
- **Huge videos (option A):** a separate **Largest videos** list sorted by size. Halcyon never suggests a video just for being big; other suggestions show their size.
- **Starting placement**, proposed by Claude, not objected to:
  - **Ticked (To Delete):** exact duplicate videos; accidental clips.
  - **Maybe:** screen recordings, the weaker takes of the same moment (the best take is kept), long boring clips.
- **Unchanged safety rules:**
  - favourites are never suggested;
  - album videos are never ticked automatically;
  - deleting needs Delete plus the macOS dialog (Recently Deleted keeps them 30 days);
  - a live re-check runs before deleting.

## Goals
1. **Sidebar item "Videos"** with a date range, sort, Analyse/Cancel, progress, and tabs To Delete · Maybe · Kept, plus a **Largest** segment.
   - It has its own filters: All · Duplicates · Accidental · Takes · Screen recordings · Long & boring.
   - It has a header with the recoverable size and a Delete button.
   - Grid tiles show the poster frame, a duration badge, the size and a kind badge.
   - Keyboard: ←→↑↓, D/M/K, Space opens the viewer, as in Clean Up.
2. **Video viewer:**
   - plays the good-quality version (AVPlayer) with a loading spinner;
   - takes appear side by side ("Keeping" on the right), with B (delete both) and S (swap) as in photos;
   - a score line shows length, size, frames checked, darkness, sharpness, "change", and the reason.
3. **Largest videos:**
   - every video in the range, largest first, showing poster, size, length and date;
   - tick boxes and a Delete button, through the same safety path;
   - no suggestions.
4. **Detection:**
   - **Exact duplicate:**
     - Same file size, the same duration within ±0.05 s, and identical poster-frame dHash (distance 0).
     - The best copy is kept (favourite → in an album → earliest).
     - Ticked: "Exact duplicate of a video you're keeping".
   - **Accidental:**
     - Duration ≤ 3 s, and at least 60% of the sampled frames are dark (the photo dark rule), very blurry, or MobileCLIP black/plain-surface.
     - No faces in any frame.
     - Ticked: "Looks like an accidental recording".
   - **Screen recording:** Photos' screen-recording flag. Maybe: "Screen recording".
   - **Takes of the same thing:**
     - Videos taken within 10 minutes of each other, whose frame sequences match (mean best-match feature-print distance ≤ 0.35), form a group.
     - The best take is kept: favourite → most frames with faces and eyes open → sharper (median) → fewer dark frames → longer → earliest.
     - The others go to Maybe: "Another take of a video you're keeping".
   - **Long boring:**
     - Duration ≥ 60 s, and either low change (mean consecutive-frame feature-print distance < 0.15) or ≥ 70% of frames dark or plain surface.
     - Maybe: "Long clip with little happening".
   - **Order (first match wins):** exact duplicate → accidental → screen recording → take → long boring.
5. **Candidates:**
   - Frames are sampled only for videos that are ≤ 3 s, ≥ 60 s, or have another video within 10 minutes (takes).
   - Every other video gets only its poster frame (fingerprint, dHash, quality), with no download.
   - Sampling: 8 frames evenly spread (6 for clips under 3 s), each 512 px on the long side, via AVAssetImageGenerator on the low-quality AVAsset (`PHVideoRequestOptions.deliveryMode = .fastFormat`).
   - Each video gets a 60 s timeout. A video whose low-quality copy can't be fetched (offline, setting off, timeout) is analysed from its poster frame only and counted as "not checked inside" in the header.
6. **Cache:**
   - A new table `videoAnalysis` holds, per video: modificationDate, revision, duration, size, poster dHash and feature print, frame count, aggregated signals, and per-frame feature prints (for takes).
   - Re-analysing is fast, as with photos.

## Non-goals (M4)
- Learning from video answers. Labels are recorded with source `videos-*` for later, but no model uses them yet.
- Semantic categories for whole videos beyond black and plain surface.
- Trimming videos.
- Live Photos (their videos belong to photos).
- Mixing videos into Clean Up.

## Anti-goals
- Downloading originals for analysis, or downloading anything without the setting.
- Bulk-downloading high-quality videos (only on the user's click, one at a time).
- Suggesting a video because it is big.
- Ticking favourites or album videos.
- Freezing the app:
  - AVFoundation frame extraction and Vision run off the cooperative pool, on a worker queue as VisionWorker does;
  - GRDB stays async;
  - memory is bounded (at most 2 videos sampled at once).

## Approaches
- **B. A separate Videos mode (chosen by the user):** own model and screens, reusing the shared building blocks (Suggestion, SegmentBar, the deletion safety checks, VisionWorker, MobileCLIP, cache).
- A. Videos inside Clean Up. Rejected by the user.
- C. Poster-frame only. Misses boring and accidental clips; doesn't meet the goals.

## Constraints
macOS 15+, Swift 6 strict concurrency, all on the device, M1 8 GB, existing test style (FakePhotoLibrary gets video support, fixtures can be generated with AVAssetWriter in tests).

## Left to the builder
- Exact sampling and aggregation maths.
- The "change" metric details.
- The player UI details.
- Module layout (e.g. `VideoKit` for extraction, `VideoCleanUpFeature` for the model).
- How much of CleanUpModel's review logic is shared via a helper rather than duplicated.

## Builder-check answers (Claude's calls)
1. **Exact duplicates are ticked only with strong evidence.** A pair qualifies only if:
   - both sizes are known and equal;
   - the duration is equal within ±0.05 s;
   - the pixel dimensions are the same;
   - the creation date is the same within ±1 s;
   - the poster dHash distance is 0 and the poster feature-print distance is ≤ 0.05.

   Such a pair is within 10 minutes, so both videos are frame-sampled. The pair is **ticked** only if every pair of sampled frames also matches (distance ≤ 0.05). If either video couldn't be sampled, it goes to **Maybe** ("Looks like an exact duplicate (not checked inside)").
2. **Unknown size:**
   - a video with nil `fileSize` is never treated as an exact duplicate;
   - it sorts last in Largest, showing "size unknown";
   - it counts as 0 in the recoverable estimate.

   Sizes describe the current (possibly edited) version, as they do for photos.
3. **New library methods:**
   - `AssetInfo` gains `duration: TimeInterval?` and `isScreenRecording: Bool` (from `mediaSubtypes.videoScreenRecording`).
   - Poster frames reuse `thumbnail`/`sharpPreview`, which work for video assets.
   - New `PhotoLibrary` requirements, with defaults so photo-only fakes still compile:
     - `lowQualityVideo(for:allowNetwork:timeout:) async throws -> AVAsset?` (nil means unavailable; it throws only on cancellation);
     - `playerItem(for:) async throws -> AVPlayerItem` (high quality, network allowed).
   - `FakePhotoLibrary` gains video fixtures (AVAssetWriter-made files).
4. **The viewer always streams on click,** whatever the "Download previews" setting, because the user asked to see a good version. The setting governs only automatic downloads during Analyse.
5. **Frames use the existing checks unchanged:** `QualityAnalyzer` signals, the photo dark rule, `veryBlurrySharpness`, and MobileCLIP's `black` and `plainSurface` probabilities (when the semantic classifier exists, ≥ 0.50). All video thresholds are named constants in `VideoThresholds`, calibrated later with the user's videos.
6. **Tabs mean the same as in Clean Up.**
   - **Kept** holds only videos the user keeps.
   - Unmatched videos appear only in Largest.
   - Favourites are never suggested.
   - Album videos are suggested but never ticked; the reason gains " · in an album".
7. **Storage:**
   - The cache is a new migration `v6` (`videoAnalysis`), invalidated by modificationDate or revision.
   - Labels go into the existing `labels` table without snapshots (sources `videos-untick`, `videos-keepall`, `videos-delete`, `videos-swap`).
   - The Kept list is shared (by asset ID).
   - Clean Up already fetches only images, so the two modes never show the same asset.
8. **Calibration** is added to the existing reminder. After M4 the user's diagnostics export (extended to videos, with the same columns plus duration, frames checked and change) is used to tune the photo categories and the video thresholds together.

## Tuning after first use (2026-12-01)

- Faster: 4 frames per clip at 256 px (was 8/6 at 512), timeout 15 s (was 60), 3 concurrent samples (was 2). `VideoSignals.revision` is 3, so old cache entries are recomputed.
- Take candidacy gate: a video that is a candidate only through a time neighbour is sampled only if a neighbour within `takesWindow` has a poster at feature-print distance <= 0.5 or dHash distance <= 12. Posters are computed first for every video.
- Looser: accidental <= 5 s, long >= 30 s, boring change 0.22, boring bad-frame ratio 0.6, takes window 900 s, take match distance 0.42.
- New Maybe-only poster rules (no sampling needed): `veryShort` (<= 5 s), `poorPoster` (dark or very blurry poster), `likelyTake` (unsampled videos within the window whose posters are <= 0.3 apart; best by poster sharpness is kept). Order: duplicate, accidental, screen recording, take, long boring, likely take, very short, poor poster. Nothing new is ever ticked; favourites are never suggested; album videos are never ticked.
- Filters: likely take joins Takes; very short and poor poster join Accidental, now titled "Short & accidental".
