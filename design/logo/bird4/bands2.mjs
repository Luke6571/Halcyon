// Concept B v2 — continuous bands: each band is one strip whose gap closes smoothly from tail (open, wavy,
// purple) to head (shut, still, blue); past the tail the bands break into drifting fragments.
import { createRequire } from 'module';
import fs from 'fs';
const require = createRequire('/Users/mac/.claude/skills/draw-better-svg/scripts/package.json');
const paper = require('paper');
paper.setup(new paper.Size(256, 256));
const P = (k, d) => +(process.env[k] ?? d);
const SIL = "M246 128 L184 111.39 C180 98 168 88 152 88 C140 88 130 94 122 102 C110 96 92 78 62 66 C74 84 86 100 96 110 C80 114 56 116 22 112 C40 124 60 132 80 136 C100 146 124 152 148 150 C166 148 180 140 186 134 Z";
const PITCH = P('PITCH', 9), GAP = P('GAP', 5.6), WAVE = P('WAVE', 3.2);
const XC0 = P('XC0', 30), XC1 = P('XC1', 168), POW = P('POW', 1.4);
const out = process.argv[2] || 'b2.svg', mode = process.argv[3] || 'colour';
let s = P('SEED', 7); const rnd = () => ((s = (s * 16807) % 2147483647) / 2147483647);

const sil = new paper.CompoundPath(SIL);
const SC = P('SC', 0.9); sil.scale(SC, new paper.Point(134, 109)); sil.translate(new paper.Point(128 - sil.bounds.center.x + P('OX', 14), 128 - sil.bounds.center.y));
const b = sil.bounds;
const chaos = x => Math.pow(Math.min(1, Math.max(0, (XC1 - x) / (XC1 - XC0))), POW);

const body = [], debris = [];
let row = 0;
for (let yc = b.top + PITCH * 0.5; yc < b.bottom + PITCH; yc += PITCH, row++) {
  const ph = rnd() * 6.28, fr = 0.07 + rnd() * 0.05;
  const top = [], bot = [];
  for (let x = b.left - 4; x <= b.right + 4; x += 1.5) {
    const k = chaos(x);
    const half = (PITCH - GAP * k) / 2 + (k < 0.01 ? 0.4 : 0);
    const dy = WAVE * k * Math.sin(x * fr + ph);
    top.push(new paper.Point(x, yc - half + dy)); bot.unshift(new paper.Point(x, yc + half + dy));
  }
  const strip = new paper.Path({ segments: [...top, ...bot], closed: true }); strip.simplify(0.25);
  const cut = sil.intersect(strip); strip.remove();
  if (cut && !cut.isEmpty()) {
    const kids = cut.children ? [...cut.children] : [cut];
    for (const c of kids) { const a = Math.abs(c.area); if (a > 6 && a / c.bounds.width > 2.1) { body.push(c.pathData); } }
  }
  cut && cut.remove();
  // debris: this row's band, broken off and drifting left of the silhouette's edge on this row
  const hit = new paper.Path.Rectangle(new paper.Rectangle(b.left - 2, yc - 0.5, b.width, 1));
  const xi = sil.intersect(hit); const xl = xi && !xi.isEmpty() ? xi.bounds.left : null; xi && xi.remove(); hit.remove();
  if (xl === null || xl > XC1 - 40) continue;
  let x = xl - 3 - rnd() * 4, n = 0, kk = chaos(xl);
  const nmax = Math.round(1 + 3 * kk * rnd() + (kk > .7 ? 1 : 0));
  while (n < nmax && x > 10) {
    const k = Math.min(1, chaos(x) + 0.15 * n);
    const w = Math.max(6, (18 - 9 * n) * (0.6 + rnd() * 0.6));
    const h = Math.max(3.4, PITCH - GAP * k - 0.4 * n);
    const r = new paper.Path.Rectangle(new paper.Rectangle(x - w, yc - h / 2, w, h), h / 2);
    r.translate(new paper.Point(0, (rnd() - .5) * 10 * k + WAVE * k * Math.sin(x * fr + ph)));
    r.rotate((rnd() - .5) * 46 * k * (1 + .5 * n), r.bounds.center);
    debris.push(r.pathData); r.remove();
    x -= w + 4 + rnd() * 9 * (1 + n); n++;
  }
}
const DEEP = '#081030';
const grad = `<linearGradient id="hc-ink" gradientUnits="userSpaceOnUse" x1="6" y1="0" x2="250" y2="0">
<stop offset="0" stop-color="#8E6BEA"/><stop offset=".3" stop-color="#6C78EE"/><stop offset=".56" stop-color="#2F8CF0"/><stop offset="1" stop-color="#3E98F4"/></linearGradient>`;
const fill = mode === 'black' ? '#000' : mode === 'white' ? '#fff' : 'url(#hc-ink)';
const ref = new paper.Path.Circle(new paper.Point(160, 104), 1); ref.scale(SC, new paper.Point(134, 109)); ref.translate(sil.bounds.topLeft.subtract(new paper.CompoundPath(SIL).scale(SC, new paper.Point(134,109)) && 0 || 0)); const eyeC = sil.bounds.topLeft.add(new paper.Point((160 - 22) * SC, (104 - 66) * SC));
const eye = `<circle cx="${eyeC.x.toFixed(1)}" cy="${eyeC.y.toFixed(1)}" r="4.8" fill="${mode === 'colour' ? '#fff' : mode === 'tile' ? DEEP : mode === 'black' ? '#fff' : DEEP}"/>`;
const bg = mode === 'tile' ? `<rect width="256" height="256" rx="56" fill="${DEEP}"/>` : '';
const f = mode === 'tile' ? 'url(#hc-ink)' : fill;
const hole = new paper.Path.Circle(eyeC, 4.8);
const all = new paper.CompoundPath(body.join(' ')); const holed = all.subtract(hole);
const bodyD = holed.pathData; all.remove(); holed.remove(); hole.remove();
const rd = d => d.replace(/-?\d+\.\d+/g, m => (+m).toFixed(1).replace(/\.0$/, ''));
fs.writeFileSync(out, `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256"><title>Halcyon</title><defs>${grad}</defs>${bg}` +
  `<g${mode === 'tile' ? ' transform="translate(128 128) scale(.8) translate(-128 -128)"' : ''}><path fill="${f}" d="${rd(bodyD + ' ' + debris.join(' '))}"/></g></svg>\n`);
console.log(out, body.length, 'bands', debris.length, 'fragments', b.toString());
