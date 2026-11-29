# Halcyon: AI Photo Cleanup for macOS (Design)

*App name: **Halcyon** (chosen by the user). After approval this file is copied to `~/claude/Halcyon/docs/superpowers/specs/2026-11-30-halcyon-design.md`, committed, and turned into an implementation plan.*

## Context / why
The user's Apple Photos / iCloud library has two problems that matter **equally**: storage pressure and clutter that makes good photos hard to enjoy. They want a polished, native, fully local macOS app that finds photos and videos they'd throw away, explains why, learns their taste, and deletes safely. This is meant as a real personal app, not a script, and it should be able to take more capable local models over time.

Environment: Apple M1 with 8 GB RAM, Swift 6.3, **Xcode 27.2 now installed and selected**. `~/claude` is empty (greenfield). **Optimize Mac Storage is ON**: most originals live only in iCloud.

## Goals
- **Clean Up mode:** the user picks a range (date range, sortable by date) and presses **Analyse**. The app returns one list of throwaway suggestions. All items start ticked; the user unticks keepers and presses **Delete** once.
- **Train mode:** swipe or arrow keys, as much or as little as the user likes. Mostly single photos (keep/throw), with occasional "which of these two?" pair cards. Training improves later analyses.
- Detects exact duplicates; resized, compressed or edited near-duplicates; bursts and same-scene groups; blurry or accidental shots; screenshots and clutter; duplicate, redundant and accidental videos.
- Every suggestion has a short human-readable reason. Shows recoverable storage.
- Handles libraries of tens of thousands of items; re-running a range is fast (cached).

## Non-goals (v1)
- Organising or tagging, album creation, editing photos, iPhone/iPad app, cloud sync of the app's own data, App Store distribution.

## Anti-goals (failure even if it "works")
- Deleting anything without the user pressing Delete **and** confirming the macOS system dialog.
- Suggesting every copy of a moment: in a group, the best shot is always kept by default.
- Treating "blurry / old / similar" as automatically deletable. Quality, similarity, semantics and personal preference are **separate scores** and are shown separately.
- Sending any photo, embedding or metadata off the machine.
- Making the Mac unusable during analysis, or downloading the whole iCloud library.

## Approaches considered
- **A. All-native Swift + Apple Vision + Core ML (CHOSEN).** SwiftUI app; Vision for feature prints, aesthetics, faces and blur; MobileCLIP converted to Core ML on the Neural Engine for semantics; a small on-device preference model. Fastest, most private, best on an M1 with 8 GB, one self-contained app. Upgrades go through a model plug-in protocol.
- B. Swift UI + bundled Python/PyTorch helper. Maximum model flexibility, but heavy, memory-hungry and messy to install. Rejected.
- C. Swift + MLX Swift. Newer open models, but GPU-only on M1, so slower and hotter for bulk scans. Rejected for v1; it could later be one implementation of the plug-in protocol.

## Decided by the user
- Both storage and clutter are first-class priorities.
- Range-based on-demand Analyse → pre-ticked list → untick keepers → single Delete.
- Train mode by swiping or arrows, unlimited; singles plus pair cards.
- Approach A.

## Design

### Architecture (Swift Package modules inside one Xcode app target)
- **LibraryKit:** PhotoKit wrapper. Authorization, fetch by date range, thumbnails via `PHCachingImageManager` (~512 px, `isNetworkAccessAllowed = false` for the bulk pass), on-demand original download (network allowed) only when a decision needs it, resource sizes, deletion through `PHAssetChangeRequest.deleteAssets` (system confirm, then Recently Deleted for 30 days).
- **AnalysisKit:** a pipeline of independent *analyzers*, each producing typed signals per asset:
  - Metadata: media subtypes (screenshot, screen recording, burst, live), favorite, hidden, in-album, dates, location, size.
  - Exact duplicate: cheap candidates by (pixel size, file size, capture date), then a checksum of the original, downloaded on demand.
  - Near-duplicate: 64-bit perceptual hash (dHash) prefilter, then Vision `VNGenerateImageFeaturePrintRequest` distance.
  - Scene grouping: time window plus feature-print clustering.
  - Quality: `VNCalculateImageAestheticsScoresRequest` (overall score and the `isUtility` flag), Laplacian-variance blur, `VNDetectFaceCaptureQualityRequest`, exposure.
  - Semantics: a `VisualEmbedder` protocol, implemented by MobileCLIP-S (Core ML), producing an embedding plus zero-shot tags (receipt, whiteboard, document, meme, parking spot…).
  - Video: duration, size, keyframes via `AVAssetImageGenerator` → feature prints (duplicates and redundancy), very short or dark "pocket" clips.
