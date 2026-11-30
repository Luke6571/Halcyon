# Halcyon Hang Fixes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Analysis can never freeze. Fix the reproduced thread-pool starvation deadlock, the stalled-iCloud and cancelled-checksum waits, and the small review-tools issues found in the whole-batch review.

**Architecture:**
- Blocking Vision, dHash and GRDB work moves off Swift's cooperative pool, so pool threads only suspend.
- Analysis runs never overlap.
- Every PhotoKit wait can end, either by a timeout or by a cancel that resumes the continuation itself.

**Tech Stack:** Swift 6, Vision, GRDB 7 (async APIs), PhotoKit, XCTest.

**Spec:** `docs/superpowers/specs/2026-11-30-halcyon-design.md` (anti-goal: "Making the Mac unusable during analysis") and `2026-11-30-halcyon-review-tools-design.md`. Diagnosis: the stack sample showed all 8 cooperative threads (hw.activecpu = 8) blocked in `VNImageRequestHandler.perform` → `dispatchGroupWait`, with no thread running Vision work. Two overlapping runs × 4 workers = 8 blocked threads.

## Global Constraints
- No synchronous Vision, dHash, or GRDB call may run on a Swift concurrency cooperative thread inside the analysis pipeline.
- At most one pipeline run executes at a time. A new run starts only after any cancelled run has fully finished.
- Analysis concurrency stays at 4.
- Delete-safety rules are unchanged (never a favorite, a keeper, or a kept photo; only after the user presses Delete and confirms).

## Review Focus
1. Quick Cancel → Analyse → Cancel → Analyse never hangs (`test_overlappingRuns_neverDeadlock`, run under a timeout).
2. A stalled iCloud preview becomes "unavailable" after the timeout; analysis finishes.
3. Cancelling during a checksum download ends the run even if PhotoKit never calls back.
4. Reset can't be "confirmed" while it would be ignored.
5. The viewer never advances when a move didn't happen.

---

### Task 1: Off-pool blocking work, serialized runs, test timeouts

**Files:**
- Create: `Packages/HalcyonCore/Sources/AnalysisKit/VisionWorker.swift`
- Modify: `Sources/CleanUpFeature/AnalysisPipeline.swift`, `Sources/CleanUpFeature/CleanUpModel.swift`, `Sources/HalcyonStore/AnalysisCache.swift`
- Create: `Tests/TestSupport/Timeout.swift`
- Tests: `Tests/CleanUpFeatureTests/*`, `Tests/AnalysisKitTests/VisionWorkerTests.swift`

**Interfaces:**
```swift
// AnalysisKit
public final class VisionWorker: Sendable {
  public init(maxConcurrent: Int = 4)          // OperationQueue, qualityOfService .userInitiated
  public func analyse(_ image: CGImage) async throws -> (featurePrint: FeaturePrint, dHash: UInt64)
  // Runs FeaturePrinter + PerceptualHash on its own queue; bridges with withCheckedThrowingContinuation;
  // honours Task cancellation (an op cancelled before it starts throws CancellationError).
}
// HalcyonStore: async variants used by the pipeline (GRDB 7 async read/write, which run on GRDB's queue)
public func fetchAsync(assetID: String, modificationDate: Date?) async throws -> CachedAnalysis?
public func upsertAsync(_ a: CachedAnalysis) async throws
public func setChecksumAsync(assetID: String, sha256: Data) async throws
// TestSupport
public func withTimeout<T: Sendable>(_ seconds: Double, _ body: @escaping @Sendable () async throws -> T) async throws -> T
// throws TimeoutError (also a public struct) when exceeded.
```
- AnalysisPipeline: `init(library:cache:worker:maxConcurrency:)`, taking a `VisionWorker` instead of a `FeaturePrinter`. The fingerprint and checksum paths use only the async APIs.
- Runs serialize inside the actor: `run` first awaits the previous run's completion (keep `private var current: Task<Void, Never>?` as a "done" signal), then executes.
- CleanUpModel: `analyse()` awaits the previous (cancelled) run task before starting a new one. The existing run-generation token stays.
- Update `HalcyonApp.swift` and every test construction site.

