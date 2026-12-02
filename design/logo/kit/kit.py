"""Halcyon logo kit: symbol, small-size cut, wordmark, lockups and icon tiles, all from bird5/wave_bird.py.
Everything is one round-capped line: the bird (a damped wave that settles into a kingfisher) and the
custom monoline lettering share the same stroke language."""
import math, sys, os
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'bird5'))
import wave_bird as wb

PURPLE, ETERNAL, ROYAL, NAVY, DEEP = "#A08BF2", "#2F8CF0", "#1E5BC6", "#14256A", "#0B1433"
STOPS = [(0, PURPLE), (.45, ETERNAL), (.7, ROYAL), (1, NAVY)]
SW = 11                                  # bird stroke at master scale

def grad(gid, x1, x2, stops=STOPS):
    s = "".join(f'<stop offset="{o}" stop-color="{c}"/>' for o, c in stops)
    return f'<linearGradient id="{gid}" gradientUnits="userSpaceOnUse" x1="{x1}" y1="0" x2="{x2}" y2="0">{s}</linearGradient>'

# ---------- bird geometry (master coordinates, already including the original translate(-2 6))
def bird_paths(small=False):
    if small:
        # small-size cut: only the last swell of the wave, then the head and beak; heavier, simpler
        # one clear spike (a miniature of the b2 ring-down), then straight into the calm back
        out = wb.smooth(wb.resample(wb.cr([(90, 134), (98, 110), (108, 150), (121, 126), (138, 106), (156, 92),
                                            (172, 89), (184, 96), (192, 103)], n=40)), 3)
        wave = wb.resample(out, 1.0)
        beak = [(192, 103), (240, 119), (191, 119)]
        breast = wb.smooth(wb.resample(wb.cr([(191, 119), (183, 134), (170, 150), (152, 158), (138, 156)])), 8)
    else:
        wave, beak, breast = wb.build()
    d = wb.d_of(wave) + "".join(f" L{x} {y}" for x, y in beak[1:]) + " " + wb.d_of(breast).replace("M", "L", 1)
    pts = wave + beak + breast
    return d, pts

def bbox(pts, pad):
    xs = [p[0] for p in pts]; ys = [p[1] for p in pts]
    return min(xs) - pad, min(ys) - pad, max(xs) + pad, max(ys) + pad

def bird_group(small=False, ink="url(#hc-bird)", eye=NAVY, sw=None):
    ink = ink.replace('hc-bird', 'hc-bird-s') if small else ink
    d, pts = bird_paths(small)
    sw = sw or (15 if small else SW)
    er = 7.2 if small else 5.2
    g = (f'<g transform="translate(-2 6)"><path d="{d}" fill="none" stroke="{ink}" stroke-width="{sw}" '
         f'stroke-linecap="round" stroke-linejoin="round"/><circle cx="168" cy="105" r="{er}" fill="{eye}"/></g>')
    x0, y0, x1, y1 = bbox(pts, sw / 2)
    return g, (x0 - 2, y0 + 6, x1 - 2, y1 + 6)

# ---------- custom monoline wordmark "Halcyon" (cap height 100, x-height 70, round caps)
def wordmark_paths(sw=13):
    X = 70; B = 100; T = 0; XT = B - X; r = 34          # baseline 100, x-height top 30
    track = 15 + sw                                     # gap between glyph outlines
    glyphs, x = [], 0.0
    def add(d, w):
        nonlocal x
        glyphs.append((x, d)); x += w + track
    add(f"M0 {T} V{B} M58 {T} V{B} M0 52 H58", 58)                                     # H
    cy = B - r
    add(f"M{2*r} {XT} V{B} M{2*r} {cy} A{r} {r} 0 1 0 {2*r} {cy+0.01}", 2 * r)          # a (single storey)
    add(f"M0 {T} V{B}", 0)                                                               # l
    a0, a1 = math.radians(42), math.radians(318)                                         # c: open to the right
    cx = r
    add(f"M{cx + r*math.cos(a0):.2f} {cy - r*math.sin(a0):.2f} A{r} {r} 0 1 0 {cx + r*math.cos(a1):.2f} {cy - r*math.sin(a1):.2f}", 2 * r - 6)
    add(f"M0 {XT} L{r} {B-4} M{2*r} {XT} L{r*0.62:.1f} {B+34}", 2 * r)                  # y
    add(f"M{r} {cy-r} A{r} {r} 0 1 0 {r} {cy+r} A{r} {r} 0 1 0 {r} {cy-r}", 2 * r)     # o
    add(f"M0 {XT} V{B} M0 {cy} A{r-1} {r-1} 0 0 1 {2*r-2} {cy} V{B}", 2 * r - 2)        # n
    width = x - track
    body = "".join(f'<path transform="translate({gx:.1f} 0)" d="{d}"/>' for gx, d in glyphs)
    return body, width

def wordmark_group(colour=NAVY, sw=13):
    body, w = wordmark_paths(sw)
    g = (f'<g fill="none" stroke="{colour}" stroke-width="{sw}" stroke-linecap="round" stroke-linejoin="round">{body}</g>')
    return g, (-sw / 2, -sw / 2, w + sw / 2, 134 + sw / 2)

def svg(view, inner, defs="", title="Halcyon"):
    x0, y0, x1, y1 = view
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{x0:.1f} {y0:.1f} {x1-x0:.1f} {y1-y0:.1f}">'
            f'<title>{title}</title><defs>{defs}</defs>{inner}</svg>\n')

