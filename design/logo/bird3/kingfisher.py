"""Halcyon kingfisher, drawn with claude-drawing's LineArt: one unbroken line.
It starts as a restless scribble that *is* the tail (purple), calms along the back and the wing,
draws a quiet head and a dead-straight dagger beak, and leaves under the feet as flat, still water."""
import sys, math
sys.path.insert(0, '/Users/mac/.claude/skills/claude-drawing/lib')
import numpy as np
import lineart
from lineart import LineArt

out = sys.argv[1] if len(sys.argv) > 1 else 'kingfisher.png'
W = H = 1400
lineart.GOLD, lineart.GOLD_LO, lineart.GOLD_HI = '#2F8CF0', '#1B3F9E', '#D6EEFF'   # blue wire, not gold

la = LineArt(W, H, seed=7)
la.backdrop('night', colour='#16296F', edge='#070E2B')
S = LineArt.smooth
rs = lambda Q: LineArt.resample(Q, 1.0).astype(np.float64)
X0, X1 = 380, 880                                   # chaos 1 at X0, 0 from X1 on
def chaos(x, p=1.6): return float(np.clip((X1 - x) / (X1 - X0), 0, 1)) ** p

# ---- 1. the tail: back-and-forth scribble between two tail edges, wild at the tip, tidy at the rump
T0, T1 = np.array([395., 1150.]), np.array([690., 820.])      # tail tip -> rump (axis)
ax = (T1 - T0) / np.linalg.norm(T1 - T0); nrm = np.array([ax[1], -ax[0]])
rng = np.random.default_rng(5)
tail = []
n = 2600
for i in range(n):
    u = i / n
    p = T0 + (T1 - T0) * (u ** 0.9)
    k = chaos(p[0])
    half = 30 + 34 * (1 - u)                                  # tail flares toward the tip
    osc = math.sin(i * (0.075 + 0.05 * u) + 2.0 * math.sin(i * 0.009))
    across = half * (1 + 0.55 * k * math.sin(i * 0.023 + 1.3)) * osc
    along = 55 * k * math.sin(i * 0.031) + 26 * k * math.cos(i * 0.071)
    q = p + nrm * across + ax * along
    q += 18 * k * np.array([math.sin(i * 0.11), math.cos(i * 0.137)])
    tail.append(q)
tail = np.array(tail)

# ---- 2. the body, one contour: rump -> back -> crown -> beak -> chin -> breast
back = S([(690, 820), (700, 740), (725, 660), (765, 590), (815, 530), (875, 492), (940, 485), (995, 510), (1025, 555)])
beak = LineArt.poly([(1025, 555), (1305, 618), (1030, 622)], r=2, sharp=(1,))
front = S([(1030, 622), (1015, 690), (985, 770), (935, 845), (865, 900), (790, 918), (735, 900)])
belly_back = LineArt.retrace(LineArt.trim(rs(front), LineArt.length(rs(front)) - 62))[len(LineArt.trim(rs(front), LineArt.length(rs(front)) - 62)) - 1:]
wing = S([(805, 580), (860, 650), (880, 730), (855, 810), (795, 870), (720, 925), (665, 960), (625, 1000), (650, 1015), (600, 1035)])
feet = LineArt.poly([(795, 917), (808, 962), (786, 970), (840, 972)], r=3)
water = S([(850, 972), (1000, 973), (1150, 973), (1320, 973)])

def unrest(Q, amp, seed):
    Q = rs(Q); s = np.arange(len(Q))
    ph = np.random.default_rng(seed).random(4) * 6.28
    k = np.array([chaos(x) for x in Q[:, 0]])
    Q[:, 0] += amp * k * (np.sin(s * 0.05 + ph[0]) + 0.5 * np.sin(s * 0.12 + ph[1]))
    Q[:, 1] += amp * k * (np.cos(s * 0.043 + ph[2]) + 0.5 * np.cos(s * 0.14 + ph[3]))
    a = 22 * k ** 1.4                                       # small loops that fade out toward the head
    Q[:, 0] += a * np.cos(s * 0.17); Q[:, 1] += a * np.sin(s * 0.17)
    return Q

B = unrest(back, 9, 1)
iw = int(np.argmin(np.hypot(B[:, 0] - 800, B[:, 1] - 575)))
Wg = unrest(np.vstack([B[iw:iw + 1], rs(wing)]), 12, 2)
B = np.vstack([B[:iw], LineArt.retrace(Wg), B[iw:]])              # wing: out and back off the shoulder
full, marks = la.chain([('tail', tail), ('back', B), ('beak', beak), ('front', front), ('belly_back', belly_back),
                        ('feet', feet), ('water', water)])
full = rs(full)
OFF = np.array([-115., -125.])
full = full + OFF
L = float(np.sum(np.hypot(*np.diff(full, axis=0).T)))

# ---- 3. ink: purple while restless, eternal blue through the body, pale blue where it is still
cuts = [0, marks['tail'] * 0.55, marks['tail'], marks['front'], L]
cols = ['#8E6BEA', '#6A78EE', '#2F8CF0', '#6FB6FF']
for i, (a, b, c) in enumerate(zip(cuts[:-1], cuts[1:], cols)):
    la.line(LineArt.trim(full, a, min(L, b + 1.5)), width=5.0, colour=c,
            taper=(40 if i == 0 else 0.01, 260 if i == len(cols) - 1 else 0.01), glow=0.8)
la.accent(la.disc(955 + OFF[0], 548 + OFF[1], 10), '#E4F3FF', glow=0.6, warm=0.05)          # the eye: the one still point
la.save(out)
