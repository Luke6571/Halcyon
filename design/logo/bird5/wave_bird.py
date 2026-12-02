"""Halcyon: the kingfisher drawn by one damped wave (the b2-amp70 line).
It enters on the left as a big restless oscillation, rings down along the back,
and settles into a calm crown, a straight beak and a quiet breast."""
import math, sys

def cr(pts, n=24):
    """Catmull-Rom through pts -> dense points"""
    out = []
    P = [pts[0]] + pts + [pts[-1]]
    for i in range(1, len(P) - 2):
        p0, p1, p2, p3 = P[i-1], P[i], P[i+1], P[i+2]
        for k in range(n):
            t = k / n; t2, t3 = t*t, t*t*t
            out.append(tuple(0.5*((2*p1[j]) + (-p0[j]+p2[j])*t + (2*p0[j]-5*p1[j]+4*p2[j]-p3[j])*t2 + (-p0[j]+3*p1[j]-3*p2[j]+p3[j])*t3) for j in (0, 1)))
    out.append(pts[-1]); return out

def resample(pts, step=1.0):
    out = [pts[0]]; acc = 0.0
    for a, b in zip(pts, pts[1:]):
        d = math.dist(a, b)
        while acc + d >= step:
            t = (step - acc) / d; a = (a[0] + (b[0]-a[0])*t, a[1] + (b[1]-a[1])*t)
            out.append(a); d = math.dist(a, b); acc = 0.0
        acc += d
    out.append(pts[-1]); return out

def smooth(pts, w):
    """moving average that keeps both ends fixed"""
    n = len(pts); out = []
    for i in range(n):
        k = min(w, i, n - 1 - i)
        xs = pts[i-k:i+k+1]
        out.append((sum(p[0] for p in xs)/len(xs), sum(p[1] for p in xs)/len(xs)))
    return out

def build(A0=48, decay=2.2, L1=118, p0=27, p1=44, head=(0, 0)):
    # 1. base centreline: tail -> back -> crown (wave rides on this part)
    back = resample(cr([(22, 142), (66, 142), (104, 132), (132, 106), (154, 90), (172, 89), (184, 96), (192, 103)], n=40))
    back = smooth(back, 18)
    # 2. damped wave on the back: offset along the normal, amplitude falls with arc length
    out, s, ph = [], 0.0, 0.0
    for i, p in enumerate(back):
        if i: s += math.dist(back[i-1], p)
        q = back[min(i+1, len(back)-1)]; r = back[max(i-1, 0)]
        tx, ty = q[0]-r[0], q[1]-r[1]; tl = math.hypot(tx, ty) or 1; nx, ny = ty/tl, -tx/tl
        u = min(1, s / L1)
        amp = A0 * math.exp(-decay * u) * (1 - u) ** 2.0 * min(1, s / 6)
        period = p0 + (p1 - p0) * u
        if i: ph += 2 * math.pi * math.dist(back[i-1], p) / period
        o = amp * math.sin(ph)
        out.append((p[0] + nx*o, p[1] + ny*o))
    out = resample(out, 1.0)
    # 3. calm head: straight dagger beak (true corner at the tip), then throat and breast
    beak = [(192, 103), (240, 119), (191, 119)]
    breast = smooth(resample(cr([(191, 119), (183, 134), (170, 150), (150, 160), (130, 160), (118, 152)])), 10)
    return out, beak, breast

def d_of(dense):
    pts = dense[::4] + [dense[-1]]
    d = f"M{pts[0][0]:.1f} {pts[0][1]:.1f}"
    P = [pts[0]] + pts + [pts[-1]]
    for i in range(1, len(P) - 2):
        p0, p1, p2, p3 = P[i-1], P[i], P[i+1], P[i+2]
        c1 = (p1[0]+(p2[0]-p0[0])/6, p1[1]+(p2[1]-p0[1])/6); c2 = (p2[0]-(p3[0]-p1[0])/6, p2[1]-(p3[1]-p1[1])/6)
        d += f" C{c1[0]:.1f} {c1[1]:.1f} {c2[0]:.1f} {c2[1]:.1f} {p2[0]:.1f} {p2[1]:.1f}"
    return d

def svg(tile=True, mono=None, sw=11, end='#BFE3FF', stops=('#A08BF2', '#6E9BEF', '#2F8CF0'), **kw):
    wave, beak, breast = build(**kw)
    d = d_of(wave) + "".join(f" L{x} {y}" for x, y in beak[1:]) + " " + d_of(breast).replace("M", "L", 1)
    ink = mono or "url(#ln)"
    bg = ('<rect width="256" height="256" rx="57" fill="url(#bg)"/>' if tile else "")
    eye_col = "#0B1433" if not mono else ("#0B1433" if tile else "#fff")
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256"><title>Halcyon</title><defs>
<linearGradient id="bg" x1="0" y1="0" x2="0.4" y2="1"><stop offset="0" stop-color="#1B2D6B"/><stop offset="1" stop-color="#0B1433"/></linearGradient>
<linearGradient id="ln" gradientUnits="userSpaceOnUse" x1="22" y1="0" x2="238" y2="0"><stop offset="0" stop-color="{stops[0]}"/><stop offset="0.45" stop-color="{stops[1]}"/><stop offset="0.7" stop-color="{stops[2]}"/><stop offset="1" stop-color="{end}"/></linearGradient></defs>
{bg}<g transform="translate(-2 6)"><path d="{d}" fill="none" stroke="{ink}" stroke-width="{sw}" stroke-linecap="round" stroke-linejoin="round"/>
<circle cx="168" cy="105" r="5.2" fill="{mono or ('#E4EEFF' if tile else '#14256A')}"/></g></svg>'''

if __name__ == "__main__":
    open("wave-bird.svg", "w").write(svg())
    open("wave-bird-light.svg", "w").write(svg(tile=False, end="#14256A", stops=("#A08BF2", "#2F8CF0", "#1E5BC6")))
    open("wave-bird-black.svg", "w").write(svg(tile=False, mono="#000"))
