"""Halcyon kingfisher marks, round 4. Filled shapes, 256 grid.
Palette: dark blue #14256A / #081030, eternal blue #2F8CF0, light #6FB6FF, purple #8E6BEA."""
import math, random
NAVY, DEEP, ETERNAL, LIGHT, PURPLE, ICE = "#14256A", "#081030", "#2F8CF0", "#6FB6FF", "#8E6BEA", "#DCEEFF"

# body: head, breast, back; tail handled per concept
BODY = ("M172 80 C166 66 152 58 138 62 C124 66 114 80 108 96 C100 118 94 140 90 160 L88 174 "
        "C104 174 124 168 142 156 C160 144 172 128 176 112 Z")
BEAK = "M170 80 L250 103 L176 113 C177 102 175 90 170 80 Z"
EYE = (152, 84)

def mix(a, b, t):
    a = [int(a[i:i+2], 16) for i in (1, 3, 5)]; b = [int(b[i:i+2], 16) for i in (1, 3, 5)]
    return "#%02X%02X%02X" % tuple(round(x + (y - x) * t) for x, y in zip(a, b))

def blade(x, y, ang, L, w, bend=0.0):
    """feather/leaf blade rooted at (x,y) pointing at ang (deg), length L, max width w"""
    a = math.radians(ang); ux, uy = math.cos(a), math.sin(a); px, py = -uy, ux
    tx, ty = x + ux * L, y + uy * L
    b = bend * L
    c1 = (x + ux * L * .35 + px * w + px * b, y + uy * L * .35 + py * w + py * b)
    c2 = (x + ux * L * .35 - px * w + px * b, y + uy * L * .35 - py * w + py * b)
    return (f"M{x:.1f} {y:.1f} Q{c1[0]:.1f} {c1[1]:.1f} {tx:.1f} {ty:.1f} "
            f"Q{c2[0]:.1f} {c2[1]:.1f} {x:.1f} {y:.1f}Z")

def wrap(inner, bg=None):
    b = f'<rect width="256" height="256" rx="56" fill="{bg}"/>' if bg else ""
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256">{b}{inner}</svg>'

def head_details(cheek=ICE):
    ex, ey = EYE
    return (f'<circle cx="{ex}" cy="{ey}" r="5.2" fill="{ICE}"/><circle cx="{ex+1}" cy="{ey}" r="2.6" fill="{DEEP}"/>'
            # white neck flash: the kingfisher's ownable detail
            f'<path fill="{cheek}" d="M134 100 C128 104 124 112 124 120 C130 116 136 110 138 102 Z"/>')

# ---------- A: feathers settling
def concept_a(mono=None):
    rnd = random.Random(11)
    parts = []
    base_ang = 128            # tail points down-left
    n = 15
    for i in range(n):
        t = i / (n - 1)       # 0 = attached at rump, 1 = far scattered
        k = t ** 1.3
        d = 8 + 92 * t
        rx = 94 + math.cos(math.radians(base_ang)) * d * 0.75 + rnd.uniform(-1, 1) * 10 * k
        ry = 160 + math.sin(math.radians(base_ang)) * d * 0.75 + rnd.uniform(-1, 1) * 14 * k
        ang = base_ang + rnd.uniform(-1, 1) * 75 * k + (i % 2 - .5) * 8
        L = 46 - 22 * k
        w = 8.5 - 3.5 * k
        col = mono or mix(ETERNAL, PURPLE, min(1, t * 1.3))
        parts.append(f'<path fill="{col}" d="{blade(rx, ry, ang, L, w, rnd.uniform(-.12, .12) * k)}"/>')
    tail = "".join(reversed(parts))
    wing = "".join(f'<path fill="{mono or NAVY}" d="{blade(132 - j*7, 104 + j*9, 120 + j*4, 64 - j*6, 9)}"/>' for j in range(3))
    body = f'<path fill="{mono or ETERNAL}" d="{BODY}"/>'
    beak = f'<path fill="{mono or NAVY}" d="{BEAK}"/>'
    det = "" if mono else head_details()
    return tail + body + wing + beak + det

if __name__ == "__main__":
    open("a-feathers.svg", "w").write(wrap(concept_a()))
    open("a-feathers-tile.svg", "w").write(wrap(concept_a(), bg=DEEP))
    open("a-feathers-black.svg", "w").write(wrap(concept_a(mono="#000")))
