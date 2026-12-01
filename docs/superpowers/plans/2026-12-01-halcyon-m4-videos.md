# M4 Videos Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A separate Videos mode that finds exact duplicate videos, accidental clips, screen recordings, several takes of the same moment and long boring clips, plus a Largest videos list. Analysis uses only poster frames and small low-quality copies; the viewer plays good quality on click.

**Architecture:**
- **LibraryKit** gains video metadata and two video requests.
- **New `VideoKit` target:**
  - a `FrameSampler`, AVAssetImageGenerator on a worker queue;
  - `VideoSignals` aggregation over per-frame `QualitySignals`, feature prints and MobileCLIP;
  - pure `VideoRecommender` rules;
  - a `VideoPipeline` actor with the cache.
- **New `VideoCleanUpFeature`:** a `@MainActor @Observable VideoCleanUpModel` that reuses `Suggestion`, the Kept list and the deletion safety checks.
- **App:** a Videos sidebar screen, an AVPlayer viewer and a Largest list.

**Tech Stack:** Swift 6, AVFoundation, Vision, Core ML, GRDB 7, XCTest, XcodeGen.

**Spec:** `docs/superpowers/specs/2026-12-01-halcyon-m4-videos-design.md`. The "Builder-check answers" are binding.

## Global Constraints
- **Platform and code style:**
  - macOS 15+, Swift 6 strict concurrency.
  - Always write plain `Suggestion`.
  - AVFoundation frame extraction, Vision and Core ML never run on Swift's cooperative pool. Use an OperationQueue worker, like `VisionWorker`, or `VisionWorker` itself.
  - GRDB in async code uses `await dbQueue.read`/`write`.
- **Downloads:**
  - Analysis only: `PHVideoRequestOptions.deliveryMode = .fastFormat`, `isNetworkAccessAllowed = allowNetwork` (the "Download previews" setting), 60 s timeout per video.
  - Originals are never downloaded.
  - The viewer streams `.highQualityFormat` with network always allowed, on click only.
- **Candidates:** a video gets frames sampled only if `duration ≤ 3`, `duration ≥ 60`, or another video in the range was created within 600 s of it. Sample 8 frames evenly spaced (6 if duration < 3 s), 512 px on the long side. At most 2 videos are sampled at once.
- **`VideoThresholds`:**

  | Name | Value |
  |---|---|
  | `accidentalMaxDuration` | 3 |
  | `accidentalBadFrameRatio` | 0.6 |
  | `takesWindow` | 600 |
  | `takeMatchDistance` | 0.35 |
  | `longMinDuration` | 60 |
  | `boringChange` | 0.15 |
  | `boringBadFrameRatio` | 0.7 |
  | `duplicateDurationTolerance` | 0.05 |
  | `duplicateDateTolerance` | 1 |
  | `duplicatePrintDistance` | 0.05 |
  | `framesLong` | 8 |
  | `framesShort` | 6 |
  | `timeout` | 60 |
  | `maxConcurrentSampling` | 2 |

- **Bad frame:**
  - the photo dark rule (`QualityThresholds` dark values);
  - OR `sharpness < QualityThresholds.veryBlurrySharpness`;
  - OR, when a semantic classifier exists, black or plainSurface probability ≥ 0.50.
- **Change** = mean feature-print distance between consecutive sampled frames.
- **Rules (first match wins; favourites are never suggested; album videos are never ticked and get " · in an album"):**
  1. **Exact duplicate:**
     - Conditions: both sizes known and equal, |Δduration| ≤ 0.05, same pixel dimensions, |Δcreation| ≤ 1 s, poster dHash distance 0, and poster print distance ≤ 0.05.
     - Ticked "Exact duplicate of a video you're keeping" only if both were sampled and every sampled frame pair has distance ≤ 0.05.
     - Otherwise Maybe "Looks like an exact duplicate (not checked inside)".
     - Keeper: favourite → in album → earliest creation → id.
  2. **Accidental:** duration ≤ 3, sampled, bad-frame ratio ≥ 0.6, and no faces in any frame. Ticked "Looks like an accidental recording".
  3. **Screen recording:** Maybe "Screen recording".
  4. **Take:**
     - Sampled videos created within 600 s whose sequence distance ≤ 0.35 are grouped (union-find).
     - Sequence distance = the mean, over the frames of A, of the minimum print distance to any frame of B, taken symmetrically as the max of A→B and B→A.
     - Keeper: favourite → more frames with faces and no closed eyes → higher median sharpness → fewer bad frames → longer → earlier → id.
     - Others: Maybe "Another take of a video you're keeping".
  5. **Long boring:** duration ≥ 60, sampled, and (change < 0.15 or bad-frame ratio ≥ 0.7). Maybe "Long clip with little happening".
