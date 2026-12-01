# Semantic Categories Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Recognise what a photo shows (screen, receipt, document, note, ticket/sign, saved image, food, plain surface, scenery, black frame) with MobileCLIP zero-shot prompts, and add a per-category "habit" rule so training visibly changes Analyse.

**Architecture:**
- **Prompt vectors are computed at build time** and committed: `scripts/make-semantic-prompts` (a Python tokenizer and a Swift text embedder) writes `Resources/semantic-prompts.json`.
- **Recommender** gains a pure `SemanticClassifier` (embedding → category and probability), new `ClutterKind` cases, semantic clutter rules and a `HabitRule`.
- **The pipeline** takes the loaded prompt set, classifies every photo that has an embedding, and computes habits from the training labels' snapshots at Analyse time.

**Tech Stack:** Swift 6, Core ML, Python 3 (stdlib only, build time), XCTest, XcodeGen.

**Spec:** `docs/superpowers/specs/2026-12-01-halcyon-semantic-categories-design.md`. The "Builder-check answers" section is binding.

## Global Constraints
- **Platform:** macOS 15+, Swift 6 strict concurrency. Always write plain `Suggestion`.
- **No runtime network.** The app never loads the text model; it only reads the JSON. If the JSON is missing or the embedder ID doesn't match, semantic classification is off and behaviour is exactly as before.
- **Text model:**
  - Source: `apple/coreml-mobileclip`, revision `3e0a7bfb9fe83da8a3efaa3fd8f7df24214bb947`, file `mobileclip_s2_text.mlpackage`, installed to `Models/MobileCLIP-S2-Text.mlpackage`.
  - SHA-256: `weight.bin` `8e8d5454f104b6cbb58d98bf11e038ff1f1943599efea111260a832f094cd0ce`, `model.mlmodel` `b8651b6d030bae419a9548b41c8fae11f96b59cfa21b6e532a4c4434522b4b80`, `Manifest.json` `ea6a189d82fee2ee36eadb99022cda66a7f6b50a4bf9cc1d9541c7ea3b4242a0`.
  - I/O: input `text` Int32 1×77, output `final_emb_1` Float32 1×512.
- **Vocab:**
  - URL: `https://raw.githubusercontent.com/openai/CLIP/a1d071733d7111c9c014f024669f959182114e33/clip/bpe_simple_vocab_16e6.txt.gz`, installed to `Models/bpe_simple_vocab_16e6.txt.gz`.
  - SHA-256 `924691ac288e54409236115652ad4aa250f48203de50a9e4722a6ecd48d6804a`.
  - Tokenizer check: `"a photo of a cat"` → `[49406, 320, 1125, 539, 320, 2368, 49407, 0…]` (77 long).
- **Embedder pairing:** the JSON's `embedderID` must equal `"mobileclip-s2-image@3e0a7bf"`, with `promptVersion` 1 and `temperature` 100.
- **Categories (`SemanticCategory`, raw values):**
  - suggestion categories: `screen`, `receipt`, `document`, `note`, `ticketSign`, `savedImage`, `food`, `plainSurface`, `scenery`;
  - `black` is used only by the dark rule;
  - `normal` is the competing "ordinary photo" class and never yields a match.
- **Scoring:** softmax at temperature 100 over the dot products with *all* prompts, summed per category. The match is the top non-`normal`, non-`black` category if its probability is ≥ 0.50. `blackProbability` is reported separately.
- **Thresholds (`QualityThresholds`):**
  - `semanticMaybe = 0.50`, `blackProbability = 0.80`, `blackMeanLuma = 0.15`;
  - `screenTick = 0.85`, `plainSurfaceTick = 0.85`, `plainSurfaceTickAesthetics = 0.0`;
  - `foodMaxAesthetics = 0.3`, `sceneryMaxAesthetics = 0.0`.
- **Clutter order (first match wins):**
  1. favourite → nil
  2. screenshot (Maybe)
  3. nil quality → nil
  4. dark: the old rule OR (`blackProbability ≥ 0.80` and `meanLuma < 0.15`), ticked
  5. accidental
  6. very blurry
  7. semantic
  8. utility
  9. blurry
  10. low quality
