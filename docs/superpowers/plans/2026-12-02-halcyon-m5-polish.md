# Halcyon M5 Polish Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:**
- Read the library off the shared thread pool, with progress.
- Record phase timings.
- Make the image model swappable without mixing learning data.
- Polish the animations.

**Architecture:**
- LibraryKit gains a `.readingLibrary` phase and a queue-backed asset listing.
- Both pipelines return `timings`.
- AnalysisKit gains `EmbedderManifest`, `CoreMLImageEmbedder` and `ModelCatalog`.
- PreferenceKit derives the feature version from the embedder ID, and the version is threaded through PreferenceService, CleanUpModel, TrainModel and AnalysisPipeline.
- SwiftUI-only animation changes.

**Tech Stack:** Swift 6, SwiftUI, PhotoKit, Core ML, GRDB, XCTest.

**Spec:** `docs/superpowers/specs/2026-12-02-halcyon-m5-polish-design.md`

## Global Constraints
- **MobileCLIP feature version stays 1.** Its identifier stays `mobileclip-s2-image@3e0a7bf`.
- **Other models' feature version:** 1000 + (FNV-1a 32-bit of identifier UTF-8) % 1_000_000_000.
- **Models folder:** `Application Support/Halcyon/Models/<folder>/manifest.json` plus the compiled `.mlmodelc` named by `model`.
- **UserDefaults key:** `imageModelID`.
- **No network code;** Reduce Motion respected; animations ≤ 0.25 s.
- **Tests:** `cd Packages/HalcyonCore && swift test`. **App build:** `xcodebuild -project Halcyon.xcodeproj -scheme Halcyon -configuration Debug build`.

## Review Focus
1. **Malformed `manifest.json`**
   - Cases: missing fields, dimension ≤ 0, or a model folder that doesn't exist.
   - The catalog skips it, and the app still launches with MobileCLIP.
2. **The saved `imageModelID` names a model that was deleted:** fall back to MobileCLIP.
3. **Labels recorded under model X while model Y is active:** ignored by training and habits, never crashing.
4. **Cancelling Analyse during "Reading library…":** stops promptly, with no stuck state.
5. **Diagnostics export after only one of the photo or video analyses:** `timings.txt` lists only what ran.

---

### Task 1: Reading-library phase and timings

**Files:**
- Modify:
  - `Sources/LibraryKit/PhotoKitLibrary.swift`
  - `Sources/CleanUpFeature/AnalysisPipeline.swift`
  - `Sources/VideoKit/VideoPipeline.swift`
- Create: `Sources/LibraryKit/PhaseTiming.swift`
- Tests:
  - `Tests/CleanUpFeatureTests/AnalysisPipelineTests.swift`
  - `Tests/VideoKitTests/VideoPipelineTests.swift`

**Interfaces:**
- Produces:
  - `public struct PhaseTiming: Sendable, Equatable { public let name: String; public let seconds: Double }`
  - `AnalysisProgress.Phase.readingLibrary`
  - `VideoProgress.Phase.readingLibrary`
  - `AnalysisResult.timings: [PhaseTiming]`, with names `reading`, `fingerprinting`, `checksumming`, `grouping`
  - `VideoAnalysisResult.timings: [PhaseTiming]`, with names `reading`, `poster`, `sampling`, `grouping`

- [ ] Test `test_run_reportsReadingLibraryFirst_andTimings` (photos):
  - the first progress phase is `.readingLibrary`;
  - `result.timings.map(\.name) == ["reading","fingerprinting","checksumming","grouping"]`;
  - all seconds are ≥ 0.