- **Suggestion kinds:** new `SuggestionKind` cases are added via a new enum `VideoKind` (`exactDuplicate`, `accidental`, `screenRecording`, `take`, `longBoring`) as `.video(VideoKind)`. Photo code treats `.video` like any other kind it doesn't show.
- **Labels** go in the existing `labels` table without snapshots, sources `videos-untick`, `videos-keepall`, `videos-delete`, `videos-swap`. The Kept list is shared.
- **Cache:** migration `v6`, table `videoAnalysis`, keyed by assetID, valid only if modificationDate and `VideoSignals.revision` match.
- **App builds** in a scratch folder: `xcodebuild … -derivedDataPath /tmp/halcyon-dd-<task> CODE_SIGNING_ALLOWED=NO build`. Never build unsigned into the default DerivedData. No background processes may be left running.
- **Subagent models:** sonnet (opus for the final review); never fable.

## Review Focus
1. **Offline or setting off:** no candidate can be sampled, so nothing is ticked. A duplicate pair goes to Maybe "(not checked inside)", and there is no crash or hang. Tested in Task 3/4.
2. **Two different takes that start on the same black frame** with equal size and date: never ticked as exact duplicates, because sampled frames differ. Tested in Task 3.
3. **A favourite in a take group** is always the keeper and never suggested. Tested in Task 3.
4. **Cancelling Analyse mid-sampling:** returns promptly, leaves no hanging AVAssetImageGenerator, and keeps the cache consistent. Tested in Task 4.
5. **Deleting:** the live re-check skips videos that are favourites, newly in an album or vanished, and a keeper is never deleted with its copy unless paired via Delete both. Tested in Task 5.

---

### Task 1: LibraryKit video support and fixtures

**Files:**
- Modify: `Sources/LibraryKit/AssetInfo.swift`, `PhotoLibrary.swift`, `PhotoKitLibrary.swift`, `Sources/LibraryKitTesting/FakePhotoLibrary.swift`
- Create: `Sources/TestSupport/VideoFixtures.swift`
- Test: `Tests/LibraryKitTests/FakePhotoLibraryTests.swift`, `Tests/LibraryKitTests/VideoFixturesTests.swift` (add TestSupport to LibraryKitTests deps)

**Interfaces (produces):**
- `AssetInfo` gains `duration: TimeInterval?` (default nil) and `isScreenRecording: Bool` (default false), as trailing init parameters with defaults, so the existing call sites compile.
- `PhotoLibrary` gains:
  - `func lowQualityVideo(for id: String, allowNetwork: Bool, timeout: TimeInterval) async throws -> AVAsset?`, where nil means unavailable and only cancellation throws;
  - `func playerItem(for id: String) async throws -> AVPlayerItem`.

  Both get protocol-extension defaults: nil, and throwing `LibraryError.unavailable` (add the case if missing).
- `PhotoKitLibrary`:
  - fills duration and `mediaSubtypes.contains(.videoScreenRecording)`;
  - `lowQualityVideo` uses `PHImageManager.requestAVAsset` with `.fastFormat`, the network flag and a timeout race (as `sharpPreview` does);
  - `playerItem` uses `requestPlayerItem` with `.highQualityFormat` and network allowed.
- `FakePhotoLibrary`:
  - `init(… videos: [String: URL] = [:])`;
  - `lowQualityVideo` returns `AVURLAsset(url:)` when present and `allowNetwork` or the id is not marked iCloud-only (`iCloudOnlyVideos: Set<String>`);
  - it records `videoRequests[id]`;
  - `playerItem` returns `AVPlayerItem(url:)`.
