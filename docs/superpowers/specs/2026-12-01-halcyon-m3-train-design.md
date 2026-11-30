# Halcyon M3: Train mode and learned preferences (design)

## Intent and why
Halcyon's rules can tell "blurry" or "duplicate", but not what *this* user throws away. The main spec (`2026-11-30-halcyon-design.md`) plans a preference model that learns the user's taste on the Mac. The user's goals:
- Fewer wrong calls in duplicate groups. They have reported that Halcyon keeps the wrong copy; M2's rules helped, and learning finishes the job.
- Suggestions beyond duplicates and clutter: "photos like the ones you always delete".

M3 adds **Train mode** (quick keep/remove answers), learning from what the user already does in Clean Up, and a model that feeds those preferences back into Clean Up.

## Decided by the user
- **Features come from Apple's MobileCLIP model** via Core ML (Neural Engine), behind a swappable embedder interface.
- **Training may suggest new photos** beyond duplicates and clutter: into **To Delete when it is sure enough, otherwise Maybe**.
- **"Sure enough" (accepted as proposed):**
  - at least 50 "keep" and 50 "remove" answers;
  - a predicted chance of removal of at least 90%;
  - in cross-validation on the user's own answers, at least 95% of the photos the model would have ticked at that level were photos the user removed.

  Until all three hold, learned suggestions go to Maybe only. The reason shows the confidence, e.g. "You usually remove photos like this (94%)".
- **The model ships inside the app:** Apple's official `mobileclip_s2_image.mlpackage` from Hugging Face `apple/coreml-mobileclip`, revision `3e0a7bfb9fe83da8a3efaa3fd8f7df24214bb947`, downloaded once at build time (approved). Halcyon itself never goes online for it.
- **Keeper choice:**
  - "eyes closed" and "smaller copy of the same shot" stay as fixed rules;
  - after at least 20 "which of these two?" answers, the learned pair preference replaces the face-quality, sharpness, exposure and aesthetics steps, but only when it is clearly confident.
- **Clutter:** the learned model can move a clutter photo from Maybe up to To Delete, or from To Delete down to Maybe, under the same "sure enough" rule.
- **Unchanged:** favourites are never suggested, album photos are never auto-ticked, and deleting needs Delete plus the macOS dialog.

## Verified facts (probed 2026-12-01 on the user's M1)
- **Input and output:** the model takes `image`, a 256×256 colour image, and outputs `final_emb_1`, a Float32 1×512 array.
- **Speed:** about 3.2 ms per image with `computeUnits = .all`. It loads in about 2.5 s the first time, while it compiles.
- **Size:** 81 MB on disk.
- **Licence:** Apple's sample-code weights licence (`apple-ascl`), fine for a personal app.
- **Checksums:** SHA-256 of `weights/weight.bin` = `6cbc7fb06b6072c1cae9c4496d67e0e6217adbf726dfeb82e44d4efe87c34c00`; `model.mlmodel` = `2aeb3359f6cde65e9f9248ec2a742e9939bd4bbf48c2f55fcd255b4504d96a1b`; `Manifest.json` = `6a1a3f93b8dca6c237dbb5dc7b19bb3c987042d14860288304986c099d8796b6`.

## Goals
1. **Embeddings:**
   - During Analyse, each photo also gets a MobileCLIP embedding from the same preview, in the same worker pass. It is cached.
   - Photos cached before M3 re-read their preview once, following the same "Download previews" rule as M2.
