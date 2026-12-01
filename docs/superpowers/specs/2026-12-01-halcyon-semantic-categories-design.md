# Halcyon: what-the-photo-shows categories (design)

## Intent and why
The user reports that easy trash is either missed or left in Maybe:
- mediocre food photos;
- ugly scenery;
- clearly black frames;
- random background or wallpaper images;
- photos of their iPad.

Today's clutter rules measure only quality (sharpness, brightness, Apple's quality score, Apple's single "utility" flag), so a sharp, well-lit photo of a screen or a wallpaper looks fine. They also said Train answers barely change the next Analyse.

This change teaches Halcyon *what* a photo shows. It uses the text half of MobileCLIP: photo embeddings, already cached since M3, are compared with short descriptions. The training effect also becomes visible per category.

## Decided by the user
- **Use MobileCLIP's text half.** The user approved the download: `mobileclip_s2_text.mlpackage`, same Apple repo and revision `3e0a7bfb9fe83da8a3efaa3fd8f7df24214bb947`, plus OpenAI CLIP's `bpe_simple_vocab_16e6.txt.gz` at commit `a1d071733d7111c9c014f024669f959182114e33`.
- **Categories: all of the proposed ones.**
- **Claude decides** which categories may go straight to To Delete.
- The user agreed to Claude viewing thumbnails from a diagnostics export, to calibrate.

## Verified (2026-12-01, on the user's M1)
- **Text model I/O:** the text model takes `text` (Int32 1×77 token ids) and outputs `final_emb_1` (Float32 1×512).
- **Tokenizer:** a Python port of CLIP's BPE tokenizer matches CLIP (`"a photo of a cat"` → 49406, 320, 1125, 539, 320, 2368, 49407).
- **Zero-shot sanity check** (softmax at temperature 100 over 8 prompts):
  - two macOS wallpapers → "a desktop wallpaper" (0.68, 0.99);
  - a synthetic black frame → "a black photo" (1.00).
- **Checksums (SHA-256):**
  - text `weight.bin` `8e8d5454f104b6cbb58d98bf11e038ff1f1943599efea111260a832f094cd0ce`
  - `model.mlmodel` `b8651b6d030bae419a9548b41c8fae11f96b59cfa21b6e532a4c4434522b4b80`
  - `Manifest.json` `ea6a189d82fee2ee36eadb99022cda66a7f6b50a4bf9cc1d9541c7ea3b4242a0`
  - vocab `924691ac288e54409236115652ad4aa250f48203de50a9e4722a6ecd48d6804a`

## Goals
1. **New categories,** each shown with its own reason, badge and filter:
   - **Photo of a screen:** iPad, phone, monitor, TV, laptop.
   - **Receipt**
   - **Document:** paper document, form, printed page.
   - **Whiteboard or handwritten note**
   - **Ticket or sign:** parking sign, parking ticket, label.
   - **Saved image:** wallpaper, graphic, meme, illustration, or downloaded image.
   - **Food**
   - **Plain surface:** wall, floor, ceiling, carpet, empty sky, plain table.
   - **Scenery shot:** an unremarkable landscape or street. Always Maybe, only when Apple's quality score is also below 0.
2. **Black frames caught reliably.** "Almost completely black" also fires when MobileCLIP says "a black photo" with probability ≥ 0.80 and mean brightness < 0.15, so a timestamp or a small light no longer lets a black frame escape.
3. **Training visibly helps, per category ("your habit").**
   - Once the user has removed at least 8 photos of a category and kept at most 1 in 5 of the labelled photos in it, Maybe items of that category start ticked.
   - The reason gains " · you usually remove these".
   - Labels from Train and from Clean Up both count.
   - Favourites and album photos are still never ticked.
4. **Diagnostics export** gains the top category and its probability for every photo, for calibration.

## Straight to To Delete (Claude's call)
These are ticked automatically only when the photo is not in an album and not a favourite:
- **Black frame** (goal 2).
- **Photo of a screen** with probability ≥ 0.85 and no faces.
- **Plain surface** with probability ≥ 0.85, no faces, and Apple's quality score below 0.

Everything else starts in Maybe until the habit rule in goal 3 promotes it. Food and scenery are the most subjective, so they never start ticked without the habit rule.

## Non-goals
- User-defined categories typed into the app (this would need the text model at runtime).
- Videos (M4).
- Changing duplicate detection.

## Anti-goals
- Any network use at runtime.
- Ticking favourites or album photos.
- A category overriding duplicate handling: duplicate-group members are still excluded from clutter.
- Slowing Analyse noticeably. Scoring is a 512-wide dot product against about 60 prompt vectors per photo.

## Approaches
- **A. Pre-compute the description vectors at build time and ship them as a small file (chosen).**
  - A build-time script tokenises the descriptions and runs the text model once.
  - The result, about 60 vectors of 512 numbers, is committed as JSON and loaded by the app.
  - The app never loads the 129 MB text model, and the code stays small.
- B. Ship the text model and tokenizer in the app. This allows typed categories later, but adds 129 MB to the app, a Swift BPE tokenizer, and runtime cost. Not needed now.
- C. Train a classifier per category on the user's labels. That needs many labels per category before it does anything, and the habit rule (goal 3) gets most of the benefit cheaply.

## Design
- **Descriptions:**
  - Each category has 3–8 descriptions, e.g. "a photo of an iPad screen" and "a photo of a computer monitor".
  - There are also about 20 "normal photo" descriptions (people, pets, friends, family, travel landmark, nice landscape, artwork…) that compete against them, so ordinary photos don't get forced into a category.
  - Probabilities are softmax at temperature 100 over all descriptions, summed per category.
  - The top category wins if its probability is ≥ 0.50 (the Maybe threshold).