- **Semantic rules:**
  - **screen:** ticked if p ≥ 0.85 and faceCount == 0; otherwise Maybe.
  - **plainSurface:** ticked if p ≥ 0.85, faceCount == 0, and aesthetics non-nil and < 0.0; otherwise Maybe.
  - **food:** only if aesthetics non-nil and < 0.3; Maybe.
  - **scenery:** only if aesthetics non-nil and < 0.0; Maybe.
  - **Everything else:** Maybe.
  - Album photos are never ticked.
- **Reasons (exact):**

  | Category | Reason |
  |---|---|
  | screen | "Photo of a screen" |
  | receipt | "Receipt" |
  | document | "Document" |
  | note | "Whiteboard or handwritten note" |
  | ticketSign | "Ticket or sign" |
  | savedImage | "Saved image (wallpaper, meme, graphic)" |
  | food | "Food photo" |
  | plainSurface | "Plain surface" |
  | scenery | "Scenery shot" |

  Existing suffixes stay: " · in an album". The habit suffix is " · you usually remove these".
- **Habit rule:**
  - Inputs: the latest label per photo with a current-version snapshot (`trainingSinglesAsync`). The category comes from the snapshot's first 512 values (category with p ≥ 0.50).
  - A category becomes a habit when removed ≥ 8 and kept / (kept + removed) ≤ 0.2.
  - Maybe semantic clutter of a habit category becomes ticked, unless it's a favourite, in an album, or a protected keep.
  - It applies after `LearnedSuggester.adjust`. Learned demotion still runs first and can untick auto-ticks.
- **Filters (`ResultsFilter`, titles):**
  - all "All"
  - duplicates "Duplicates"
  - screens "Screens & screenshots" (screenshot, screen)
  - documents "Documents" (receipt, document, note, ticketSign, utility)
  - savedImages "Saved images" (savedImage)
  - foodScenery "Food & scenery" (food, scenery)
  - blurryDark "Blurry & dark" (dark, veryBlurry, blurry, accidental)
  - other "Other" (plainSurface, lowQuality)
  - learned "Learned"
- **Subagent models:** sonnet for implementers and reviewers; opus for the final review; never fable.

## Review Focus
1. **JSON missing or for another embedder** → no semantic categories, and output identical to before. Test in Task 2/3.
2. **Photo with an embedding but nil quality** → no semantic category (fails safe). Test in Task 2.
3. **Favourite, album or protected-keep photo of a habit category** → never ticked. Test in Task 3.
4. **Screen photo with a face** → Maybe, not ticked. Test in Task 2.
5. **A habit computed from stale-version snapshots** → those labels are ignored. Test in Task 3.

---

### Task 1: Build-time prompt vectors

**Files:**
- Modify: `scripts/fetch-models.sh` (also fetch and verify the text model and vocab; each item is a no-op if already verified)
- Create:
  - `scripts/semantic/prompts.json` (category → list of descriptions)
  - `scripts/semantic/tokenize.py` (stdlib-only CLIP BPE; a working version is at `/tmp/claude-mc/tok.py` — copy and adapt it)
  - `scripts/semantic/embed.swift` (loads the text model, embeds token ids, L2-normalises; a working reference is `/tmp/claude-mc/zs.swift`)
  - `scripts/make-semantic-prompts` (runs both and writes the output)
  - `Resources/semantic-prompts.json` (generated, committed)
- Test: `Packages/HalcyonCore/Tests/RecommenderTests/SemanticPromptsFileTests.swift` (decodes the committed JSON via `#filePath`)

**Interfaces (produces):**
- **JSON layout:** `{"embedderID": "mobileclip-s2-image@3e0a7bf", "promptVersion": 1, "temperature": 100, "prompts": [{"category": "<raw>", "text": "...", "vector": [512 floats]}]}`
- **Prompts:**
  - 3–8 per suggestion category;
  - ≥ 3 for `black` (e.g. "a completely black photo", "a black image taken in a pocket");
  - ≥ 20 `normal` prompts (people, a selfie, friends, family, a child, a pet, a dog, a cat, a nice landscape, a travel landmark, a city at night, a building, a beach, a mountain, a concert, a car, flowers, a birthday party, a wedding, sports…).