- [ ] Tests:
  - `test_overlappingRuns_neverDeadlock`: 3 pipeline runs on 40 fixture assets, started concurrently, 2 of them cancelled shortly after starting; the whole thing runs inside `withTimeout(30)`. The non-cancelled run returns a result; the cancelled ones throw CancellationError.
  - `test_cancelThenReanalyseThenCancel_endsIdle`: now wrapped in `withTimeout(30)`.
  - `VisionWorkerTests.test_matchesFeaturePrinterAndDHash`: the worker's output equals direct calls.
  - `VisionWorkerTests.test_manyConcurrentCalls_complete`: 32 concurrent calls inside `withTimeout(30)`.
- [ ] Run the tests and see them fail (compile failure is fine). Implement. Run them and see them pass.
- [ ] Stress check: build the tests, then run `xcrun xctest <CleanUpFeatureTests.xctest>` 4× in parallel for 3 rounds. Expected: 12/12 pass, none over 150 s. Paste the results.
- [ ] Commit: `fix(analysis): run Vision and GRDB off the cooperative pool; serialize runs`

### Task 2: PhotoKit waits that can always end

**Files:** `Packages/HalcyonCore/Sources/LibraryKit/PhotoKitLibrary.swift`; tests in `Tests/LibraryKitTests/`.
- The network preview (step c) is limited to `PhotoKitLibrary.networkPreviewTimeout = 20` seconds. On timeout, `request.cancel()` runs, which resumes nil, so the photo counts as unavailable.
- `HashingRequest` gets the same claim-once pattern as `ImageRequest`. It stores the continuation; `cancel()` claims it and resumes with `CancellationError`; later completion or chunk callbacks are ignored; `attach` handles cancel-before-start.
- Make the timeout race testable without PhotoKit. Extract the logic as `static func race<T: Sendable>(timeout: Double, operation: …, onTimeout: …)`, or build tests around `ImageRequest` and `HashingRequest`.
- [ ] Tests:
  - `HashingRequestTests.test_cancel_resumesOnce_laterCompletionIgnored`
  - `HashingRequestTests.test_cancelBeforeAttach`
  - `test_timeoutRace_returnsNilAfterTimeout` (a fake operation that never completes, with timeout 0.2)
- [ ] Run them and see them fail. Implement. Run them and see them pass. Run the full suite.
- [ ] Commit: `fix(library): time out stalled iCloud previews; cancellable checksum downloads`

### Task 3: Review-tools follow-ups

**Files:** `Sources/CleanUpFeature/CleanUpModel.swift`, `App/Settings/SettingsView.swift`, `App/CleanUp/CleanUpView.swift`, `App/CleanUp/PhotoViewer.swift`; tests in CleanUpModelTests.
- `public private(set) var keptTotalCount: Int`: stored and observable. It is loaded at init, in `apply`, and after every mark/unmark/reset, replacing the per-render SQLite query.
- `public var canResetKept: Bool { (state == .results || state == .idle) && keptTotalCount > 0 }`. Both Reset buttons use it. The Settings footer adds "Available when no analysis or deletion is running." when the state blocks it.
- `move(_:to:)` returns `@discardableResult Bool`: true only if the item changed tabs. The viewer advances only on true.
- Settings footer copy, exact: "Small previews are downloaded through Photos when a photo isn't on this Mac. Nothing else leaves your Mac."
- [ ] Tests:
  - `test_keptTotalCount_updatesAfterKeepAllAndReset`
  - `test_canResetKept_falseWhileAnalysing` (use a fake that suspends, or check during `.deleting` by suspending delete)
  - `test_move_returnsFalseWhenNotResults`
- [ ] Run them and see them fail. Implement. Run them and see them pass. Run the full suite. Then `xcodegen && xcodebuild -scheme Halcyon -destination 'platform=macOS' build` and a launch check.
- [ ] Commit: `fix(cleanup): observable kept count, guarded reset, viewer advances only on move`
