// Concept B — "Settling": the kingfisher is cut from horizontal bands. At the tail the bands break,
// drift and tilt (restless, purple); toward the head the gaps close and the bands fuse into one calm form.
import { createRequire } from 'module';
import fs from 'fs';
const require = createRequire('/Users/mac/.claude/skills/draw-better-svg/scripts/package.json');
const paper = require('paper');
paper.setup(new paper.Size(256, 256));

const SIL = process.env.SIL || "M246 128 L184 112 C180 98 168 88 152 88 C140 88 130 94 122 102 C110 96 92 78 62 66 C74 84 86 100 96 110 C80 114 56 116 22 112 C40 124 60 132 80 136 C100 146 124 152 148 150 C166 148 180 140 186 134 Z";
const DY = +(process.env.DY || 20);
const PITCH = +(process.env.PITCH || 8.5);       // band pitch
const GAP = +(process.env.GAP || 4.2);           // max gap at full chaos
const XC0 = +(process.env.XC0 || 40), XC1 = +(process.env.XC1 || 150);   // chaos 1 at XC0 → 0 at XC1
const seed0 = +(process.env.SEED || 4);
const out = process.argv[2] || 'b-bands.svg';
const mode = process.argv[3] || 'colour';        // colour | black | tile

let s = seed0; const rnd = () => ((s = (s * 16807) % 2147483647) / 2147483647);
const chaos = x => Math.pow(Math.min(1, Math.max(0, (XC1 - x) / (XC1 - XC0))), 1.6);

const sil = new paper.CompoundPath(SIL); sil.translate(new paper.Point(0, DY));
const b = sil.bounds;
const pieces = [];
for (let yc = b.top + PITCH / 2 - 1; yc < b.bottom + PITCH; yc += PITCH) {
  // chunk boundaries along x: long calm chunk at the head, shorter chunks toward the tail
  const xs = [b.left - 30];
  let x = XC1 - 6 + (rnd() - .5) * 10;
  const cuts = [];
  while (x > b.left - 20) { cuts.push(x); x -= 10 + 26 * (1 - chaos(x)) + rnd() * 14; }
  xs.push(...cuts.reverse(), b.right + 10);
  for (let i = 0; i < xs.length - 1; i++) {
    const x0 = xs[i], x1 = xs[i + 1], xm = (x0 + x1) / 2;
    const k = chaos(xm);
    const half = (PITCH - GAP * k) / 2 + (k < 0.02 ? 0.35 : 0);    // calm: overlap a hair so bands fuse
    const strip = new paper.Path.Rectangle(new paper.Rectangle(x0, yc - half, x1 - x0, half * 2));
    const cut = sil.intersect(strip); strip.remove();
    if (!cut || cut.isEmpty() || Math.abs(cut.area) < 0.8) { cut && cut.remove(); continue; }
    if (k > 0.02) {
      // restless: drift left/down along the tail, tilt, and shrink a little
      cut.translate(new paper.Point(-k * (6 + rnd() * 16), (rnd() - .5) * 14 * k));
      cut.rotate((rnd() - .5) * 38 * k, cut.bounds.center);
      cut.scale(1 - 0.12 * k * rnd(), cut.bounds.center);
    }
    pieces.push({ d: cut.pathData, x: cut.bounds.center.x }); cut.remove();
  }
}
// a few stray flecks flying off the tail
for (let i = 0; i < +(process.env.FLECKS || 5); i++) {
  const x = b.left - 4 - rnd() * 22, y = b.top + 46 + DY * 0 + rnd() * 30, w = 5 + rnd() * 9;
  const r = new paper.Path.Rectangle(new paper.Rectangle(x, y, w, PITCH - GAP), 1.2);
  r.rotate((rnd() - .5) * 50); pieces.push({ d: r.pathData, x }); r.remove();
}

const NAVY = '#14256A', DEEP = '#081030';
const grad = `<linearGradient id="hc-ink" gradientUnits="userSpaceOnUse" x1="${b.left - 20}" y1="0" x2="${b.right}" y2="0">
<stop offset="0" stop-color="#8E6BEA"/><stop offset=".38" stop-color="#5B7CF0"/><stop offset=".62" stop-color="#2F8CF0"/><stop offset="1" stop-color="#2F8CF0"/></linearGradient>`;
const fill = mode === 'black' ? '#000' : 'url(#hc-ink)';
const eye = mode === 'black' ? '' : `<circle cx="160" cy="${104 + DY}" r="4.6" fill="${mode === 'tile' ? '#DCEEFF' : DEEP}"/>`;
const body = `<path fill="${fill}" d="${pieces.map(p => p.d).join(' ')}"/>`;
const bg = mode === 'tile' ? `<rect width="256" height="256" rx="56" fill="${DEEP}"/>` : '';
fs.writeFileSync(out, `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256"><title>Halcyon</title><defs>${grad}</defs>${bg}${body}${eye}</svg>\n`);
console.log(out, pieces.length, 'pieces');