- [ ] **Step 1:** Extend `fetch-models.sh` and run it. Expected: it prints "verified" for the image model, text model and vocab.
- [ ] **Step 2:** Write the tokenizer. `python3 scripts/semantic/tokenize.py --check` prints `49406 320 1125 539 320 2368 49407`.
- [ ] **Step 3:** Write `embed.swift`, `prompts.json` and `make-semantic-prompts`, then run it. Expected: `Resources/semantic-prompts.json` exists, and every vector has 512 values with unit length (±1e-3).
- [ ] **Step 4:** Write the failing test `test_committedPromptFile_isValid`:
  - it decodes the file;
  - embedderID, promptVersion and temperature equal the constraints;
  - every category raw value is known;
  - each suggestion category has ≥ 3 prompts, `black` ≥ 3, `normal` ≥ 20;
  - every vector is unit length.

  Run it to see it fail (no decoder yet; Task 2 supplies `SemanticPrompts`, so this test may be added in Task 2 instead — the controller allows either), then make it pass.
- [ ] **Step 5:** Commit: `feat(semantic): build-time MobileCLIP prompt vectors`.

### Task 2: SemanticClassifier and semantic clutter rules

**Files:**
- Create: `Packages/HalcyonCore/Sources/Recommender/SemanticClassifier.swift`
- Modify: `Suggestion.swift` (ClutterKind cases), `ClutterClassifier.swift`, `QualityThresholds.swift`
- Test: `Tests/RecommenderTests/SemanticClassifierTests.swift`, `ClutterClassifierTests.swift`

