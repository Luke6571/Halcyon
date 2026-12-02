"""Halcyon bird, round 2: a drawing of a kingfisher that calms from left (chaos) to right (stillness).
Palette: eternal blue + dark blue, purple only where the drawing is still restless."""
import math, random, re

# --- Palette ---------------------------------------------------------------
NAVY_TOP, NAVY_BOT = "#14256A", "#081030"      # dark blue tile
PURPLE, ETERNAL, ICE = "#8E6BEA", "#2F8CF0", "#BFE3FF"  # restless -> eternal blue -> calm

# --- Kingfisher silhouette (flying right, wing raised) -----------------------
BODY = ("M231,117 L180,106 C175,92 163,85 150,88 C134,92 121,102 106,107 "
        "C82,115 56,125 26,139 L33,149 C62,145 88,148 110,150 "
        "C138,152 160,142 174,129 L180,127 Z")
WING = "M124,104 C110,78 90,58 54,42 C76,70 90,92 98,110"
EYE = (157, 102)

def sample(d, steps=40):
    toks = re.findall(r'[MLCZ]|-?\d+\.?\d*', d); i = 0; cmd = None; pts = []; cur = start = None
    while i < len(toks):
        t = toks[i]
        if t in 'MLCZ':
            cmd = t; i += 1
            if cmd == 'Z': pts.append(start); continue
        if cmd in 'ML':
            p = (float(toks[i]), float(toks[i+1])); i += 2
            if cmd == 'M': start = p
            if cmd == 'L' and cur:  # densify straight segments
                for s in range(1, steps//2 + 1):
                    u = s/(steps//2); pts.append((cur[0]+(p[0]-cur[0])*u, cur[1]+(p[1]-cur[1])*u))
            else: pts.append(p)
            cur = p
        elif cmd == 'C':
            c = [(float(toks[i+k]), float(toks[i+k+1])) for k in (0, 2, 4)]; i += 6
            for s in range(1, steps+1):
                u = s/steps; a = (1-u)**3; b = 3*u*(1-u)**2; cc = 3*u*u*(1-u); e = u**3
                pts.append((a*cur[0]+b*c[0][0]+cc*c[1][0]+e*c[2][0], a*cur[1]+b*c[0][1]+cc*c[1][1]+e*c[2][1]))
            cur = c[2]
    return pts

def chaos(x, start=26, end=158, power=1.5):
    """1 at the tail, 0 from the head onward."""
    if x >= end: return 0.0
    return min(1.0, ((end - x) / (end - start))) ** power

def smooth(pts, closed=False):
    if closed: pts = pts + pts[1:3]
    d = f'M{pts[0][0]:.1f},{pts[0][1]:.1f}'
    for i in range(len(pts)-1):
        p0 = pts[i-1] if i > 0 else pts[i]; p1 = pts[i]; p2 = pts[i+1]; p3 = pts[i+2] if i+2 < len(pts) else pts[i+1]
        c1 = (p1[0]+(p2[0]-p0[0])/6, p1[1]+(p2[1]-p0[1])/6); c2 = (p2[0]-(p3[0]-p1[0])/6, p2[1]-(p3[1]-p1[1])/6)
        d += f' C{c1[0]:.1f},{c1[1]:.1f} {c2[0]:.1f},{c2[1]:.1f} {p2[0]:.1f},{p2[1]:.1f}'
    return d

def jitter(pts, amp, seed, freqs=(3, 7, 13)):
    rnd = random.Random(seed); ph = [(rnd.random()*6.28, rnd.random()*6.28) for _ in freqs]
    n = len(pts); out = []
    for i, (x, y) in enumerate(pts):
        t = i / n; k = chaos(x) * amp
        dx = sum(math.sin(f*t*6.283 + p[0]) / (j+1) for j, (f, p) in enumerate(zip(freqs, ph)))
        dy = sum(math.cos(f*t*6.283*1.3 + p[1]) / (j+1) for j, (f, p) in enumerate(zip(freqs, ph)))
        out.append((x + k*dx, y + k*dy))
    return out

def defs(extra=""):
    return f'''<defs>
<linearGradient id="bg" x1="0" y1="0" x2="0.35" y2="1"><stop offset="0" stop-color="{NAVY_TOP}"/><stop offset="1" stop-color="{NAVY_BOT}"/></linearGradient>
<linearGradient id="ink" gradientUnits="userSpaceOnUse" x1="24" y1="0" x2="238" y2="0">
<stop offset="0" stop-color="{PURPLE}"/><stop offset="0.42" stop-color="{ETERNAL}"/><stop offset="0.78" stop-color="#6FB6FF"/><stop offset="1" stop-color="{ICE}"/></linearGradient>{extra}</defs>
<rect width="256" height="256" rx="57" fill="url(#bg)"/>'''

def svg(inner, dy=12):
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256">{defs()}<g transform="translate(0 {dy})">{inner}</g></svg>'

BP = sample(BODY); WP = sample(WING)

# A — Sketch settles: eight restless pencil passes that converge into one clean contour at the head.
def concept_a(n=9, amp=13, sw=2.5):
    paths = []
    for s in range(n):
        paths.append(f'<path d="{smooth(jitter(BP, amp, s*7+1))}"/>')
        paths.append(f'<path d="{smooth(jitter(WP, amp*1.1, s*7+3))}"/>')
    return (f'<g fill="none" stroke="url(#ink)" stroke-width="{sw}" stroke-linecap="round" stroke-linejoin="round">{"".join(paths)}</g>'
            f'<circle cx="{EYE[0]}" cy="{EYE[1]}" r="4.2" fill="{ICE}"/>')

# B — Scribble resolves: one continuous line, tangled loops at the tail, a single calm stroke by the beak.
def concept_b(sw=6.5):
    # walk the contour starting at the tail, adding loops that shrink to nothing
    start = min(range(len(BP)), key=lambda i: BP[i][0])
    ring = BP[start:] + BP[1:start+1]
    pts = []
    for i, (x, y) in enumerate(ring):
        k = chaos(x, power=1.8)
        a = 13*k*(0.6+0.8*abs(math.sin(i*0.13))); ang = i*0.55 + 1.7*math.sin(i*0.21)
        pts.append((x + a*math.cos(ang), y + a*0.8*math.sin(ang*1.37)))
    d = smooth(pts[::2])
    wing = [(x + 9*chaos(x, power=1.8)*math.cos(i*0.6), y + 9*chaos(x, power=1.8)*math.sin(i*0.6)) for i, (x, y) in enumerate(WP)]
    return (f'<g fill="none" stroke="url(#ink)" stroke-width="{sw}" stroke-linecap="round" stroke-linejoin="round">'
            f'<path d="{d}"/><path d="{smooth(wing[::2])}"/></g><circle cx="{EYE[0]}" cy="{EYE[1]}" r="5" fill="{ICE}"/>')

# C — Hatched: the bird is shaded with strokes thrown at every angle in the tail that line up, then fuse into a solid head.
def inside(pt, poly):
    x, y = pt; ins = False
    for k in range(len(poly)):
        x1, y1 = poly[k]; x2, y2 = poly[(k+1) % len(poly)]
        if (y1 > y) != (y2 > y) and x < (x2-x1)*(y-y1)/(y2-y1)+x1: ins = not ins
    return ins
def concept_c(step=5.0, L=13, sw=2.6, solid_from=150):
    rnd = random.Random(5); WPc = WP + [WP[0]]
    marks = []
    y = 36.0
    while y < 156:
        x = 20.0
        while x < solid_from:
            cx, cy = x + rnd.uniform(-1, 1)*chaos(x)*3, y + rnd.uniform(-1, 1)*chaos(x)*3
            if inside((cx, cy), BP) or inside((cx, cy), WPc):
                k = chaos(cx, end=solid_from)
                ang = rnd.uniform(-1, 1) * math.pi/2 * k     # random angle -> horizontal
                l = L*(0.55 + 0.45*(1-k))
                dx, dy = math.cos(ang)*l/2, math.sin(ang)*l/2
                marks.append(f'M{cx-dx:.1f},{cy-dy:.1f} L{cx+dx:.1f},{cy+dy:.1f}')
            x += step*(1.6 - 0.6*(1-chaos(x)))
        y += step
    head = f'<clipPath id="hd"><rect x="{solid_from-2}" y="0" width="120" height="256"/></clipPath>'
    return (f'<defs>{head}</defs><g fill="none" stroke="url(#ink)" stroke-width="{sw}" stroke-linecap="round"><path d="{" ".join(marks)}"/></g>'
            f'<g clip-path="url(#hd)" fill="url(#ink)"><path d="{BODY}"/></g><circle cx="{EYE[0]}" cy="{EYE[1]}" r="4.4" fill="{NAVY_BOT}"/>')

if __name__ == "__main__":
    for name, inner in (("a-sketch", concept_a()), ("b-scribble", concept_b()), ("c-hatch", concept_c())):
        open(f'bird2-{name}.svg', 'w').write(svg(inner))