2. **Train mode** (the sidebar's "Train" item, currently "Coming soon"):
   - **Single cards:** one large photo. Keep with → or K, remove with ← or D, skip with Space, undo with ⌘Z, and trackpad swipes do the same. Answers are saved instantly.
   - **Pair cards**, about one in every eight: two similar photos side by side; the user picks the better one with ← or →, or skips with Space.
   - The header shows the answer counts and the model's status, e.g. "142 answers · learning · auto-tick off — needs 50 remove answers (31 so far)".
3. **Learning from Clean Up as well:**
   - untick, Keep all and Kept-list keeps count as "keep";
   - a swap or a deleted duplicate counts as a pair answer (kept copy beats deleted copy);
   - a deleted clutter or learned suggestion counts as "remove";
   - **Delete both** counts as "remove" for both photos.
4. **Learned suggestions in Clean Up:**
   - after duplicates and clutter, every remaining photo in the range is scored;
   - To Delete if the auto-tick rule holds and the photo is not in an album;
   - Maybe if the chance of removal is ≥ 75% (the model needs at least 20 keep and 20 remove answers to make any learned suggestion);
   - new filter entry "Learned".
5. **Learned keeper choice and clutter adjustment,** as decided above.
6. **Visible:** the viewer's score line gains "Learned: 94% remove", or "–" when no model applies.

## Non-goals (M3)
- Text search or zero-shot tags such as "receipt" or "meme" (would need the text encoder; possible later).
- Videos (M4).
- A small neural network instead of logistic regression (M5, if needed).
- Syncing labels between Macs.
- Training on photos outside what Halcyon has analysed.

## Anti-goals
- A learned suggestion auto-ticked before the model has earned it (the three-part rule).
- Any favourite suggested; any album photo auto-ticked.
- Losing answers. Labels persist in the database and survive re-analysis, model changes and deleted photos (their embedding rows are kept while a label refers to them).
- Freezing the Mac:
  - Core ML runs on `VisionWorker`'s queue, never on Swift's cooperative pool;
  - training runs off the main thread and takes milliseconds;
  - the model loads once and is reused.
- Anything leaving the Mac.

## Approaches
- **A. Hand-written logistic regression and Bradley-Terry in Swift with Accelerate (chosen, Claude's call).**
  - A few hundred labels × about 530 features trains in milliseconds.
  - It's deterministic, fully unit-testable with synthetic data, and we control regularisation and cross-validation directly.
- **B. Create ML's `MLLogisticRegressionClassifier` on the device.** Ready-made, but heavyweight (MLDataTable), slower to retrain per answer, awkward to cross-validate the way the auto-tick rule needs, and hard to test. Rejected.
- **C. An updatable Core ML model (`MLUpdateTask`).** Made for iOS personalisation; it needs a prebuilt updatable model and gives little control over calibration. Rejected.

## Design (decided)
- **Embedder:**
  - `protocol ImageEmbedder: Sendable { var identifier: String { get }; var dimension: Int { get }; func embed(_ image: CGImage) throws -> [Float] }`, called only on the `VisionWorker` queue.
  - `MobileCLIPEmbedder` loads the compiled model once, with `computeUnits = .all`. It scales the preview to fill 256×256 (centre crop) and L2-normalises the output.
  - Tests use a deterministic fake embedder. A real-model test runs only when the model file is present and skips otherwise.
  - The pipeline takes an optional embedder: no embedder means no learned features, and M2 behaviour stays exactly as it is.
- **Model file:**
  - `scripts/fetch-models.sh` downloads the three files at the pinned revision into `Models/MobileCLIP-S2-Image.mlpackage` and verifies the SHA-256 values above.
  - `Models/` is git-ignored. `project.yml` adds it as an app resource, and Xcode compiles it into the bundle.
  - Without the file the app still builds and runs; Train shows "Learning model missing".
- **Cache (migration v4):**
  - Table `embedding`: assetID primary key, modificationDate, embedderID, vector stored as a Float16 blob (1 KB per photo), createdAt. Valid only if modificationDate and embedderID match.
  - Table `pairLabels`: id, winnerID, loserID, source, createdAt.
  - Existing table `labels` stores single labels (`keep` / `remove`). Sources: `train`, `cleanup-untick`, `cleanup-keepall`, `viewer-swap`, `cleanup-delete`, `delete-both`.
  - **Undo** in Train deletes that row.
  - **Effective label:** a photo's effective label is its latest one. Pair labels are kept as given.
- **Features per photo:**
  - the 512-number embedding;
  - the M2 quality signals (sharpness as a log value, meanLuma, darkFraction, brightFraction, aesthetics with 0 when missing plus a "missing" flag, isUtility, faceCount capped at 5, eyesClosedCount, faceQuality with 0 when missing);
  - metadata: isScreenshot, hasAdjustments, log megapixels.

  Standardised with the mean and spread of the training set. A photo with no embedding gets no learned score.
- **Single model:**
  - L2-regularised logistic regression, P(remove).
  - Labels from Clean Up sources weigh 0.5; Train answers weigh 1.0.
  - Retrained whenever labels change (debounced about 1 s), held in memory, never persisted (retraining is cheap).
- **Auto-tick qualification:**
  - stratified 5-fold cross-validation, recomputed on retrain;
  - qualified when keep ≥ 50, remove ≥ 50, and the held-out precision at p ≥ 0.90 is ≥ 0.95 over at least 10 held-out predictions at that level.
- **Pair model:**
  - Bradley-Terry as logistic regression on the feature difference (winner − loser, plus mirrored copies), no bias term;
  - active after at least 20 pair labels;
  - "clearly confident" means P(A better than B) ≥ 0.75.
- **Keeper chain (M3):**
  1. favourite;
  2. downscale rule;
  3. fewer eyes closed;
  4. **pair model**, when active and confident (reason detail "you usually prefer shots like the kept one");
  5. then M2's remaining steps unchanged.
- **Learned suggestions:**
  - kind `.learned`;
  - reasons "You usually remove photos like this (NN%)" (ticked) or "Might be one you'd remove (NN%)" (Maybe), plus " · in an album" for album photos;
  - its own single-photo group, as clutter has;
  - never for favourites, duplicate-group members or keepers.
- **Clutter adjustment (qualified model only):**
  - Maybe clutter with p ≥ 0.90 and not in an album → ticked, with reason suffix " · you usually remove these";
  - ticked clutter with p ≤ 0.20 → Maybe, with suffix " · you often keep photos like this".
- **Choosing Train cards (active learning):**
  - the candidate pool is analysed photos with embeddings, excluding favourites and photos already labelled;
  - before the model exists (fewer than 5 of either label): random photos spread across time;
  - after that: 70% of cards are the photos with p closest to 0.5, 30% random;
  - pair cards are two unlabelled-as-pair photos taken within 10 minutes of each other with embedding cosine ≥ 0.85; the "most uncertain" pair is shown first once the pair model exists;
  - if the pool is empty, Train asks the user to run Analyse first.
- **Train UI:**
  - large preview, using the `sharpPreview` quick-then-sharp loading already in Clean Up;
  - the photo's date under it;
  - a short animated slide off-screen per answer;
  - a footer hint "← remove · → keep · Space skip · ⌘Z undo" (pair cards: "← left is better · → right is better · Space skip");
  - the next 3 cards are preloaded.

## Constraints
macOS 15+, Swift 6 strict concurrency, everything on the device, M1 with 8 GB RAM (one model instance, about 100 MB in memory), the existing test style (XCTest with `FakePhotoLibrary` and fixtures), GRDB async access.

## Left to the builder
- The optimiser (gradient descent or L-BFGS through Accelerate), the regularisation strength (start with λ = 1.0 on standardised features) and the iteration limits.
- Float16 conversion details.
- Exact card animation and spacing.
- How the pool is sampled across time.
- Debounce mechanics.

## Builder-check answers (Claude's calls, for the user to check)
1. **Features survive deletion and edits.**
   - Every label stores a snapshot of the photo's full raw feature vector at the moment of labelling (embedding + quality + metadata, Float16 blob, with a `featureVersion`), in a new v4 table `labelFeatures` keyed by label id. Pair labels store both snapshots.
   - Training reads only snapshots, never live PhotoKit or the cache, so deleted photos keep their training value.
   - If a photo is edited and labelled again, the newer label carries a fresh snapshot. Single labels use the latest label per photo. Older snapshots stay but aren't used.
   - Labels from Clean Up are written while the photo still exists (before the delete request), so its snapshot can be taken. A photo with no embedding yet gets no label snapshot and is skipped for training.
2. **A Train "keep" protects the photo.** A photo whose latest label is "keep" never gets a learned suggestion and is never promoted from Maybe to To Delete. A Train "remove": see item 6.
3. **Only deliberate answers qualify the model.**
   - The thresholds (50/50 for auto-tick, 20/20 for learned Maybe suggestions) count Train answers only.
   - The cross-validated precision is measured on held-out Train answers only.
   - Clean Up labels still train the model, weighted 0.5.
   - The pair model switches on after 20 *deliberate* pair answers (Train pair cards and viewer swaps).
   - Pairs inferred from deleted duplicates train it with weight 0.25 but never count towards switching it on.
4. **Learned results are fixed when Analyse runs.** No live re-scoring: photos never jump between tabs while the user works. After labels change, Clean Up shows a small note: "Halcyon learned from your answers — Analyse again to use it".
5. **When labels are written:**
   - **Untick:** written at Delete, as today (`cleanup-untick`). Re-ticking before Delete writes nothing.
   - **Keep all and Kept list:** write `cleanup-keepall` when a photo is kept. Unkeeping deletes that photo's `cleanup-keepall` labels.
   - **Swap:** writes one pair label (new keeper beats old) plus its existing `viewer-swap` keep label.
   - **Pairs:** unique by (winner, loser). An identical later pair label isn't added again.
   - **Deleted duplicates:** a pair label only, with no single "remove" label (deleting a copy says "the other is better", not "I dislike this photo").
   - **Delete both:** "remove" for both.
6. **Train removals (decided by the user: option A).**
   - Train keeps a count of photos marked for removal ("12 marked for removal").
   - A **Delete marked…** button opens a review sheet: a grid of the marked photos, all ticked except album photos, each untickable. Delete then sends them through the same safety path as Clean Up: live re-check (favourite, newly in an album, vanished) and the macOS dialog.
   - Favourites can't be marked: the card shows "Favourite — Halcyon won't remove it" and a "remove" answer still trains, but doesn't mark it.
   - Unticking in the review sheet keeps the photo marked; "Unmark" removes it from the list (and records a `train-unmark` keep label).
   - Marks persist in a v4 table `marked` (assetID, createdAt) until the photo is deleted or unmarked. Undo (⌘Z) of a remove answer also unmarks.