- `VideoFixtures.make(frames: [CGImage], secondsPerFrame: Double, to url: URL) async throws`, H.264 via AVAssetWriter, plus helpers `solidClip(gray:seconds:)` and `clip(of: [CGImage], seconds:)` returning a temp URL.

- [ ] **Step 1: Write the failing tests:**
  - `test_fixtureClip_hasDurationAndFrames`: a 2 s clip loads with duration ≈ 2 ± 0.1.
  - `test_fake_lowQualityVideo_respectsNetwork`
  - `test_fake_playerItem`
  - `test_assetInfo_defaultsKeepPhotoCallSites`
- [ ] **Step 2:** Run `swift test --filter "LibraryKitTests"`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the full suite and the app build (scratch folder). Expected: 0 failures, BUILD SUCCEEDED.
- [ ] **Step 5:** Commit: `feat(library): video metadata, low-quality and player requests, video fixtures`.

### Task 2: VideoKit sampling and signals, plus cache v6

**Files:**
- Modify: Package.swift (add library and target `VideoKit`, deps AnalysisKit, LibraryKit, HalcyonStore, Recommender; test target `VideoKitTests` with TestSupport and LibraryKitTesting), `Sources/HalcyonStore/Schema.swift` (v6)
- Create:
  - `Sources/VideoKit/FrameSampler.swift`
  - `Sources/VideoKit/VideoSignals.swift`
  - `Sources/VideoKit/VideoAnalyzer.swift`
  - `Sources/HalcyonStore/VideoCache.swift` (an `AnalysisCache` extension)
- Test: `Tests/VideoKitTests/VideoAnalyzerTests.swift`, `Tests/HalcyonStoreTests/VideoCacheTests.swift`

**Interfaces (produces):**
- `FrameSampler.sample(_ asset: AVAsset, count: Int, maxPixel: Int) async throws -> [CGImage]`:
  - runs `AVAssetImageGenerator` on its own OperationQueue via a continuation;
  - is cancellable;
  - returns `[]` when unreadable.
- `public struct VideoFrameSignals: Sendable, Codable { quality: QualitySignals; print: FeaturePrint; blackProbability: Double?; plainProbability: Double? }` (`FeaturePrint` must be Codable or stored as Data).
- `public struct VideoSignals: Sendable, Codable`:
  - `static let revision = 1`;
  - fields: `duration`, `posterDHash: UInt64`, `posterPrint: FeaturePrint`, `frames: [VideoFrameSignals]` (empty when not sampled);
  - `var sampled: Bool`;
  - computed `badFrameRatio`, `change`, `anyFaces`, `goodFaceFrames`, `medianSharpness`.
  - `func sequenceDistance(to other: VideoSignals) -> Float?` (nil if either is unsampled).
- `VideoAnalyzer(worker: VisionWorker, semantic: SemanticClassifier?, embedder present via worker)`, with `func analyse(poster: CGImage, asset: AVAsset?, duration: TimeInterval, sample: Bool) async throws -> VideoSignals`:
  - per frame: `worker.analyse`, plus `worker.embed`, plus a semantic classify for black and plain;
  - the poster: dHash and print.
- **Cache:** `fetchVideoAsync(assetID:modificationDate:) -> VideoSignals?` and `upsertVideoAsync(assetID:modificationDate:_:)` (JSON blob plus revision column).

- [ ] **Step 1: Write the failing tests:**
  - `test_sampler_returnsCountFrames`: a 4 s fixture → 8 frames of ≤ 512 px.
  - `test_sampler_unreadable_empty`
  - `test_signals_blackClip_badFrames`: a solid gray 0.02 clip → badFrameRatio 1.0.
  - `test_signals_staticClip_lowChange_vsChangingClip`: a checkerboard repeated vs alternating fixtures → change(static) < change(changing).
  - `test_sequenceDistance_sameClipNearZero_differentClipLarger`
  - `test_cache_roundTrip_andInvalidation`
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the full suite and the app build. Expected: 0 failures, BUILD SUCCEEDED.
- [ ] **Step 5:** Commit: `feat(video): frame sampling, video signals and cache`.