**Interfaces (produces):**
- `public enum SemanticCategory: String, Sendable, Hashable, CaseIterable, Codable` (the 11 values above).
- `public struct SemanticPrompts: Sendable, Decodable { embedderID: String; promptVersion: Int; temperature: Float; prompts: [Entry] }`, with `static func load(from url: URL) -> SemanticPrompts?` (nil on any error).
- `public struct SemanticMatch: Sendable, Hashable { category: SemanticCategory?; probability: Double; blackProbability: Double }`. `category` is nil when nothing reaches 0.50.
- `public struct SemanticClassifier: Sendable`:
  - `init?(prompts: SemanticPrompts, embedderID: String?)` (nil when the IDs differ or embedderID is nil);
  - `func classify(_ embedding: [Float]) -> SemanticMatch?` (nil if the count isn't 512).
- New `ClutterKind` cases with the same raw names as the categories: `screen, receipt, document, note, ticketSign, savedImage, food, plainSurface, scenery`.
- `ClutterClassifier.classify(_ info: AssetInfo, _ q: QualitySignals?, semantic: SemanticMatch? = nil)`.
- `suggestions(for:quality:semantic: (String) -> SemanticMatch? = { _ in nil }, excluding:)`.

- [ ] **Step 1: Write failing tests,** with synthetic prompt sets (unit vectors along axes) so probabilities are predictable:
  - `test_classify_picksTopCategory_aboveHalf`
  - `test_classify_normalWins_noCategory`
  - `test_classify_blackProbabilityReported`
  - `test_init_nilOnEmbedderMismatch`
  - `test_load_missingFile_nil`
  - `test_screen_tickedWhenStrongNoFaces`: also covers p 0.9 with faces → Maybe, and p 0.7 → Maybe.
  - `test_plainSurface_tickNeedsLowAesthetics`
  - `test_food_onlyWhenMediocre`: aesthetics 0.5 → nil; 0.1 → Maybe "Food photo".
  - `test_scenery_onlyWhenBelowZero`
  - `test_black_newRule`: meanLuma 0.10, blackProbability 0.9 → dark, ticked; meanLuma 0.2 → not dark.
  - `test_semantic_beatsUtility_losesToVeryBlurry`
  - `test_nilQuality_noSemantic`
  - `test_album_neverTicked`
  - `test_nilSemantic_matchesPreviousBehaviour`: the existing tests stay green.
- [ ] **Step 2:** Run `swift test --filter "SemanticClassifierTests|ClutterClassifierTests"`. Expected: FAIL.
- [ ] **Step 3:** Implement. The softmax uses max-subtraction for stability.
- [ ] **Step 4:** Update exhaustive switches over `ClutterKind` in the package and in `App/` (badges: screen `ipad.landscape`, receipt `receipt`, document `doc.text`, note `note.text`, ticketSign `signpost.right`, savedImage `photo.artframe`, food `fork.knife`, plainSurface `square.dashed`, scenery `mountain.2`). Then run the full suite and the app build (`xcodegen generate && xcodebuild ... build`). Expected: 0 failures, BUILD SUCCEEDED.
- [ ] **Step 5:** Commit: `feat(recommender): semantic categories and clutter rules`.

### Task 3: Habit rule and pipeline integration

**Files:**
- Create: `Packages/HalcyonCore/Sources/Recommender/HabitRule.swift`
- Modify: `Sources/CleanUpFeature/AnalysisPipeline.swift`, `Sources/CleanUpFeature/CleanUpModel.swift` (ResultsFilter), `Sources/CleanUpFeature/Diagnostics.swift`
- Test: `Tests/RecommenderTests/HabitRuleTests.swift`, `Tests/CleanUpFeatureTests/AnalysisPipelineTests.swift`, `CleanUpModelTests.swift`

**Interfaces:**
- **Consumes:** Task 2.
- **Produces:**
  - `public enum HabitRule`:
    - `static func habits(_ labels: [(category: SemanticCategory?, isRemove: Bool)]) -> Set<SemanticCategory>`;
    - `static func apply(_ clutter: [Suggestion], categoryOf: (String) -> SemanticCategory?, habits: Set<SemanticCategory>, protected: Set<String>) -> [Suggestion]`.
  - `AnalysisPipeline.init(library:cache:worker:semantic: SemanticClassifier? = nil, maxConcurrency:)`.
  - `AnalysisResult.semantic: [String: SemanticMatch]` and `AnalysisResult.habits: Set<SemanticCategory>`.
  - `ResultsFilter` cases and titles as in Global Constraints; `public var title: String`.
  - Diagnostics CSV gains the columns `semanticCategory,semanticProbability,blackProbability`.

- [ ] **Step 1: Write failing tests:**
  - `test_habits_needEightRemovesAndLowKeepRatio`: 8 removed + 2 kept (ratio 0.2) → habit; 7 removed → none; 8 removed + 3 kept → none.
  - `test_habit_ticksMaybe_notFavouriteAlbumProtected`
  - `test_habit_appendsReason`
  - `test_pipeline_noSemantic_identicalToBefore`
  - `test_pipeline_semanticCategoryFromEmbedding`: with a fake embedder whose embedding equals a prompt vector, the photo is suggested with that category.
  - `test_pipeline_habitFromLabels`: 8 `train` remove labels whose snapshots' first 512 values equal the food prompt vector, with quality gating satisfied → a Maybe food photo comes back ticked with " · you usually remove these".
  - `test_staleSnapshotLabels_ignored`
  - `test_filters_mapKinds`
  - `test_diagnosticsCSV_hasSemanticColumns`
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement.
  - The pipeline reads `cache.trainingSinglesAsync()` only when `semantic != nil`.
  - It classifies `features[0..<512]` (the stored embedding), skipping samples whose version != `PreferenceFeatures.version`.
  - It computes the habits and applies `HabitRule.apply` after `LearnedSuggester.adjust` (or directly on the clutter when there is no preference snapshot).
  - Protected keeps come from the snapshot when present, else from `latestLabelsAsync()` keeps.
- [ ] **Step 4:** Run the full suite and the app build. Expected: 0 failures, BUILD SUCCEEDED (update `App/CleanUp/CleanUpView.swift` to use `ResultsFilter.title`).
- [ ] **Step 5:** Commit: `feat(cleanup): semantic categories in Analyse, habit rule and new filters`.

### Task 4: App wiring

**Files:** modify `project.yml` (add `Resources/semantic-prompts.json` as a resource of the Halcyon target) and `App/HalcyonApp.swift`.

- [ ] **Step 1:** Load `SemanticPrompts.load(from: Bundle.main.url(forResource: "semantic-prompts", withExtension: "json"))`. Build `SemanticClassifier(prompts:embedderID:)` with the embedder's identifier and pass it to `AnalysisPipeline`. If it's missing, log it and pass nil.
- [ ] **Step 2:** Run `xcodegen generate && xcodebuild ... build`. Expected: BUILD SUCCEEDED, and `Halcyon.app/Contents/Resources/semantic-prompts.json` exists.
- [ ] **Step 3:** Commit: `feat(app): bundle semantic prompt vectors`.

### Task 5: Calibration (controller with the user, after the build)
The user runs Analyse on November 2026 and exports diagnostics. The controller then:
- reads `report.csv` and views contact sheets of the thumbnails;
- adjusts `scripts/semantic/prompts.json` and the thresholds in `QualityThresholds`;
- regenerates the JSON and re-runs the suite.

Each change is a separate commit: `tune(semantic): …`.