- **Recommender:** combines signals into a throwaway probability plus reasons. It keeps the four axes separate (quality, similarity, semantics, preference) and explains using the top contributing factors. Rules guarantee: keep the best of each group; **never suggest favorites**; flag rather than suggest items in user albums.
- **PreferenceKit:** logistic-regression (later a small MLP) model over [CLIP embedding, quality features, metadata], trained on single-photo labels. A Bradley-Terry pairwise model on the same features, trained on pair cards, ranks "best shot" within groups. Training uses active learning (shows the most uncertain photos) and retrains in seconds on device. **Unticking an item in Clean Up also counts as a "keep" label.**
- **Store:** SQLite via GRDB in Application Support. Per-asset cached features keyed by `localIdentifier` + `modificationDate`, labels, model versions, analysis runs. Embeddings are stored as blobs.
- **UI (SwiftUI, macOS 15+):** sidebar (Clean Up, Train, History, Settings), a large thumbnail grid with group stacks and tick boxes, a reason caption, a recoverable-storage header, a detail pane with side-by-side comparison, and a swipe card stack (trackpad swipe and ←/→ keys). Progress shows during analysis, with pause and cancel.

### Performance
Bounded concurrency (an actor-based pipeline with about 4 workers), the Neural Engine for Core ML, analysis on local thumbnails only, originals downloaded only for exact-duplicate confirmation and best-shot tie-breaks, an incremental cache, and analysis resumable after quitting.

### Storage estimate
Sum of `PHAssetResource` original sizes for ticked items (obtained via KVC `fileSize`; this is unofficial, so the number is labelled "estimate").

## Milestones
0. **Setup:** user installs Xcode; create the project, Photos entitlement, sandbox; browse the library by date in a grid.
1. **Duplicates end-to-end:** analysis pipeline + cache + exact/near duplicates + Clean Up list + Delete. *First useful version.*
2. **Clutter and quality:** screenshots, blur, aesthetics/utility, accidental shots, reasons, storage estimate.
3. **Semantics and learning:** MobileCLIP Core ML, Train mode (singles + pairs), preference models, feedback from Clean Up.
4. **Videos:** duplicate, redundant and accidental clips.
5. **Polish:** animations, performance on the full library, model plug-in for future upgrades.

## Verification
- Unit tests (TDD) for hashing, grouping, recommender rules (favorites never suggested, the best in a group always kept), and the preference model on fixture images and synthetic features.
- Manual end-to-end per milestone on the real library in **read-only** mode. Delete is tested on a handful of deliberately added test photos, confirming the system dialog and that items appear in Recently Deleted.
- Performance check: analyse a one-year range and record time and memory in Instruments.

## Left to the builder
Exact thresholds (tuned against labelled data from Train mode), visual styling details, choice of MobileCLIP variant, GRDB schema details.

## Calls I made (please check)
- Videos appear in the same Clean Up list.
- Favorites are never suggested; items in albums are flagged only.
- macOS 15+ minimum (needed for the aesthetics API).
- Personal signing (free or paid Apple ID); no App Store.
- Recommended skills used during the build: brainstorming → writing-plans → test-driven-development + subagent-driven-development → systematic-debugging → verification-before-completion → requesting-code-review. Later: a project skill for Photos safety rules, made with skill-creator.
