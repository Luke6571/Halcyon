# Halcyon logo: usage guide

**The idea.** One unbroken line. It enters as a restless wave and rings down until it is still, and in settling it draws a kingfisher, the *halcyon*: chaos to calm, the way Halcyon turns a messy shoot into the keepers. The straight beak is the decisive pick.

## The parts
| File | Use |
|---|---|
| `halcyon-symbol.svg` | The mark on its own, 64 px wide and up |
| `halcyon-symbol-small.svg` | Small-size cut (one spike + head) for 16–48 px, favicons, menu bar |
| `halcyon-horizontal.svg` | Default lockup: website header, README, documents |
| `halcyon-stacked.svg` | Square-ish spaces: splash screens, social posts, packaging |
| `halcyon-wordmark.svg` | Name only, where the mark is already present nearby |
| `halcyon-symbol-on-dark.svg`, `halcyon-symbol-small-on-dark.svg` | On dark blue or near-black: the calm end turns light instead of navy |
| `halcyon-horizontal-white.svg`, `export/*/…-white.svg` | Reversed, one colour, on photos or dark colour |
| `export/*/…-black.svg`, `…-mono-14256a.svg` | One colour: print, engraving, fax-grade uses |
| `halcyon-app-icon.svg` (+ `-small`, `-dark`) and `AppIcon.appiconset/` | macOS app icon (light tile; dark alternative) |
| `export/symbol/` | Web icon set: favicon.ico/svg, apple-touch, PWA icons, `site.webmanifest`, `head-snippet.html` |

The wordmark is custom lettering drawn with the same round-capped line as the bird (no font licence needed). Cap height : stroke = 100 : 13.

## Colour
The line runs as a gradient from tail to beak, always in this order: restless purple → eternal blue → royal blue → dark navy. Never reverse it: the calm end is always at the beak.

| Name | HEX | RGB | CMYK (approx.) | Role |
|---|---|---|---|---|
| Restless purple | `#A08BF2` | 160 139 242 | 34 / 43 / 0 / 5 | start of the wave (tail) |
| Eternal blue | `#2F8CF0` | 47 140 240 | 80 / 42 / 0 / 6 | the settling back and breast |
| Royal blue | `#1E5BC6` | 30 91 198 | 85 / 54 / 0 / 22 | crown and head |
| Dark navy | `#14256A` | 20 37 106 | 81 / 65 / 0 / 58 | beak tip, eye, wordmark, dark tiles |
| Deep night | `#0B1433` | 11 20 51 | 78 / 61 / 0 / 80 | dark backgrounds |

CMYK values are a naive conversion. Proof on press, and match a Pantone with the printer before any spot-colour job. Where a gradient cannot be reproduced (embroidery, stamping, one-colour print), use the dark navy or the black one-colour version.

## Clear space
Keep a margin of at least **x** on every side, where x = the height of the bird's head (crown to the bottom of the beak). In the horizontal lockup x is roughly the wordmark's x-height. Nothing — text, edges, other logos — enters that space.

## Minimum sizes
- Full symbol: **64 px** wide on screen / 18 mm in print. Below that, switch to `halcyon-symbol-small.svg`.
- Small cut: down to **16 px** (favicon) / 6 mm.
- Horizontal lockup: **120 px** wide / 30 mm. Below that, use the symbol alone.

## Backgrounds
- White and light neutrals: the standard gradient (navy beak).
- Dark blue, near-black: the *on-dark* versions (light beak, light eye), or white one-colour.
- Photos: white one-colour on a calm, dark area only.
- Mid-tone or busy colour: one-colour navy or white, whichever has more contrast.

## Don't
- Don't redraw, re-space or substitute a font for the wordmark.
- Don't reverse the gradient, add colours, or put purple on the head.
- Don't add shadows, glows, outlines or 3D effects.
- Don't stretch, rotate or mirror the bird (it must fly left-to-right, chaos to calm).
- Don't cut off the wave, or use the full symbol below 64 px.
- Don't put the navy-beak version on dark blue: the beak disappears.

## Source
Everything regenerates from code: `kit.py` (this folder) builds every SVG from `../bird5/wave_bird.py`. Edit there, rerun, then re-export:
```
python3 kit.py
python3 ~/.claude/skills/logo-design/scripts/export_variants.py halcyon-symbol.svg --mono "#14256A" --icon-bg "#14256A" --favicon-source halcyon-symbol-small.svg --web-icons --out-dir export/symbol
```

## Before public launch
- Run a trademark search ("Halcyon" + bird marks, software classes). Nothing here is a clearance.