- **Where the scoring lives:** a pure `SemanticClassifier` in Recommender takes an embedding and returns `(category, probability)?`. The prompt vectors load from a bundled `semantic-prompts.json`; if the file is missing, the classifier returns nil and clutter behaves as in M2/M3.
- **Order of clutter rules (first match wins):**
  1. dark (old rule or the new black rule)
  2. accidental
  3. very blurry
  4. screenshot
  5. **semantic category**
  6. utility
  7. blurry
  8. low quality

  A semantic match replaces Apple's generic "utility" with a precise reason.
- **Reasons:** for example "Photo of a screen", "Receipt", "Saved image (wallpaper, meme, graphic)", "Food photo", "Plain surface", "Scenery shot". Each may add " · in an album", " · you usually remove these" or " · blurry".
- **Filter bar** (fixed width, as now): All · Duplicates · Screens · Documents · Saved images · Food & scenery · Blurry & dark · Other.
- **Habit rule:**
  - Computed when Analyse runs, from the latest label per photo, counted by each labelled photo's semantic category.
  - The category of a labelled photo is computed from its stored snapshot's embedding, the first 512 values.
- **Build:**
  - `scripts/fetch-models.sh` also fetches and verifies the text model and vocab.
  - A new `scripts/make-semantic-prompts` (a Python tokenizer plus a Swift embedder) writes `App/Resources/semantic-prompts.json`. That file is committed, so a normal build never needs the text model.

## Constraints
macOS 15+, Swift 6, all scoring on the device, no new runtime downloads, the existing safety rules, and the existing test style.

## Left to the builder
- The exact description wording (iterated against the user's November export).
- JSON layout.
- Badge symbols.
- Calibrating the 0.50 / 0.80 / 0.85 starting thresholds on the export.

## Builder-check answers (Claude's calls)
1. **Quality gates.**
   - Food and Scenery are suggested only when Apple's quality score is below 0.3 and below 0.0 respectively, because the user's complaint is *mediocre* food and *ugly* scenery.
   - Receipt, Document, Whiteboard/note, Ticket/sign, Saved image and Screen have no quality gate. What they show is the reason.
   - All starting values are calibrated on the export.
2. **Missing data.**
   - No embedding (no embedder, or the embed failed) → no semantic category; M3 behaviour.
   - Nil `QualitySignals` → no semantic category either: "no faces" and the quality gates can't be checked, so we fail safe.
   - `ClutterClassifier.classify` gains an optional semantic-match parameter; the existing callers pass nil.
3. **Habit rule vs the learned adjustment.**
   - They're additive: either one can tick a Maybe semantic item.
   - The existing learned demotion can also untick an auto-ticked Screen, Plain surface or Black frame, when the model is qualified and p ≤ 0.20. The user's taste wins.
   - The habit rule never ticks favourites, album photos or protected keeps. It does not need the 50/50 qualification; that rule only gates learned suggestions.
4. **Habit counting.**
   - Ratio = kept / (kept + removed) ≤ 0.2, over the latest label per photo, with at least 8 removed.
   - A label is counted only if its snapshot is on the current feature version; others are skipped.
   - Labels whose photo has no category (below 0.50) count towards nothing.
5. **Calibration.** The export exists (commit 9094e4c), but the user hasn't run it yet. The plan ends with a calibration task: the user exports November, then Claude reviews report.csv and thumbnails and adjusts the prompts and thresholds in one place.
6. **Precedence.** Dark → accidental → very blurry → screenshot → semantic. A blurry screen photo therefore reads "Very blurry" and is ticked anyway. A screen photo with faces stays in Maybe.
7. **Prompt file pairing.** `semantic-prompts.json` records the image embedder ID (`mobileclip-s2-image@3e0a7bf`) and the prompt version. The classifier returns nil when the embedder ID doesn't match.
8. **Filter mapping:**

   | Filter | Categories |
   |---|---|
   | Screens | screenshot, screen |
   | Documents | receipt, document, whiteboard/note, ticket/sign, utility |
   | Saved images | saved image |
   | Food & scenery | food, scenery |
   | Blurry & dark | dark, veryBlurry, blurry, accidental |
   | Other | plain surface, low quality |
   | Learned | learned |
   | Duplicates | duplicates |

   That is 9 filters, so the bar scrolls sideways on narrow windows, as it does now.

## More to Delete (2026-12-01, user request)
The user asked for more photos to start in To Delete. Favourites are still never suggested, album photos are never ticked, a face in the photo keeps it in Maybe, and a learned "you often keep these" still unticks.
- Photo of a screen: ticked at ≥ 0.70 (was 0.85).
- Plain surface: ticked at ≥ 0.70 with quality score < 0.3 (was 0.85 and < 0).
- Saved image: ticked at ≥ 0.70 (was always Maybe).
- Food: ticked when quality score < 0 (Maybe below 0.3, as before).
- Scenery: ticked when quality score ≤ −0.3 (Maybe below 0, as before).
- Blurry: ticked when quality score ≤ −0.6. Low quality: ticked at ≤ −0.6.
- Near-duplicates: ticked within feature distance 0.25 and dHash 8 (was 0.20 / 6).
- Habit rule: 5 removes and at most 30% kept (was 8 and 20%).
- Learned suggestions: Maybe at p ≥ 0.65, ticked at p ≥ 0.85 when qualified (was 0.75 / 0.90).
Unchanged: receipts, documents, notes, tickets and screenshots stay Maybe; the dark, accidental and very-blurry rules.