BIRD_DEFS = grad("hc-bird", 22, 238) + grad("hc-bird-s", 90, 238)
DARK_STOPS = [(0, PURPLE), (.45, "#6E9BEF"), (.7, ETERNAL), (1, "#BFE3FF")]   # for dark grounds: calm end turns light
DARK_DEFS = grad("hc-bird", 22, 238, DARK_STOPS) + grad("hc-bird-s", 90, 238, DARK_STOPS)

def symbol(small=False, ink="url(#hc-bird)", eye=NAVY, pad=10, dark=False):
    g, (x0, y0, x1, y1) = bird_group(small, ink, eye)
    w, h = x1 - x0, y1 - y0
    side = max(w, h) + 2 * pad                         # square artboard, mark centred (optically a touch high)
    cx, cy = (x0 + x1) / 2, (y0 + y1) / 2 + 0.02 * side
    view = (cx - side / 2, cy - side / 2, cx + side / 2, cy + side / 2)
    return svg(view, g, (DARK_DEFS if dark else BIRD_DEFS) if ink.startswith("url") else "")

def lockup(kind="horizontal", bird_ink="url(#hc-bird)", eye=NAVY, word=NAVY):
    bg_, (bx0, by0, bx1, by1) = bird_group(False, bird_ink, eye)
    wg, (wx0, wy0, wx1, wy1) = wordmark_group(word)
    bw, bh = bx1 - bx0, by1 - by0
    if kind == "horizontal":
        s = 0.6                                        # cap height 60 ~ two thirds of the bird's height
        gap = 26
        wx = bx1 + gap - wx0 * s
        wy = 160 - 100 * s                             # baseline sits on the bottom of the breast curve
        inner = bg_ + f'<g transform="translate({wx:.1f} {wy:.1f}) scale({s})">{wg}</g>'
        x1 = wx + wx1 * s
        y0 = min(by0, wy + wy0 * s); y1 = max(by1, wy + wy1 * s)
        view = (bx0 - 12, y0 - 12, x1 + 12, y1 + 12)
    else:
        s = 0.5
        ww = (wx1 - wx0) * s
        cx = (bx0 + bx1) / 2
        wx = cx - ww / 2 - wx0 * s
        wy = by1 + 26
        inner = bg_ + f'<g transform="translate({wx:.1f} {wy:.1f}) scale({s})">{wg}</g>'
        x0 = min(bx0, wx + wx0 * s); x1 = max(bx1, wx + wx1 * s)
        view = (x0 - 12, by0 - 12, x1 + 12, wy + wy1 * s + 12)
    return svg(view, inner, BIRD_DEFS if bird_ink.startswith("url") else "")

def wordmark(colour=NAVY):
    g, (x0, y0, x1, y1) = wordmark_group(colour)
    return svg((x0 - 8, y0 - 8, x1 + 8, y1 + 8), g)

def tile(dark=False, small=False):
    """macOS-style icon artwork on a 1024 grid: 824 tile, 100 margin, radius 185."""
    g, (x0, y0, x1, y1) = bird_group(small, "url(#hc-bird)", "#E4EEFF" if dark else NAVY)
    w, h = x1 - x0, y1 - y0
    s = (660 if not small else 700) / w
    tx, ty = 512 - (x0 + w / 2) * s, 512 - (y0 + h / 2) * s - 12
    if dark:
        bg = '<linearGradient id="hc-tile" x1="0" y1="0" x2=".4" y2="1"><stop offset="0" stop-color="#1B2D6B"/><stop offset="1" stop-color="#0B1433"/></linearGradient>'
        stops = [(0, PURPLE), (.45, "#6E9BEF"), (.7, ETERNAL), (1, "#BFE3FF")]
    else:
        bg = '<linearGradient id="hc-tile" x1="0" y1="0" x2=".3" y2="1"><stop offset="0" stop-color="#FFFFFF"/><stop offset="1" stop-color="#EAF0FB"/></linearGradient>'
        stops = STOPS
    defs = bg + grad("hc-bird", 22, 238, stops) + grad("hc-bird-s", 90, 238, stops)
    inner = (f'<rect x="100" y="100" width="824" height="824" rx="185" fill="url(#hc-tile)"/>'
             + ('' if dark else '<rect x="100.5" y="100.5" width="823" height="823" rx="184.5" fill="none" stroke="#14256A" stroke-opacity=".08"/>')
             + f'<g transform="translate({tx:.1f} {ty:.1f}) scale({s:.4f})">{g}</g>')
    return svg((0, 0, 1024, 1024), inner, defs)

if __name__ == "__main__":
    out = {
        "halcyon-symbol.svg": symbol(),
        "halcyon-symbol-small.svg": symbol(small=True),
        "halcyon-wordmark.svg": wordmark(),
        "halcyon-symbol-on-dark.svg": symbol(eye="#E4EEFF", dark=True),
        "halcyon-symbol-small-on-dark.svg": symbol(small=True, eye="#E4EEFF", dark=True),
        "halcyon-horizontal.svg": lockup("horizontal"),
        "halcyon-stacked.svg": lockup("stacked"),
        "halcyon-horizontal-white.svg": lockup("horizontal", "#FFFFFF", DEEP, "#FFFFFF"),
        "halcyon-horizontal-black.svg": lockup("horizontal", "#000000", "#000000", "#000000"),
        "halcyon-app-icon.svg": tile(),
        "halcyon-app-icon-small.svg": tile(small=True),
        "halcyon-app-icon-dark.svg": tile(dark=True),
    }
    for name, s in out.items():
        open(name, "w").write(s)
    print("\n".join(out))