- [ ] Test `test_videoRun_reportsReadingLibraryFirst_andTimings`: the same for videos, with its four names.
- [ ] Run both and see them fail. Implement, then run them and see them pass.
- [ ] In `PhotoKitLibrary.assets(in:)` and `assets(withIDs:)`:
  - run the listing on a private serial `DispatchQueue(label: "halcyon.library", qos: .userInitiated)` via `withCheckedThrowingContinuation` inside `withTaskCancellationHandler`;
  - a cancellation flag is checked every 500 assets, which throws `CancellationError`.
  - (This can't be unit tested because it's PhotoKit; it's verified by the build and review.)
- [ ] UI phase labels: `App/CleanUp/CleanUpView.swift` and `App/Videos/VideosView.swift` map `.readingLibrary` to "Reading library…".
- [ ] Full `swift test` and the app build pass, then commit.

### Task 2: Per-model feature version

**Files:**
- Modify:
  - `Sources/PreferenceKit/PreferenceFeatures.swift`
  - `Sources/PreferenceKit/PreferenceModels.swift`
  - `Sources/CleanUpFeature/PreferenceService.swift`
  - `Sources/CleanUpFeature/CleanUpModel.swift`
  - `Sources/CleanUpFeature/AnalysisPipeline.swift`
  - `Sources/TrainFeature/TrainModel.swift`
  - `App/HalcyonApp.swift`
- Tests:
  - `Tests/PreferenceKitTests/*`
  - `Tests/CleanUpFeatureTests/PreferenceServiceTests.swift`
  - `Tests/TrainFeatureTests/TrainModelTests.swift`

**Interfaces:**
- Produces:
  - `PreferenceFeatures.version(forEmbedder id: String?) -> Int`, with `PreferenceFeatures.mobileCLIPID = "mobileclip-s2-image@3e0a7bf"` mapping to 1;
  - `PreferenceTrainer.snapshot(..., featureVersion: Int = 1)`;
  - `PreferenceService(cache:debounce:featureVersion: Int = 1)`;
  - `AnalysisPipeline(..., featureVersion: Int = 1)`;
  - `CleanUpModel(..., featureVersion: Int = 1)`;
  - `TrainModel` derives its version from its `embedderID`.
- The old `PreferenceFeatures.version` constant is removed; callers use the parameter.

- [ ] Test `test_version_mobileCLIPIsOne_othersStableAndDistinct`:
  - the MobileCLIP ID gives 1;
  - `"other@1"` gives the same value on two calls, ≥ 1000 and ≠ 1;
  - `"a"` ≠ `"b"`.
- [ ] Test `test_trainer_ignoresSamplesOfOtherVersion`: samples written with version 1 aren't used when training with `featureVersion: 2000`.
- [ ] Test `test_trainModel_recordsActiveModelVersion`: a `TrainModel` with embedder `"fake-embedder@1"` writes label snapshots with `version(forEmbedder: "fake-embedder@1")`.
- [ ] Run them and see them fail. Implement, run them and see them pass, run the full suite, then commit.

### Task 3: Manifest embedder and model catalog

**Files:**
- Create:
  - `Sources/AnalysisKit/EmbedderManifest.swift`
  - `Sources/AnalysisKit/CoreMLImageEmbedder.swift`
  - `Sources/AnalysisKit/ModelCatalog.swift`
- Modify:
  - `App/HalcyonApp.swift`
  - `App/Settings/SettingsView.swift`
- Test: `Tests/AnalysisKitTests/ModelCatalogTests.swift`

**Interfaces:**
- Produces:
  - `struct EmbedderManifest: Codable, Sendable, Equatable { identifier, displayName, model, input, output: String; dimension: Int }`
  - `struct ModelEntry: Sendable, Equatable, Identifiable { id: String; displayName: String; modelURL: URL; manifest: EmbedderManifest? }`. A nil manifest means the bundled MobileCLIP.
  - `enum ModelCatalog`:
    - `static func discover(userFolder: URL, bundled: ModelEntry?) -> (entries: [ModelEntry], problems: [String])`
    - `static func select(_ id: String?, in entries: [ModelEntry]) -> ModelEntry?`
  - `final class CoreMLImageEmbedder: ImageEmbedder`, with `init(manifest:modelURL:) throws`. It loads lazily as MobileCLIPEmbedder does.

- [ ] **Discovery tests,** using temporary folders and fake `.mlmodelc` directories:
  - `test_discover_validManifest_listedAfterBundled`
  - `test_discover_skipsMalformedJSON_missingModel_badDimension_withProblems`
  - `test_discover_duplicateIdentifier_keepsFirst`
- [ ] **Selection test** `test_select_unknownID_fallsBackToFirst`.
- [ ] Run them and see them fail. Implement, run them and see them pass.
- [ ] **App wiring.** `HalcyonApp.loadEmbedder`:
  - builds the catalog (the bundled MobileCLIP entry plus the user folder, which it creates if missing);
  - selects by `UserDefaults imageModelID`;
  - builds `MobileCLIPEmbedder` for the bundled entry, else `CoreMLImageEmbedder`;
  - on failure falls back to MobileCLIP;
  - passes `PreferenceFeatures.version(forEmbedder:)` into PreferenceService, AnalysisPipeline and CleanUpModel.
- [ ] **Settings: an "Image model" section,** with the picker, Open Models Folder, and the note from spec goal 3.
- [ ] Full suite and the app build pass, then commit.

### Task 4: Animations

**Files:**
- Modify:
  - `App/CleanUp/CleanUpView.swift`
  - `App/Videos/VideosView.swift`
  - `App/Train/TrainView.swift`
  - `App/Videos/LargestVideosView.swift`

- [ ] **Clean Up and Videos:**
  - header counts and sizes use `.contentTransition(.numericText())` with `.animation(.snappy(duration: 0.25), value:)`;
  - the progress `ProgressView` value animates;
  - the phase label uses `.contentTransition(.opacity)`;
  - the results container uses `.transition(.opacity)` on the state change.
- [ ] **Train:** the card container is `.id(card id)` with `.transition(.scale(0.96).combined(with: .opacity))`.
- [ ] **Reduce Motion:** `@Environment(\.accessibilityReduceMotion)`; when it is on, animations are nil and transitions are `.opacity`.
- [ ] App build passes; commit.

### Task 5: Diagnostics timings

**Files:**
- Modify:
  - `Sources/CleanUpFeature/CleanUpModel.swift`
  - `Sources/VideoCleanUpFeature/VideoCleanUpModel.swift`
  - `App/Settings/DiagnosticsExport.swift`
- Create: `Sources/LibraryKit/PhaseTiming.swift` (extend).

**Interfaces:**
- Produces:
  - `CleanUpModel.lastTimings: [PhaseTiming]` and `VideoCleanUpModel.lastTimings`;
  - `PhaseTiming.report(photos: [PhaseTiming], videos: [PhaseTiming]) -> String`.

- [ ] Test `test_report_listsOnlySectionsThatRan`:
  - `report(photos: [("reading", 1.234)], videos: [])` equals `"Photos\n  reading 1.23 s\n"`;
  - both sections empty gives `""`.
- [ ] Test `test_cleanUpModel_keepsLastTimings` after a run.
- [ ] Run them and see them fail. Implement, run them and see them pass.
- [ ] Export writes `timings.txt` when the report isn't empty.
- [ ] Full suite and app build pass, then commit.
