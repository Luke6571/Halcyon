# Halcyon M5: Polish (design)

## Intent and why
M5 is the last milestone in the main design (`2026-11-30-halcyon-design.md`): "animations, performance on the full library, model plug-in for future upgrades." The user asked Claude to proceed with it (2026-12-02) without further questions, so every choice below is **Claude's call** and is listed in the final report for the user to check.

## What recon found (2026-12-02)
- **Cached re-runs are already fast.** A benchmark of 20,000 fully cached photos (release build, in-memory fake library) re-ran Analyse in 1.7 s: 1.4 s reading the cache, 0.3 s grouping. Batching the cache reads is therefore **not** worth doing.
- **Reading the library blocks Swift's shared thread pool.** `PhotoKitLibrary.assets(in:)` calls `PHAssetResource.assetResources(for:)` once per asset, synchronously, inside an `async` function. On a full library that means tens of thousands of blocking calls on the cooperative pool, which is the pattern behind the earlier hang. It also shows no progress.
- **No timings are recorded,** so a slow run on the user's real library can't be diagnosed.
- **Model swapping is half-built.** `ImageEmbedder` is a protocol, and embeddings and semantic prompts are keyed by the embedder ID. But the learning data isn't: every label snapshot is stored with the global `PreferenceFeatures.version = 1`. A different model would silently mix its vectors with MobileCLIP's in training.
- **Animations exist only in places:** tab moves (`.snappy`), tile removal and the Train swipe. Numbers jump, the progress label snaps, and there's no Reduce Motion handling.

## Goals (Claude's calls)
1. **Library read off the shared pool, with progress.**
   - `PhotoKitLibrary` builds `AssetInfo`s on its own serial dispatch queue (resumed through a continuation) and checks for cancellation every 500 assets.
   - Both pipelines report a new first phase, "Reading library…".
2. **Timings for every Analyse.**
   - `AnalysisResult` and `VideoAnalysisResult` gain `timings: [PhaseTiming]` (phase name and seconds).
   - The Clean Up and Videos headers don't show them.
   - The diagnostics export writes `timings.txt` (one line per phase, photos then videos), so the user's next export says where the time went.
3. **Model plug-in.**
   - `EmbedderManifest` (JSON):

     | Field | Meaning |
     |---|---|
     | `identifier` | the model's ID |
     | `displayName` | name shown in Settings |
     | `model` | compiled `.mlmodelc` folder name |
     | `input` | image input name |
     | `output` | embedding output name |
     | `dimension` | embedding length |

   - `CoreMLImageEmbedder` runs any such model (centre-crop, L2-normalised output). `MobileCLIPEmbedder` stays as the bundled default, unchanged in identifier and behaviour.
   - `ModelCatalog` lists the bundled model plus any valid manifest folder in `~/Library/Application Support/Halcyon/Models/<name>/` (inside the sandbox container). Invalid manifests are skipped with a logged reason.
   - **Settings → Image model:**
     - a picker of the catalog;
     - "Open Models Folder";
     - a note that changing the model restarts learning for that model (earlier answers come back if you switch back), that "what's in the photo" categories work only with MobileCLIP, and that the change applies after relaunching.
     - The choice is stored in `UserDefaults` (`imageModelID`). An unknown or missing choice falls back to MobileCLIP.
   - **Learning stays per model:**
     - `PreferenceFeatures.version(forEmbedder:)` is 1 for MobileCLIP, so existing labels stay valid.
     - For other models it is a stable value derived from the identifier: 1000 + FNV-1a 32-bit mod 1,000,000,000.
     - Every label and pair snapshot is written with the active model's version.
     - Training, the habit rule and qualification use only snapshots of the active version.
   - Embeddings of any length are padded or truncated to the 512 learning slots, which is today's behaviour, documented.
4. **Animations, respecting Reduce Motion.**
   - Counts and recoverable sizes roll (`.contentTransition(.numericText())`).
   - The progress bar animates and its phase label crossfades.
   - Results fade in after Analyse.
   - The next Train card scales in from 0.96 with a fade.
   - With Reduce Motion on, all of these become instant or plain crossfades.

## Non-goals
- Downloading models from the internet. The user copies a model folder in by hand, so no network use is added.
- Pause during analysis. Cancel plus the cache already resumes where it stopped, as the 1.7 s re-run shows.
- A History screen.
- Faster first-run Vision work (inherent per photo; timings will show whether it matters).

## Anti-goals
- Breaking existing Train labels: MobileCLIP keeps feature version 1.
- Mixing two models' vectors in one learned model.
- Any network request from Halcyon's code.
- Animations that slow down keyboard triage (each lasts ≤ 0.25 s, and none blocks input).

## Approaches
- **A. A manifest-driven Core ML embedder plus a per-model feature version (chosen).** Small, keeps today's data, makes swapping safe.
- B. A plug-in bundle format with Swift code. Sandboxed apps can't load outside code safely. Rejected.
- C. Variable-width learning features per model. Larger change to PreferenceKit for no current model. Deferred; the 512-slot pad/truncate keeps it working.

## Constraints
macOS 15+, Swift 6 strict concurrency, TDD, the existing test style, signed builds only into the default DerivedData, helpers into a scratch `-derivedDataPath`.
