# How Halcyon Works

This guide explains Halcyon from top to bottom: what it does, how the code is organised, and how a photo travels from your Photos library to a "you might want to delete this" suggestion. It uses real software-engineering terms, because they're the vocabulary you'll meet in the code. Each term is explained the first time it appears, in a box like this:

> **Term** — what it means in plain words.

You don't need to read it in one go. Each part stands on its own, and the [glossary](#20-glossary) at the end collects every term.

---

## Contents

1. [The big picture](#1-the-big-picture)
2. [The three promises: privacy, safety, your control](#2-the-three-promises)
3. [How the project is organised](#3-how-the-project-is-organised)
4. [What happens when you open the app](#4-what-happens-when-you-open-the-app)
5. [Talking to Photos: LibraryKit](#5-talking-to-photos-librarykit)
6. [Looking at a photo: AnalysisKit](#6-looking-at-a-photo-analysiskit)
7. [Remembering what it saw: the database](#7-remembering-what-it-saw-the-database)
8. [The photo pipeline, step by step](#8-the-photo-pipeline-step-by-step)
9. [Finding duplicates](#9-finding-duplicates)
10. [Choosing which copy to keep](#10-choosing-which-copy-to-keep)
11. [Finding clutter](#11-finding-clutter)
12. [Understanding what's in a photo: MobileCLIP](#12-understanding-whats-in-a-photo-mobileclip)
13. [Learning your taste: Train and the preference models](#13-learning-your-taste)
14. [Reviewing and deleting: the Clean Up screen](#14-reviewing-and-deleting)
15. [Undo (⌘Z)](#15-undo)
16. [Videos](#16-videos)
17. [Settings, diagnostics and swapping the image model](#17-settings-diagnostics-and-models)
18. [Doing many things at once without freezing](#18-concurrency)
19. [Building, testing and shipping](#19-building-testing-and-shipping)
20. [Glossary](#20-glossary)

---

## 1. The big picture

Halcyon is a native macOS app that helps you clean up your Photos library. It looks at every photo and video in a date range you choose and suggests what you might want to remove:

- **Duplicates**: exact copies, and near-copies such as burst shots.
- **Clutter**: black frames, accidental pocket shots, blurry photos, screenshots, photos of screens, receipts, and so on.
- **Learned suggestions**: photos that look like ones *you* usually delete. Halcyon learns this from your answers in the **Train** screen and from what you delete.
- **Video clutter**: duplicate videos, accidental recordings, several takes of the same scene, long clips where nothing happens.

Nothing is deleted automatically. Halcyon sorts suggestions into tabs (**To delete**, **Maybe**, **Kept**). You review them, and only when you press **Delete** does macOS show its own confirmation dialog. Deleted items go to the Photos app's *Recently Deleted* album, where they stay recoverable for 30 days.

The whole journey, simplified:

```
 Your Photos library
        │  (read through Apple's PhotoKit)
        ▼
 ┌───────────────────┐   small previews (512 px)
 │  LibraryKit       │──────────────────────────┐
 └───────────────────┘                          ▼
                                     ┌─────────────────────┐
                                     │  AnalysisKit        │  fingerprints, quality,
                                     │  (Vision + Core ML) │  "what's in it" embedding
                                     └─────────────────────┘
                                                │ saved so next time is instant
                                                ▼
                                     ┌─────────────────────┐
                                     │  HalcyonStore       │  SQLite database
                                     └─────────────────────┘
                                                │
                                                ▼
                                     ┌─────────────────────┐
                                     │  Recommender        │  rules + learned model
                                     │  + PreferenceKit    │  → suggestions
                                     └─────────────────────┘
                                                │
                                                ▼
                                     ┌─────────────────────┐
                                     │  Clean Up / Videos  │  you review, then Delete
                                     │  screens (SwiftUI)  │  (macOS asks to confirm)
                                     └─────────────────────┘
```

> **Native app** — an app built with the operating system's own tools and language (here Swift and Apple's frameworks), rather than a web page wrapped in a window. It's faster and can use system features like Photos access directly.

> **Framework** — a ready-made library of code from Apple (or someone else) that does a job for you. Halcyon uses Apple's *PhotoKit* (read Photos), *Vision* (analyse images), *Core ML* (run machine-learning models), *AVFoundation* (read videos) and *SwiftUI* (draw the interface).

---

## 2. The three promises

Three rules shaped almost every design decision. When code looks more careful than seems necessary, it's usually protecting one of these.

### Privacy: nothing leaves your Mac

- There is no networking code in Halcyon: no analytics, no servers, no accounts.
- The only time anything touches the internet is when **Photos itself** downloads a preview or video from *your* iCloud, because the original isn't stored on this Mac. You can turn that off in Settings.
- All analysis (image recognition, machine learning) runs locally on your Mac's chip.

> **Sandbox** — a security cage macOS puts around an app. A sandboxed app can only touch what it has explicitly been granted. Halcyon's *entitlements* (its list of granted permissions) are: Photos library access, files you pick yourself (for saving diagnostics), and outgoing network (needed only so Photos can stream iCloud videos into the player).

### Safety: deleting is hard to do by accident

- Favourites are **never** suggested and never ticked.
- Photos and videos that are in one of your albums are never ticked automatically. They can appear in **Maybe**, marked "· in an album".
- Right before deleting, Halcyon **re-checks every item against the live library** (see [§14](#14-reviewing-and-deleting)), because things may have changed since the analysis.
- It never deletes a photo *and* the copy it's keeping in the same batch, unless you asked for exactly that with **Delete both**.
- The final step is always macOS's own "Delete N photos?" dialog.

### Your control: suggestions, not decisions

Halcyon only pre-ticks a suggestion when it's very sure. Anything it's less sure about goes to **Maybe**. Every choice you make (untick, move to Kept, swap which copy to keep) can be undone with ⌘Z, and Halcyon learns from it.

---

## 3. How the project is organised

```
Halcyon/
├── App/                     The macOS app: windows, screens, buttons (SwiftUI)
│   ├── HalcyonApp.swift     Entry point: builds every part and wires them together
│   ├── RootView.swift       Sidebar: Clean Up · Videos · Train · Settings
│   ├── CleanUp/             Photo results grid and full-screen viewer
│   ├── Videos/              Video results, largest-videos list, video player
│   ├── Train/               Training cards and "Delete marked"
│   ├── Settings/            Settings screen and diagnostics export
│   ├── Support/             Info.plist, entitlements, animations, model loading
│   └── Assets.xcassets/     App icon
├── Packages/HalcyonCore/    All the logic, as a Swift package (no UI)
│   ├── Sources/             The modules (see the table below)
│   └── Tests/               Automated tests, one folder per module
├── Resources/               semantic-prompts.json (see §12)
├── Models/                  The MobileCLIP model (downloaded, not in git)
├── scripts/                 Helper scripts: fetch the model, make prompts, make the icon
├── design/logo/             The logo and app-icon artwork
├── docs/                    Design specs, build plans, and this guide
└── project.yml              Recipe that generates the Xcode project
```

The app is split into two halves on purpose: a thin **App** layer that draws things, and a **HalcyonCore** package that does all the thinking. This is called *separation of concerns*.

> **Separation of concerns** — each part of the code has one job. The UI shows things and forwards clicks; it doesn't decide which photo is a duplicate. That makes each part easier to understand, change and test on its own.

> **Swift package / module** — a folder of Swift code that's compiled as a unit and has a name other code can `import`. Each module exposes a *public* surface and hides its internals.

### The modules in HalcyonCore

| Module | Job | Depends on |
|---|---|---|
| **LibraryKit** | Talks to Photos: lists photos, fetches previews, computes checksums, deletes. | nothing |
| **AnalysisKit** | Looks at one image: fingerprint, perceptual hash, quality, embedding. | LibraryKit |
| **HalcyonStore** | The SQLite database: caches analysis, stores your labels and kept list. | AnalysisKit, GRDB |
| **Recommender** | The rules: duplicates, keeper choice, clutter, habits, ranking. | AnalysisKit, LibraryKit |
| **PreferenceKit** | Machine learning on your answers: features, logistic regression, qualification. | AnalysisKit, LibraryKit, HalcyonStore |
| **VideoKit** | Video analysis and video rules. | AnalysisKit, LibraryKit, HalcyonStore, Recommender |
| **CleanUpFeature** | The photo pipeline and the Clean Up screen's state (ticks, tabs, delete, undo). | most of the above |
| **VideoCleanUpFeature** | Same for videos. | most of the above |
| **TrainFeature** | The Train screen's state: picking cards, recording answers, marks. | CleanUpFeature, PreferenceKit, … |
| LibraryKitTesting, TestSupport | Fakes and fixtures used only by tests. | — |

The arrows only point one way: LibraryKit knows nothing about the app; the feature modules sit at the top. This is a **layered architecture**, and Swift enforces it: a module can't use something it doesn't import.

> **Dependency** — something your code needs in order to work. "Recommender depends on AnalysisKit" means Recommender uses types defined there. The only third-party dependency is **GRDB**, a well-known Swift library for SQLite.

### Two kinds of code in the features

Each screen has a **model** (in HalcyonCore) and a **view** (in App):

- `CleanUpModel`, `VideoCleanUpModel` and `TrainModel` hold the *state*: what's ticked, which tab you're on, whether an analysis is running.
- `CleanUpView`, `VideosView` and `TrainView` *draw* that state and call the model's methods when you click or press a key.

> **State** — the data that describes "what's going on right now": the list of suggestions, which are ticked, the selected photo.

> **Observable** — the models are marked `@Observable`. SwiftUI watches them, and whenever a property changes, the parts of the screen that use it redraw automatically. You never write "now refresh the grid"; you change the data and the screen follows. This is called *reactive* or *declarative* UI.

---

## 4. What happens when you open the app

`HalcyonApp.swift` is the **entry point** (the first code that runs, marked `@main`). Its `init` builds every long-lived object once and hands them to each other:

```
PhotoKitLibrary ─────────────┐
AnalysisCache (database) ────┤
ModelSetup.loadEmbedder() ───┼─► VisionWorker ─► AnalysisPipeline ─► CleanUpModel
PreferenceService ───────────┤                ─► VideoPipeline    ─► VideoCleanUpModel
SemanticClassifier ──────────┘                                    ─► TrainModel
```

Step by step:

1. **`PhotoKitLibrary`**: the real connection to Photos.
2. **`AnalysisCache`** opens the database at
   `~/Library/Containers/com.halcyon.app/Data/Library/Application Support/Halcyon/halcyon.sqlite`.
   If that fails, Halcyon falls back to an in-memory database, so the app still works (it just forgets everything when you quit).
3. **`ModelSetup.loadEmbedder()`** loads the image-understanding model (MobileCLIP, or one you installed; see [§17](#17-settings-diagnostics-and-models)). If no model can load, the app still runs, but Train and "what's in the photo" categories are off.
4. **`PreferenceService`** trains your personal preference model from saved answers and keeps it up to date (see [§13](#13-learning-your-taste)).
5. **`VisionWorker`** owns a private queue for heavy image work (see [§18](#18-concurrency)).
6. **`SemanticClassifier`** loads `semantic-prompts.json`, which describes categories like "receipt" or "photo of a screen" (see [§12](#12-understanding-whats-in-a-photo-mobileclip)).
7. The **pipelines** and **feature models** are created with those parts passed in.

> **Dependency injection** — instead of each object creating the things it needs (say, its own database connection), they're created once at the top and *passed in*. That's why tests can pass a fake Photos library instead of the real one: the code using it can't tell the difference.

> **Protocol** — Swift's word for an *interface*: a list of methods something promises to have, without saying how. `PhotoLibrary` is a protocol; `PhotoKitLibrary` (real) and `FakePhotoLibrary` (for tests) both fulfil it.

Then `RootView` shows the sidebar with four sections. The ⌘Z menu command is defined here too, routed to whichever section is showing.

---

## 5. Talking to Photos: LibraryKit

Everything Halcyon knows about your library comes through one protocol, `PhotoLibrary`, in `LibraryKit/PhotoLibrary.swift`. It's a small, deliberately narrow interface:

| Method | What it does |
|---|---|
| `authorizationStatus()` / `requestAuthorization()` | Ask macOS whether Halcyon may read Photos. |
| `assets(in:mediaTypes:)` | List photos or videos in a date range, oldest first. |
| `assets(withIDs:)` | Fresh info for specific items (used for the safety re-check before deleting). |
| `thumbnail(for:maxPixel:allowNetwork:)` | A small preview for analysis. Local first; from iCloud only if allowed. |
| `sharpPreview(...)` | A sharp image for showing on screen; prefers iCloud over a blurry local copy. |
| `originalSHA256(for:)` | A checksum of the original file (see [§9](#9-finding-duplicates)). |
| `lowQualityVideo(...)` / `playerItem(for:)` | A video for analysis, or for playing. |
| `delete(ids:)` | Ask Photos to delete; macOS shows its confirmation dialog. Returns what was actually deleted. |

Each photo or video is described by an **`AssetInfo`** value: its ID, dates, pixel size, file size, whether it's a favourite, a screenshot, in an album, edited, or a screen recording, and (for videos) its length.

> **Asset** — Apple's word for one item in the Photos library: a photo or a video.

> **Value type (struct)** — `AssetInfo` is a `struct`: a bundle of data that's *copied* when passed around, not shared. Two parts of the program can't accidentally change each other's copy. Most of Halcyon's data types are structs for this reason.

The real implementation, `PhotoKitLibrary.swift`, handles the awkward parts of PhotoKit:

- **Listing is done off the main thread.** Reading a huge library can take seconds. It runs on a separate background thread so the window stays responsive.
- **Requests can be cancelled.** If you press Cancel mid-analysis, outstanding preview downloads and checksum reads are cancelled too. Small helper classes (`ImageRequest`, `HashingRequest`, `VideoRequest`) make sure each request reports its result exactly once, even if cancellation and completion race each other.
- **Checksums are streamed.** Computing a SHA-256 hashes the original file in chunks as it's read, so a 4 GB video never needs to fit in memory.

> **Main thread** — the one thread that draws the UI and handles clicks. If it's busy with slow work, the app "beachballs". Slow work must happen elsewhere.

> **Race condition** — a bug where the result depends on which of two things happens first (here: "cancelled" vs "finished"). The fix is a small lock that lets exactly one side win.

---

## 6. Looking at a photo: AnalysisKit

For every photo, Halcyon fetches one **512-pixel preview** and computes four things from it. Reading the preview is the slow part (it may come from iCloud), so it's read **at most once**, and everything that's missing is computed from that single image.

### 6.1 Feature print (Vision)

Apple's Vision framework turns an image into a **feature print**: a long list of numbers that describes what the image looks like. Two photos of the same scene have feature prints that are "close"; two different scenes are "far apart". Halcyon measures this **distance** to spot near-duplicates.

> **Vector** — just a list of numbers, like `[0.12, -0.9, 0.33, …]`. Many techniques in this app turn a picture into a vector, because computers can compare vectors easily.

### 6.2 Difference hash (dHash)

A much cheaper fingerprint, computed in `PerceptualHash.swift`:

1. Shrink the image to **9 × 8 pixels**, in greyscale.
2. In each row, compare each pixel to its right-hand neighbour: brighter → `1`, otherwise `0`.
3. That gives 8 rows × 8 comparisons = **64 bits**, stored in one 64-bit number.

Similar pictures get similar bit patterns. The **Hamming distance** (how many of the 64 bits differ) says how alike they are. Computing it is a single machine instruction, so Halcyon uses it as a fast *prefilter* before the more expensive feature-print comparison.

> **Perceptual hash** — a fingerprint that stays similar when an image is resized, recompressed or slightly edited. That's the opposite of a cryptographic hash like SHA-256, which changes completely if a single byte changes.

### 6.3 Quality signals

`QualityAnalyzer.swift` measures how good the photo is. The result is a `QualitySignals` value:

| Signal | How it's measured | Used for |
|---|---|---|
| **Sharpness** | Shrink to 256 px, run a *Laplacian* (an edge detector) over every pixel, take the *variance* (how spread out the values are). Blurry → few edges → low variance. | "Blurry", choosing the keeper |
| **Mean brightness** (luma) | Average greyscale value, 0 (black) to 1 (white). | "Almost black" |
| **Dark / bright fraction** | Share of pixels under 6% or over 97% brightness. | Exposure comparison |
| **Aesthetics score** | Apple's built-in model, from −1 (poor) to 1 (great). Also an "is utility" flag for things like receipts. | "Low quality", "accidental" |
| **Faces** | Count, and Apple's *face capture quality* score. | Protect photos with people; pick the keeper |
| **Eyes closed** | From face landmarks: an eye is "closed" when its outline is very flat (height ÷ width < 0.18), and a face counts when *both* eyes are closed. | "Eyes closed — the kept shot has eyes open" |

> **Heuristic** — a practical rule of thumb (like "few edges means blurry") rather than a perfect method. Most of Halcyon's rules are heuristics with carefully chosen *thresholds* (cut-off numbers), collected in files such as `QualityThresholds.swift`.

### 6.4 Embedding (Core ML + MobileCLIP)

If the image model is available, the preview also goes through **MobileCLIP**, which outputs an **embedding**: 512 numbers that capture *what's in* the photo (a receipt, a plate of food, a beach). This feeds both the "what's in it" categories ([§12](#12-understanding-whats-in-a-photo-mobileclip)) and the learning in Train ([§13](#13-learning-your-taste)).

> **Embedding** — a vector produced by a neural network, arranged so that things with similar *meaning* end up close together. A photo of a receipt and the words "a photo of a receipt" land near each other. That's the trick behind §12.

> **Core ML** — Apple's framework for running machine-learning models on the Mac's chip (CPU, GPU or Neural Engine), entirely offline.

---

## 7. Remembering what it saw: the database

Analysing thousands of photos takes time. Halcyon stores every result in a **SQLite database**, so the next Analyse only does work for new or edited photos.

> **SQLite** — a small database engine stored in a single file. It's the most widely used database in the world (every iPhone uses it). Halcyon talks to it through the **GRDB** library.

> **Cache** — a saved copy of something expensive to compute, so it can be reused. The rule that makes caching safe is knowing when a saved copy is *stale* (out of date).

### How Halcyon knows a saved result is still valid

Every saved row stores the photo's **modification date** at the time it was analysed. If you edit the photo in Photos, its modification date changes, the saved row no longer matches, and Halcyon re-analyses it. Rows also record a **revision** number (for example `QualitySignals.revision`, or which version of Vision made the feature print). If the analysis method changes, bumping the revision invalidates old results automatically.

> **Cache invalidation** — deciding when cached data is stale. Halcyon uses two keys: *has the photo changed?* (modification date) and *has the method changed?* (revision).

### The tables

| Table | What's in it |
|---|---|
| `analysis` | Per photo: dHash, feature print, Vision revision, SHA-256 (if computed). |
| `quality` | Per photo: the quality signals from §6.3. |
| `embedding` | Per photo: the 512-number MobileCLIP embedding, stored as *half-precision* floats to halve the size, and the ID of the model that made it. |
| `videoAnalysis` | Per video: its signals (poster frame, sampled frames, length), stored as JSON. |
| `labels` | Your answers: "keep" or "remove", for which photo, from where (Train, unticking in Clean Up, deleting…), and when. |
| `labelFeatures` | A snapshot of the photo's features at the moment you answered (see §13 for why). |
| `pairLabels` | "This photo is better than that one", with both photos' features. |
| `kept` | Photos you moved to **Kept**, so they aren't suggested again. |
| `marked` | Photos you marked for removal in Train, waiting for "Delete marked". |

The database grew over six versions as features were added. Each version is a **migration** in `Schema.swift`.

> **Migration** — a numbered, one-way step that upgrades the database structure (add a table, add an index). On launch, GRDB runs any migrations the file hasn't had yet, so an old database is upgraded in place without losing data.

> **Index** — a lookup structure that makes certain queries fast, like the index at the back of a book. Migration `v5` adds one so "find the latest label for each photo" doesn't scan the whole table once per row.

`AnalysisCache` also publishes a **stream** called `labelsDidChange`: every time a label, pair or mark is written or deleted, it sends a signal. The preference trainer listens to it (see §13).

---

## 8. The photo pipeline, step by step

When you press **Analyse** in Clean Up, `CleanUpModel` calls `AnalysisPipeline.run(...)` (in `CleanUpFeature/AnalysisPipeline.swift`). The progress bar shows these phases:

```
 1. Reading library    List the photos in your date range.
        │
 2. Fingerprinting     For each photo (4 at a time):
        │                cache hit?  ── yes ─► use saved results
        │                    └─ no ──► fetch 512-px preview once
        │                             ├─ feature print + dHash + quality (Vision)
        │                             └─ embedding (MobileCLIP)
        │                             save to database
        │
 3. Checksumming       Only for photos that could be exact copies
        │              (same width, height, file size and edit state):
        │              SHA-256 of the original file.
        │
 4. Grouping           Duplicate groups → keeper choice → duplicate suggestions
                       Everything else  → clutter rules → habits → learned model
                       → final list of suggestions
```

Some details that matter:

- **Bounded concurrency.** Fingerprinting processes 4 photos at once (`maxConcurrency = 4`). One at a time would be slow; hundreds at once would flood memory and iCloud. The helper `boundedMap` keeps exactly up to 4 "in flight" and keeps results in the original order.
- **Unavailable photos are skipped, not fatal.** If a preview can't be read (say it's iCloud-only and previews are switched off), that photo is counted as unavailable and the run continues. Only *cancellation* stops a run.
- **Runs are serialized.** If you start a new Analyse while a cancelled one is still winding down, the new one waits until the old one has fully stopped. Two runs never write to the database at the same time.
- **Timings.** Each phase is timed (`PhaseClock`). You can see the times in the diagnostics export as `timings.txt`.

> **Pipeline** — a sequence of processing stages where each stage's output feeds the next, like an assembly line.

> **Serialized** — made to happen one after another, never overlapping.

The result is an `AnalysisResult`: the suggestions plus everything the screen needs to explain them (quality signals, embeddings, categories, keepers).

---

## 9. Finding duplicates

`DuplicateGrouper.swift` finds two kinds of duplicate groups.

### Exact duplicates: byte-for-byte identical

Checksumming every photo would mean reading every original file, which is gigabytes and possibly from iCloud. So Halcyon narrows down first:

1. Put photos into **buckets** by *(width, height, file size, edited or not)*. Two files can only be identical if all four match.
2. Only photos that share a bucket with at least one other photo get a **SHA-256** checksum.
3. Photos with the same checksum are exact duplicates.

> **SHA-256** — a *cryptographic hash*: it turns a file of any size into a 256-bit fingerprint. If two fingerprints match, the files are identical (the chance of an accidental match is astronomically small). If even one byte differs, the fingerprints are completely different.

### Near-duplicates: look the same, but different files

For example, burst shots, a photo and its re-saved copy, or the same moment taken twice.

1. **Cheap prefilter:** two photos are only compared properly if their dHashes differ by **12 bits or fewer** (out of 64).
2. **Proper check:** their Vision feature-print distance must be **0.35 or less**.
3. Pairs that pass are joined into groups using a **union-find** structure.

A clever speed-up: photos are sorted by how many `1` bits their dHash has. Two hashes can't be within 12 bits of each other if their counts of `1`s differ by more than 12, so the inner loop stops early. This avoids comparing every photo with every other photo.

> **Union-find (disjoint set)** — a data structure for grouping things that are connected. "A is like B" and "B is like C" puts A, B and C in one group, even if A and C were never compared directly. It's very fast, almost constant time per operation.

> **Algorithmic complexity / O(n²)** — comparing every photo with every other one takes roughly n² steps: 10,000 photos means 50 million comparisons. The sort-and-stop trick plus the cheap prefilter keep this practical.

Because union-find chains things together, a group can contain two photos that aren't directly similar. So when suggesting, each member is judged by its **direct** similarity to the keeper:

| Direct similarity to the keeper | Result |
|---|---|
| Feature distance ≤ 0.25 **and** dHash ≤ 8 bits | "Near-duplicate", **starts ticked** |
| Feature distance ≤ 0.35 | "Similar shot", in **Maybe** |
| Further apart | Not suggested |

---

## 10. Choosing which copy to keep

In each group, `Recommender.swift` picks one **keeper** with a *tournament*: it walks through the members and keeps the best one seen so far. The comparison between the current best and a challenger goes through these steps in order, and the first step that gives a clear answer wins:

1. **Favourites first.** If any member is a favourite, only favourites can be the keeper.
2. **Resolution.** For copies of the same shot, a copy with **at least 1.5× more pixels** wins.
3. **Eyes.** Fewer faces with both eyes closed wins.
4. **Your taste.** If the pair model is active and at least 75% confident (see §13), its answer wins.
5. **Face quality.** Better by more than 0.1 wins.
6. **Sharpness.** At least 1.3× sharper wins.
7. **Exposure.** Clearly less blown-out or crushed (by more than 0.15) wins.
8. **Aesthetics.** Higher score by more than 0.15 wins. This is skipped for copies of the same shot, because the score jitters when a photo is just re-saved.
9. **Tie-breakers.** Bigger, then larger file, then older, then by ID, so the result is always the same.

> **Deterministic** — given the same input, it always produces the same output. Halcyon's tie-breakers make sure the keeper never flips randomly between two runs.

Two safety rules apply on top: if any member is missing its quality signals, the quality steps are skipped for the whole group, so incomplete data never changes the keeper. And the suggestion's **reason** tells you which step decided it, for example "Near-duplicate · blurrier than the kept shot" or "eyes closed — the kept shot has eyes open".

---

## 11. Finding clutter

Photos that aren't in a duplicate group go through `ClutterClassifier.swift`. The rules are checked in order, and **the first match wins**:

| Rule | Roughly when | Starts ticked? |
|---|---|---|
| Favourite | Always skipped | — |
| **Screenshot** | Photos says it's a screenshot | No |
| **Almost completely black** | Very dark on average, almost no bright pixels (or MobileCLIP is ≥ 80% sure it's black, with no faces) | Yes |
| **Accidental shot** | Very low aesthetics, no faces, not a document, and very blurry or very dark | Yes |
| **Very blurry** | Extremely low sharpness and low aesthetics | Yes |
| **What's in it** (§12) | Screen photo, receipt, document, note, ticket/sign, saved image, food, plain surface, scenery | Some, when very sure and no faces |
| **Utility** | Apple's model flags it as a utility photo | No |
| **Blurry** | Low sharpness | Only if no faces and very low aesthetics |
| **Low quality** | Low aesthetics | Only if very low and no faces |

A pattern repeats throughout: **faces make Halcyon more careful.** A blurry photo of people goes to Maybe; a blurry photo of a wall can be pre-ticked.

### "You usually remove these": the habit rule

`HabitRule.swift` looks at your past answers. If, for one category (say "photo of a screen"), you've removed **at least 5** and kept **30% or fewer**, that category becomes a *habit*. Maybe suggestions in that category are then pre-ticked, with "· you usually remove these" added to the reason. Favourites, album photos and photos you've explicitly kept are never promoted.

### Ranking: "Most likely to delete"

`DeleteLikelihood.swift` gives each suggestion a score from 0 to 1, used only for **sorting**. It never decides what's ticked. Exact duplicates start at 0.97, black frames at 0.95, documents at 0.45, and so on. The score is then nudged by how sure the category match is, the aesthetics score, faces (lower), being in an album (lower) and habits (higher). Once Train has a model, the score becomes 60% your learned model and 40% the rules.

---

## 12. Understanding what's in a photo: MobileCLIP

How does Halcyon know a photo shows a receipt, without anyone labelling thousands of receipts? It uses a **CLIP**-style model.

> **CLIP** — a neural network trained on hundreds of millions of image–caption pairs from the internet, so that a picture and a sentence describing it produce *nearby* embeddings. **MobileCLIP-S2** is a small, fast version (from Apple's research) that runs comfortably on a Mac.

The approach is called **zero-shot classification**:

1. **Ahead of time** (once, by `scripts/make-semantic-prompts`), short descriptions are run through CLIP's *text* half, such as "a photo of a receipt", "a photo taken of a computer screen", "a plate of food" or "an ordinary photo of people and places". The resulting text embeddings are saved in `Resources/semantic-prompts.json`, which ships inside the app. The text half of the model doesn't ship at all.
2. **At analysis time**, each photo's *image* embedding is compared with every prompt's embedding using **cosine similarity** (are the two vectors pointing the same way?).
3. Those similarities go through a **softmax**, which turns them into probabilities that add up to 100%.
4. Probabilities are added up per category. If the best real category reaches **50%**, the photo gets that category. There's a deliberate "normal photo" competitor category, so ordinary photos don't get forced into a clutter category.

> **Zero-shot** — the model was never trained on "Halcyon's categories". You describe a category in words and it can recognise it straight away.

> **Cosine similarity** — a measure of how similar two vectors are, from −1 (opposite) to 1 (identical direction). Both vectors are *normalised* to length 1 first, so it's simply a multiplication-and-sum (a *dot product*).

> **Softmax** — a formula that turns a list of scores into probabilities. Higher scores get disproportionately more of the total. A *temperature* setting controls how decisive it is.

The categories are: screen, receipt, document, note, ticket or sign, saved image (memes, wallpapers), food, plain surface, scenery, plus "black" (used only by the dark rule) and "normal".

Important detail: the prompts file records which model made it. If the loaded image model is different, the classifier refuses to load, because embeddings from two different models can't be compared. That's why "what's in the photo" categories need the built-in model.

---

## 13. Learning your taste

This is the most involved part of Halcyon. The idea is that every time you make a choice, Halcyon records it as a **label**, and from those labels it builds a small personal model that predicts what *you* would do.

> **Machine learning (supervised)** — instead of writing rules by hand, you give the computer examples with the right answers (*labels*) and it finds a rule that fits them. Here, the examples are your photos and the answers are "keep" or "remove".

### 13.1 Where labels come from

| You… | Label recorded | Weight |
|---|---|---|
| Answer a card in **Train** (keep / remove) | keep or remove | **1.0** |
| Pick the better of two photos in Train | pair: winner beats loser, *and* the loser is labelled remove | 1.0 |
| Press **S** (swap keeper) in the photo viewer | pair: new keeper beats old one | 1.0 |
| Untick a pre-ticked suggestion, then delete the rest | keep | 0.5 |
| Delete a clutter or learned suggestion | remove | 0.5 |
| Delete a duplicate | pair: keeper beats deleted copy | 0.25 |
| Delete both copies with **Delete both** | remove for each | 0.5 |
| Unmark a photo in Train's marked list | keep | 0.5 |

**Weights** reflect how deliberate the choice was. A Train answer is you directly saying "remove this". Deleting a duplicate only *implies* the kept one was better.

**Why snapshot the features?** When you label a photo, Halcyon saves that photo's numbers (its *features*) alongside the label, in `labelFeatures` and `pairLabels`. Once a photo is deleted, it can't be re-analysed, but the model still needs it as a training example.

### 13.2 What the model looks at: the feature vector

`PreferenceFeatures.swift` describes each photo as **526 numbers**:

- **512**: the MobileCLIP embedding (what's in it).
- **11**: quality: sharpness (on a log scale), brightness, dark and bright fractions, aesthetics, utility flag, faces (capped at 5), eyes closed, face quality, and "missing" flags.
- **3**: screenshot or not, edited or not, megapixels (log scale).

> **Feature** — one measurable input to a model. **Feature vector** — all of a photo's features in one list. **Feature engineering** — choosing and transforming features (like using a logarithm so a 48 MP photo isn't treated as wildly different from a 12 MP one).

Each snapshot records a **feature version**. If the layout ever changes, or you switch to a different image model, old snapshots are ignored rather than mixed up. Each image model gets its own version, so switching back to a model brings your earlier answers back.

### 13.3 The two models

**Single model**, "would you remove this photo?" (`SingleModel`):
a **logistic regression** trained on all keep and remove labels. For any photo it outputs **P(remove)**, a probability from 0 to 1.

**Pair model**, "which of these two would you keep?" (`PairModel`):
a **Bradley–Terry** model. It's also a logistic regression, but trained on the *difference* between two photos' features: winner minus loser → 1, loser minus winner → 0. It outputs **P(A is better than B)**.

> **Logistic regression** — one of the simplest and most dependable ML models. It gives each feature a *weight* (how much it pushes toward "remove"), adds them up, and squashes the total through an S-shaped *sigmoid* curve into a probability between 0 and 1. It's fast to train and hard to break with small amounts of data.

> **Regularisation (L2)** — a penalty for large weights. With few examples, a model can latch onto coincidences and *overfit*: memorise your 30 answers instead of learning your taste. Regularisation keeps it modest. Halcyon uses strength λ = 1.

> **Standardisation** — rescaling each feature so it has average 0 and spread 1 before training, so features measured in big units don't drown out small ones.

> **L-BFGS** — the optimisation method used to find the best weights. It's an efficient "walk downhill on the error surface" algorithm. Halcyon's is hand-written and deterministic.

> **Bradley–Terry model** — a classic way to learn rankings from head-to-head results (originally sports). Each photo effectively gets a hidden "strength", and the model learns which features make a photo stronger.

### 13.4 Gates: when Halcyon trusts its model

A model trained on 6 answers shouldn't be pre-ticking your photos. So the model's influence unlocks in stages (`PreferenceThresholds`):

| Stage | Requirement | What it unlocks |
|---|---|---|
| A model exists | ≥ 5 keeps and ≥ 5 removes (any source) | Train shows the most *uncertain* photos (see below) |
| **Learned suggestions** | ≥ 20 keeps and ≥ 20 removes **from Train** | New **Maybe** suggestions where P(remove) ≥ 0.65 |
| **Qualified (auto-tick)** | ≥ 50 / 50 Train answers **and** passes a cross-validation test | Pre-ticks at P(remove) ≥ 0.85; promotes Maybe clutter; demotes ticked clutter at P(remove) ≤ 0.20 |
| **Pair model active** | ≥ 20 deliberate pair choices | Helps choose keepers when ≥ 75% confident |

The qualification test uses **5-fold cross-validation**:

1. Split your answers into 5 equal parts, keeping the keep/remove mix balanced in each part.
2. Five times over, train on 4 parts and test on the 5th part, which the model hasn't seen.
3. Look only at the test predictions where the model said "≥ 90% remove".
4. If there are at least 10 of those and **at least 95% were right**, the model is *qualified*.

> **Cross-validation** — a way to measure how well a model works on *new* data, by repeatedly hiding part of what it knows and checking its guesses against it. It's the honest version of "how accurate is it?".

> **Precision** — of the photos the model said "remove", what fraction you actually removed. Halcyon cares about precision more than anything else, because a wrong pre-tick could cost you a photo you wanted.

Photos you've explicitly kept (your latest label is "keep") are **protected**: never suggested or promoted by the learned model.

### 13.5 Keeping the model fresh

`PreferenceService` trains once at launch, then listens to the database's `labelsDidChange` stream. When labels change, it waits **1 second** for things to settle, then retrains in the background. Rapid answers in Train trigger one retrain, not twenty. This waiting is called **debouncing**. Each new model gets a **generation** number. If Halcyon has learned since your last Analyse, Clean Up shows a note suggesting you re-run it.

> **Debounce** — wait until a burst of events has stopped before reacting, so a flurry of changes triggers one action instead of many.

> **Snapshot (immutable)** — each trained model is wrapped in a `PreferenceSnapshot` that never changes after it's made. An analysis that started with generation 7 keeps using generation 7, even if 8 arrives mid-run, so results are consistent.

### 13.6 The Train screen

`TrainModel` shows one of two kinds of **cards**:

- **Single card**: one photo. **←** or **D** = remove, **→** or **K** = keep, **Space** = skip.
- **Pair card**: two similar photos (embedding cosine ≥ 0.85). **←** keeps the left one and removes the right one; **→** does the opposite. **K** keeps both, **D** removes both.

**Which photo comes next?** Without a model, it's random. With one, 70% of the time Train picks the photo the model is *least sure about* (P(remove) closest to 0.5), because that's the answer that teaches it the most. This is a well-known idea called **active learning**. The randomness uses a small seeded generator (SplitMix64), so tests can reproduce the exact card order.

A "remove" in Train doesn't delete anything. It **marks** the photo. Marked photos collect in **Delete marked…**, where you review them and delete them in one go, with the same live re-check and macOS dialog as everywhere else. Favourites can't be marked. ⌘Z in Train undoes your last answer, including removing its labels and marks.

---

## 14. Reviewing and deleting

### The Clean Up screen

`CleanUpModel` turns the suggestions into three tabs:

- **To delete**: suggestions that are ticked.
- **Maybe**: suggestions that aren't ticked.
- **Kept**: suggestions you moved here. These are saved in the database's `kept` table and won't be suggested again (until you reset them in Settings, or the photo is edited).

Suggestions from the same duplicate group stay together, next to their keeper. You can filter by kind and sort by *Most likely to delete*, *Newest* or *Oldest*.

Keyboard: arrows move the selection, and the grid scrolls to follow it. **D** / **M** / **K** move the selected photo to To delete / Maybe / Kept. **Space** opens the full-screen viewer. In the viewer, **←/→** step through, **S** swaps which copy is kept, **B** queues both copies (**Delete both**), and **Esc** closes.

### What actually happens when you press Delete

`deleteTicked()` is the most defensive code in the app:

```
1. Collect the ticked items (in the current filter), excluding Kept.
2. Ask Photos for FRESH info on them and their keepers.        ← live re-check
3. For each item, skip it if:
     • it no longer exists, or
     • it became a favourite since the analysis, or
     • it was added to an album since the analysis, or
     • its keeper no longer exists, or
     • its keeper is ALSO being deleted (unless you chose "Delete both").
   Tell you how many were skipped, and why.
4. Snapshot the features of everything involved (needed for learning; see §13.1).
5. Ask Photos to delete the safe items → macOS shows its confirmation dialog.
     • You click Cancel → nothing happens.
     • You confirm      → items go to Recently Deleted.
6. Only for items Photos CONFIRMS were deleted, record labels:
     • clutter or learned → "remove"
     • duplicate          → "keeper beats this copy"
     • Delete both        → "remove" for each
   Photos you deliberately unticked → "keep", and they move to Kept.
```

> **Time-of-check to time-of-use (TOCTOU)** — a classic bug where you check something, then act on it later after it has changed. The analysis might be an hour old. Step 2 re-checks right before acting, closing that gap as far as possible.

> **Fail safe** — when something goes wrong or is uncertain, choose the outcome that does the least harm. Throughout Halcyon, uncertainty means "don't delete" or "put it in Maybe". Label writes are *best effort*: if saving a label fails, your delete still goes ahead, because learning is never allowed to block your action.

---

## 15. Undo

Press **⌘Z** to undo the last review action in whichever section is showing. Ticking, moving between tabs, Keep all, Delete both and Swap can all be undone.

How it works: before each action, the model saves a **checkpoint**, a copy of the whole review state (suggestions, what's ticked, keepers, the kept list, Delete-both pairs). Undo pops the latest checkpoint and puts everything back. It also puts the database back: re-adding or removing photos from the `kept` table, and deleting a swap's labels so Halcyon "unlearns" it.

> **Memento pattern / snapshot undo** — saving full copies of the state, rather than writing an "opposite" for every action. It's simpler and harder to get wrong, at the cost of some memory, so the history is capped: the last 100 actions in Clean Up and Videos, and the last 20 answers in Train.

The undo history is cleared after **Analyse** (the suggestions are brand new) and after a real **Delete**: once the photos are gone, the old state no longer makes sense. To bring deleted photos back, use Recently Deleted in Photos.

---

## 16. Videos

Videos follow the same shape as photos (pipeline → rules → review), but analysing a video is far more expensive, so the pipeline (`VideoKit/VideoPipeline.swift`) is designed to look *inside* as few videos as possible.

### Two phases

1. **Posters (all videos, 4 at a time).** Analyse just the cover frame: feature print, dHash, quality and embedding. This is cheap.
2. **Sampling (only candidates, 3 at a time).** Fetch a low-quality copy and analyse **4 frames** from inside it. Only these videos qualify:
   - very short (≤ 5 seconds) or long (≥ 30 seconds), or
   - with a "look-alike neighbour": another video within **15 minutes** whose poster is similar.

   Each fetch has a **15-second timeout**.

> **Timeout** — giving up on an operation that takes too long, so one stuck iCloud download can't stall everything.

> **Circuit breaker** — after **3 iCloud fetches in a row fail**, the run stops asking iCloud for the rest of that run and treats the remaining videos as poster-only. This pattern stops a struggling system from being hammered with requests that will also fail. One success resets the count.

Results are cached like photos (table `videoAnalysis`). A timed-out sample is *not* cached, so it's retried next time. An unreadable video *is* cached as poster-only, so it isn't retried forever.

### The video rules (first match wins)

| # | Rule | Starts ticked? |
|---|---|---|
| 1 | **Exact duplicate**: same length (within 0.05 s), same date (within 1 s), near-identical frames | Yes, if the frames were checked; otherwise Maybe "(not checked inside)" |
| 2 | **Accidental recording**: ≤ 5 s, ≥ 60% bad frames (dark, blurry, black or plain), no faces | Yes |
| 3 | **Screen recording** | No |
| 4 | **Takes**: within 15 minutes of each other with similar frame sequences. Keeps the best one (good faces → sharper → fewer bad frames → longer → earlier). | No |
| 5 | **Long and boring**: ≥ 30 s, and little changes between frames or most frames are bad | No |
| 6 | **Likely takes**: like 4, but judged on posters only | No |
| 7 | **Very short clip**, or a **dark or blurry poster** | No |

Favourites are never suggested and are always the keeper; album videos are never ticked. Notice how few video rules pre-tick: videos are often precious, so Halcyon leans heavily on Maybe.

### Largest videos

The **Largest** tab simply lists every video by file size, so you can free the most space quickly. **D** toggles a video for deletion and **Space** plays it. It uses the same delete flow, with the same re-check.

---

## 17. Settings, diagnostics and models

### Settings

- **Download previews from iCloud when needed** (on by default). Off means only previews already on this Mac are analysed, so iCloud-only photos show up as "unavailable".
- **Image model**: choose MobileCLIP (built in) or a model you've installed (below).
- **Reset kept photos**: lets everything you moved to Kept appear in results again.
- **Export diagnostics…**: see below.

### Diagnostics export

This saves the last analysis to a folder you choose, so you (or a developer) can see *why* each photo was or wasn't suggested:

- `report.csv`: one row per analysed photo, with every score and decision.
- `videos.csv`: the same for videos.
- `timings.txt`: how long each phase took.
- Small thumbnails.

Nothing is sent anywhere; the files simply appear in that folder.

### Plugging in a different image model

Halcyon's image model is swappable. A model is a folder in `…/Application Support/Halcyon/Models/` containing a compiled Core ML model (`.mlmodelc`) and a `manifest.json` describing it (its name, how many numbers it outputs, image size). `ModelCatalog` finds valid folders; `ModelSetup` loads your choice at launch. It checks the model in the background, and if it's broken, falls back to the built-in model next launch and explains why in Settings.

> **Plug-in architecture** — the app defines an interface (`ImageEmbedder`: "give me an image, I'll give you a vector"), and anything that fulfils it can be dropped in without changing the rest of the code.

Each model learns separately (see §13.2), and the "what's in it" categories only work with the built-in model (see §12).

---

## 18. Concurrency

Halcyon does a lot of slow work: reading previews, running neural networks, reading files and talking to a database. Doing it all on the main thread would freeze the app. Doing it carelessly in parallel causes crashes and corrupted data. This section explains how the app stays both fast and safe.

> **Concurrency** — doing several tasks at overlapping times. **Parallelism** — literally at the same instant, on different CPU cores. Halcyon uses both.

### Swift's tools

- **`async`/`await`**: a function marked `async` can *pause* while waiting (for a download, say) without blocking a thread. `await` marks the pause points. It reads like normal step-by-step code.
- **Tasks**: a unit of asynchronous work. Tasks can be **cancelled**: pressing Cancel in Clean Up cancels the analysis task, and every step checks `Task.checkCancellation()` and stops cleanly.
- **Task groups**: run many child tasks and collect their results. Used by `boundedMap` to process 4 photos at once.
- **Actors**: `AnalysisPipeline` and `VideoPipeline` are *actors*. An actor is an object that handles one request at a time, so its internal data can never be changed by two threads at once.
- **`@MainActor`**: the screen models run on the main thread, because they drive the UI.
- **`Sendable`**: Swift 6 checks at compile time that only thread-safe data crosses between threads. Many bugs that would otherwise be random crashes become compile errors.

> **Data race** — two threads touching the same data at the same time, with at least one writing. The result is unpredictable corruption. Swift 6's *strict concurrency checking* proves at build time that Halcyon has none.

### The trap Halcyon specifically avoids

Swift runs async code on a small shared **cooperative thread pool**, roughly one thread per CPU core. Apple's Vision framework, however, **blocks** the thread it's called from while it works. If Vision calls tied up every pool thread, nothing else could run, not even the code Vision is waiting for. That's a **deadlock**.

The fix is `VisionWorker`: it runs all Vision and Core ML work on its **own** separate queue (an `OperationQueue`, 4 at a time). Async code hands work over and `await`s the result, so the shared pool stays free. The database works the same way: GRDB uses its own queue, and Halcyon calls its `…Async` methods, which pause instead of blocking. Listing the Photos library is also moved off the pool.

> **Deadlock** — two or more parts of a program each waiting for the other, forever. The app freezes with no error message.

> **Continuation** — the bridge between old-style "call me back when done" code (like Vision's queue) and `async`/`await`. Halcyon's `Job` and `Gate` helpers make sure each continuation is resumed **exactly once**, whether the work finishes or is cancelled first. Resuming twice crashes; never resuming hangs forever.

---

## 19. Building, testing and shipping

### Building

- **XcodeGen** generates the Xcode project from `project.yml`. The `.xcodeproj` itself isn't stored in git, which avoids painful merge conflicts. Run `xcodegen generate` after changing `project.yml`.
- **The model**: `scripts/fetch-models.sh` downloads MobileCLIP into `Models/` (ignored by git because it's large). A build step compiles it with `coremlc` and copies it into the app. Without it, the app still builds; Train just says the model is missing.
- **Signing**: `Config/Signing.xcconfig` (plus a private, git-ignored `Local.xcconfig`) configures code signing.
- **App icon**: `scripts/make-icon.py` renders the logo (`design/logo/bird5/halcyon-logo.svg`) at every macOS icon size.

> **Code signing** — a cryptographic signature proving who built the app and that it hasn't been tampered with since. macOS checks it before running the app.

### Testing

All the logic lives in HalcyonCore precisely so it can be tested without a real Photos library or UI. Run `swift test` inside `Packages/HalcyonCore`.

- **9 test targets** (one per module) with dozens of test files.
- **`FakePhotoLibrary`** stands in for Photos. Tests can create a library with exactly the photos they need, make an item "become a favourite" between analysis and delete, or make a delete fail.
- **Fixture images**: generated test pictures (black frames, blurred patterns, near-copies) with known answers.
- **In-memory databases** (`":memory:"`) make each test start from a clean slate.

> **Unit test** — a small automated check that one piece of code does what it should ("choosing left in Train marks the right photo for removal"). Tests run in seconds and catch regressions.

> **Test double / fake** — a stand-in for a real dependency, used in tests. It's possible here because of the `PhotoLibrary` protocol and dependency injection (§4).

> **Regression** — something that used to work and broke after a change. A good test suite catches regressions before you do.

> **TDD (test-driven development)** — Halcyon was built test-first: write a test describing the desired behaviour, watch it fail, then write the code that makes it pass. Every feature therefore arrives with proof that it works.

### How it was built

The work was done in milestones, each with a design spec and an implementation plan in `docs/superpowers/`:

| Milestone | Added |
|---|---|
| M0–M1 | Project setup, Photos access, exact and near duplicates |
| M2 | Clutter and quality signals |
| (between) | Results tabs, review tools, swap and Delete both, "what's in it" categories |
| M3 | Train and the preference models |
| M4 | Videos |
| M5 | Polish: performance, timings, swappable image model, animations, ⌘Z |

### Sharing the app

The app is signed with a development certificate, not notarised by Apple. To give it to someone you trust, make a release build and zip it; they open it via **System Settings → Privacy & Security → Open Anyway**. Distributing it widely would need a paid Apple Developer account (Developer ID signing plus Apple's notarisation).

> **Notarisation** — Apple scanning your app for malware and issuing a "ticket", so macOS opens it without warnings on any Mac.

---

## 20. Glossary

| Term | Meaning |
|---|---|
| **Active learning** | Asking about the examples the model is least sure of, so each answer teaches it the most. |
| **Actor** | A Swift object that processes one request at a time, so its data is never touched by two threads at once. |
| **Asset** | One item in Photos: a photo or video. |
| **async / await** | Swift syntax for code that can pause while waiting, without blocking a thread. |
| **Bradley–Terry model** | A model that learns "A beats B" preferences from head-to-head comparisons. |
| **Cache** | A saved result reused to avoid recomputing it. |
| **Cache invalidation** | Deciding when a cached result is out of date. |
| **Checkpoint** | A saved copy of state that undo can restore. |
| **Circuit breaker** | Stop calling a failing service after several failures in a row. |
| **CLIP / MobileCLIP** | A neural network that maps images and text into the same embedding space. |
| **Code signing** | A cryptographic signature proving who built an app. |
| **Concurrency** | Doing several tasks at overlapping times. |
| **Continuation** | A bridge between callback-style code and async/await; must be resumed exactly once. |
| **Cooperative thread pool** | The small set of threads Swift uses to run async code. |
| **Core ML** | Apple's framework for running ML models on-device. |
| **Cosine similarity** | How closely two vectors point the same way, from −1 to 1. |
| **Cross-validation** | Testing a model on data it hasn't seen by rotating which part is held out. |
| **Data race** | Two threads touching the same data at once; causes corruption. |
| **Deadlock** | Parts of a program waiting on each other forever. |
| **Debounce** | Wait for a burst of events to stop before reacting. |
| **Dependency injection** | Passing a component the things it needs, instead of it creating them. |
| **Deterministic** | Same input, same output, every time. |
| **dHash** | A 64-bit perceptual hash comparing neighbouring pixel brightness. |
| **Embedding** | A vector from a neural network where similar meaning means nearby vectors. |
| **Entitlements** | The permissions a sandboxed app is granted. |
| **Fail safe** | When unsure, choose the least harmful outcome. |
| **Feature / feature vector** | Measurable inputs to a model / all of them in one list. |
| **Feature print** | Vision's vector description of how an image looks. |
| **GRDB** | The Swift library Halcyon uses to talk to SQLite. |
| **Hamming distance** | How many bits differ between two binary numbers. |
| **Heuristic** | A practical rule of thumb. |
| **Index (database)** | A structure that makes certain lookups fast. |
| **L-BFGS** | An efficient optimisation algorithm used to train the models. |
| **Label** | Your recorded answer (keep/remove, or A better than B). |
| **Layered architecture** | Modules arranged in layers that only depend downward. |
| **Logistic regression** | A simple model that turns weighted features into a probability. |
| **Main thread** | The thread that draws the UI; must never be blocked. |
| **Migration** | A versioned step that upgrades the database structure. |
| **Module / package** | A named unit of compiled code that others import. |
| **Notarisation** | Apple's malware scan that lets an app open without warnings. |
| **Observable** | A model whose changes automatically redraw the UI. |
| **Overfitting** | A model memorising its examples instead of learning the pattern. |
| **Perceptual hash** | A fingerprint that stays similar under resizing or recompression. |
| **Pipeline** | A chain of processing stages. |
| **Plug-in architecture** | Swappable parts behind a shared interface. |
| **Precision** | Of the items predicted "remove", the share that truly were. |
| **Protocol** | Swift's interface: a promise of methods without an implementation. |
| **Race condition** | A bug that depends on which of two events happens first. |
| **Regression** | Something that used to work and broke. |
| **Regularisation** | A penalty that keeps a model's weights small, to avoid overfitting. |
| **Sandbox** | macOS's security cage around an app. |
| **Sendable** | Swift's marker for data that's safe to pass between threads. |
| **Separation of concerns** | Each part of the code has one job. |
| **Serialized** | Forced to run one after another. |
| **SHA-256** | A cryptographic hash; identical only for identical files. |
| **Sigmoid** | The S-shaped curve that maps any number to 0–1. |
| **Softmax** | Turns a list of scores into probabilities that sum to 1. |
| **SQLite** | A small, single-file database engine. |
| **Standardisation** | Rescaling features to average 0 and spread 1. |
| **State** | The data describing what's going on right now. |
| **Struct (value type)** | Data that's copied when passed, not shared. |
| **SwiftUI** | Apple's declarative UI framework. |
| **TDD** | Test-driven development: write the failing test first. |
| **Test double / fake** | A stand-in for a real dependency in tests. |
| **Threshold** | A cut-off number used by a rule. |
| **Timeout** | Giving up on an operation that takes too long. |
| **TOCTOU** | Time-of-check to time-of-use: acting on information that changed since it was checked. |
| **Union-find** | A fast structure for grouping connected items. |
| **Unit test** | An automated check of one small piece of behaviour. |
| **Vector** | A list of numbers. |
| **Vision** | Apple's image-analysis framework. |
| **XcodeGen** | A tool that generates the Xcode project from `project.yml`. |
| **Zero-shot classification** | Recognising categories described in words, without training on them. |