### Task 3: VideoRecommender rules

**Files:**
- Create: `Sources/VideoKit/VideoRecommender.swift`, `Sources/VideoKit/VideoThresholds.swift`
- Modify: `Sources/Recommender/Suggestion.swift` (`VideoKind`, `case video(VideoKind)`); package and app exhaustive switches
- Test: `Tests/VideoKitTests/VideoRecommenderTests.swift`

**Interfaces (produces):** `public enum VideoRecommender { static func suggestions(for videos: [AssetInfo], signals: (String) -> VideoSignals?) -> (suggestions: [Suggestion], keepers: [String: AssetInfo]) }`, implementing the rules exactly as in Global Constraints.

- [ ] **Step 1: Write the failing tests.** Use synthetic `VideoSignals` (FeaturePrint from fixed vectors):
  - `test_exactDuplicate_tickedOnlyWhenFramesMatch`
  - `test_exactDuplicate_unsampled_isMaybe`
  - `test_sameBlackPoster_differentFrames_notDuplicate`: Review Focus 2.
  - `test_accidental_ticked_notWithFaces_notAlbum`
  - `test_screenRecording_maybe`
  - `test_takes_groupAndKeeperOrder`
  - `test_takes_favouriteAlwaysKeeper`: Review Focus 3.
  - `test_longBoring_lowChangeOrDark`
  - `test_favourite_neverSuggested`
  - `test_order_firstMatchWins`
  - `test_unknownSize_neverDuplicate`
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the full suite and the app build. Expected: 0 failures, BUILD SUCCEEDED.
- [ ] **Step 5:** Commit: `feat(video): video recommender rules`.

### Task 4: VideoPipeline

**Files:**
- Create: `Sources/VideoKit/VideoPipeline.swift`
- Test: `Tests/VideoKitTests/VideoPipelineTests.swift`

**Interfaces (produces):**
- `public actor VideoPipeline`:
  - `init(library:cache:worker:semantic:)`;
  - `func run(range: DateRange, allowNetwork: Bool, onProgress: @Sendable (VideoProgress) -> Void) async throws -> VideoAnalysisResult`.
- `VideoProgress`: phase poster/sampling/grouping, processed and total.
- `VideoAnalysisResult`:
  - `suggestions`, `keepers`;
  - `largest: [AssetInfo]`: all videos, sorted by size descending, nil sizes last;
  - `signals: [String: VideoSignals]`;
  - `notCheckedInside: Int`, `analyzedCount: Int`.
- **Behaviour:**
  - runs are serialized, as in `AnalysisPipeline`;
  - cache first;
  - posters via `library.thumbnail(maxPixel: 512, allowNetwork:)`;
  - candidates sampled with at most 2 at a time via `lowQualityVideo`;
  - a video that can't be fetched counts as not-checked-inside and keeps its poster-only signals (which are cached only if sampling wasn't needed or succeeded, so they're retried next run).

- [ ] **Step 1: Write the failing tests** with `FakePhotoLibrary` videos and fixtures:
  - `test_onlyCandidatesSampled`: a 10 s clip with no neighbours → no `videoRequests`.
  - `test_offline_noTicks_duplicateMaybe`: Review Focus 1.
  - `test_cachedSecondRun_noRequests`
  - `test_cancel_returnsPromptly`: Review Focus 4. A slow fake (gate) is cancelled, and `run` throws `CancellationError` within 2 s.
  - `test_largest_sortedNilLast`
  - `test_accidentalFixture_endToEnd`: a 2 s black clip → ticked accidental.
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the full suite and the app build. Expected: 0 failures, BUILD SUCCEEDED.
- [ ] **Step 5:** Commit: `feat(video): video analysis pipeline`.

### Task 5: VideoCleanUpModel

**Files:**
- Modify: Package.swift (library and target `VideoCleanUpFeature`, deps VideoKit, CleanUpFeature (for shared types if needed), HalcyonStore, LibraryKit, Recommender; test target)
- Create: `Sources/VideoCleanUpFeature/VideoCleanUpModel.swift`
- Test: `Tests/VideoCleanUpFeatureTests/VideoCleanUpModelTests.swift`

**Interfaces (produces):**
- `@MainActor @Observable public final class VideoCleanUpModel` with:
  - `init(library:pipeline:cache:)`;
  - `range`, `sortOrder`, `state` (needsAccess, idle, analysing(VideoProgress), results, deleting), `tab` (ResultsTab), `filter: VideoFilter` (all, duplicates, accidental, takes, screenRecordings, longBoring, with `title`);
  - `showingLargest: Bool`;
  - `toDeleteItems`/`maybeItems`/`keptItems`/`visibleItems`, `count(_:_:)`, `recoverableBytes`;
  - `largest: [AssetInfo]`, `largestTicked: Set<String>`, `toggleLargest(_:)`, `deleteLargestTicked()`;
  - `toggle`, `move(_:to:)`, `keepAll`, `unkeep`, `deleteBoth`, `swapKeeper`, `keeper(for:)`, `signals(for:)`;
  - `analyse()`, `cancelAnalysis()`, `deleteTicked()`;
  - `noticeMessage`, `errorMessage`, `notCheckedInside`.
- **Semantics** mirror `CleanUpModel`, including the live re-check, the keeper-exists check, `pairedForDeletion`, and the shared Kept list. Label sources are as in Global Constraints, with no snapshots. Where `CleanUpModel` logic can be shared without changing its behaviour, extract it into a small helper in CleanUpFeature with its existing tests still green; otherwise duplicate it with tests.

- [ ] **Step 1: Write the failing tests** (mirroring the key `CleanUpModelTests`):
  - `test_deleteTicked_liveRecheck_skipsFavouriteAlbumVanished`: Review Focus 5.
  - `test_keeperNotDeletedWithCopy_unlessDeleteBoth`
  - `test_moveKeys_andLabels`
  - `test_largest_deleteTicked_throughSafety`
  - `test_cancelledDialog_noLabels`
  - `test_filters`
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the full suite and the app build. Expected: 0 failures, BUILD SUCCEEDED.
- [ ] **Step 5:** Commit: `feat(video): video clean-up model`.

### Task 6: App: Videos screen, viewer, Largest and diagnostics

**Files:**
- Create: `App/Videos/VideosView.swift`, `App/Videos/VideoCell.swift`, `App/Videos/VideoViewer.swift`, `App/Videos/LargestVideosView.swift`
- Modify:
  - `App/RootView.swift`: sidebar item "Videos" with `video` symbol, between Clean Up and Library.
  - `App/HalcyonApp.swift`: create the `VideoPipeline` (with the shared worker and semantic classifier) and the `VideoCleanUpModel`.
  - `App/Settings/DiagnosticsExport.swift` and SettingsView: also export the Videos results, with extra columns duration, sampled, framesChecked, change, badFrameRatio and the kind.
  - project.yml: products.

- [ ] **Step 1:** Build VideosView, mirroring CleanUpView:
  - toolbar dates, sort and Analyse;
  - a SegmentBar for tabs and for filters, plus a "Largest" toggle;
  - grid cells with poster, duration badge ("0:03", "12:40"), size and kind badge;
  - D/M/K/arrows/Space keys;
  - a header like "N to delete · X GB recoverable (estimate) · K not checked inside".
- [ ] **Step 2:** Build VideoViewer:
  - `AVPlayer` with `VideoPlayer` (AVKit) and the item from `library.playerItem` (loading spinner, error text "Couldn't load this video from iCloud");
  - side by side for takes and duplicates;
  - keys ←/→ D M K B S Esc;
  - a score line "Length m:ss · Size · Frames checked n · Dark n% · Sharpness x · Change x".
- [ ] **Step 3:** Build LargestVideosView: a list with poster, size, length and date, tick boxes, and "Delete N" with the system dialog via the model.
- [ ] **Step 4:** Run the app build (scratch folder, unsigned) and the full suite. Expected: BUILD SUCCEEDED, 0 failures. The controller then does a signed build into the default DerivedData so the user can open the app.
- [ ] **Step 5:** Commit: `feat(app): Videos screen, player viewer, Largest list and video diagnostics`.
