// Golden data for the Swift port of the sequencer (ios/Packages/DiceSequencer).
//
// Runs the web app's own sequencer (js/) with a seeded Math.random and writes what it made to
// ios/Packages/DiceSequencer/Tests/DiceSequencerTests/Resources/golden.json. The Swift tests run the
// same cases with the same generator (mulberry32) and must get the same result.
//
//   node --no-warnings tools/golden/generate.mjs
//
// Run it again after any change to js/sequencer, js/theory, js/data or js/core/util.js, then run
// `swift test` in ios/Packages/DiceSequencer.

import { writeFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "../..");
const OUT = resolve(ROOT, "ios/Packages/DiceSequencer/Tests/DiceSequencerTests/Resources/golden.json");
const js = p => import(resolve(ROOT, "js", p));

const { Session } = await js("sequencer/session.js");
const { SCALES } = await js("data/scales.js");
const { buildCtx } = await js("theory/scale-context.js");
const { harmonyText, chordLabel } = await js("theory/chords.js");
const { pcName, noteName } = await js("theory/spelling.js");
const { snapshot } = await js("persistence/snapshot.js");
const { FIRST_DRUM } = await js("sequencer/lanes.js");
const { coverage, gapAhead, isNote } = await js("sequencer/timeline.js");

// mulberry32: small, 32-bit integer only, so Swift can reproduce it bit for bit.
function mulberry32(seed) {
  let a = seed | 0;
  return () => {
    a = (a + 0x6D2B79F5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

// 12 significant digits: enough to compare, and keeps the file small
const num = x => (typeof x === "number" ? +x.toPrecision(12) : x);
const deep = v => (Array.isArray(v) ? v.map(deep) : v && typeof v === "object" ? Object.fromEntries(Object.entries(v).map(([k, x]) => [k, deep(x)])) : num(v));

function apply(session, op) {
  const [name, ...a] = op;
  switch (name) {
    case "set": session[a[0]] = a[1]; return null;
    case "ctx": session.ctx = buildCtx(SCALES.find(s => s.key === a[0]), a[1]); return null;
    case "roll": session.roll(); return null;
    case "regenerate": session.regenerate(); return null;
    case "rerollTrack": session.rerollTrack(a[0]); return null;
    case "setMaster": return session.setMaster(a[0]);
    case "setTrackLen": return session.setTrackLen(a[0], a[1]);
    case "toggleStep": session.toggleStep(a[0], a[1]); return null;
    case "setDur": return session.setDur(a[0], a[1], a[2]);
    case "rotateTrack": return session.rotateTrack(a[0], a[1]);
    case "setGate": session.setGate(a[0], a[1]); return null;
    case "toggleMute": return session.toggleMute(a[0]);
    case "toggleSolo": return session.toggleSolo(a[0]);
    case "toggleGroup": session.toggleGroup(a[0], a[1]); return null;
    default: throw new Error(`unknown op ${name}`);
  }
}

// The pattern as the transport plays it (js/audio/transport.js #playStep): for pattern step g,
// lane k plays its step g % len for min(dur, steps to its next note) steps, times its gate.
function flatten(session) {
  const M = session.steps;
  return {
    steps: M,
    lanes: session.tracks.map((tr, k) => {
      const events = [];
      for (let g = 0; g < M; g++) {
        const i = g % tr.len;
        if (!isNote(tr, i)) continue;
        events.push([g, tr.notes[i].m, tr.vel[i] || .85, Math.min(tr.dur[i] || 1, gapAhead(tr, g, M))]);
      }
      return { audible: session.isAudible(k), gate: tr.gate, events };
    }),
  };
}

function labels(session) {
  const ctx = session.ctx;
  return {
    root: pcName(ctx.root),
    tonic: ctx.tonic,
    degrees: ctx.degs.map(d => ({ name: pcName(d.sp), cents: d.sp.cents, s: d.s, asc: d.asc, desc: d.desc, ai: d.ai })),
    chords: session.harmony.map(c => chordLabel(ctx, c)),
    harmony: harmonyText(ctx, session.harmony),
    noteNames: session.tracks.slice(0, FIRST_DRUM).map(tr => tr.notes.map(n => (n ? noteName(n.m, n.d.sp) : null))),
  };
}

function run(c) {
  Math.random = mulberry32(c.seed);
  const session = new Session();
  const results = c.ops.map(op => apply(session, op));
  const out = { name: c.name, seed: c.seed, ops: c.ops, results, snapshot: snapshot(session), labels: labels(session) };
  if (c.full) {
    out.pattern = flatten(session);
    out.coverage = session.tracks.map(tr => coverage(tr).owner);
  }
  return deep(out);
}

/* -------------------------------- cases -------------------------------- */
const cases = [];
for (let s = 1; s <= 24; s++) cases.push({ name: `roll-${s}`, seed: s, ops: [["roll"]], full: true });

const SETTINGS = [[32, 60, true], [64, 30, true], [128, 80, true], [16, 0, false], [32, 100, false], [64, 60, false]];
SETTINGS.forEach(([steps, rnd, micro], n) => {
  for (let s = 1; s <= 4; s++) {
    cases.push({
      name: `settings-${steps}-${rnd}-${micro}-${s}`, seed: 1000 + 10 * n + s, full: true,
      ops: [["set", "steps", steps], ["set", "rnd", rnd], ["set", "micro", micro], ["roll"]],
    });
  }
});

const EDITS = [
  ["roll"], ["roll"], ["regenerate"],
  ["setMaster", 32], ["setTrackLen", 2, 5], ["setTrackLen", 2, 40], ["setTrackLen", 9, 7],
  ["toggleStep", 1, 3], ["toggleStep", 1, 3], ["toggleStep", 6, 10], ["toggleStep", 11, 2],
  ["setDur", 0, 0, 3], ["setDur", 1, 4, 2], ["setDur", 2, 8, 9],
  ["rotateTrack", 3, 5], ["rotateTrack", 9, -3], ["rotateTrack", 5, 0],
  ["rerollTrack", 4], ["rerollTrack", 12],
  ["setGate", 5, 0.33], ["toggleMute", 2], ["toggleSolo", 9], ["toggleGroup", "drum", "muted"],
  ["setMaster", 16], ["setMaster", 128], ["setTrackLen", 7, 3], ["setMaster", 64], ["set", "bpm", 101],
];
for (let s = 1; s <= 12; s++) cases.push({ name: `edits-${s}`, seed: 5000 + s, ops: EDITS, full: true });

// every scale once, on a root that moves round the circle, to cover spelling and chords
SCALES.forEach((sc, n) => {
  cases.push({ name: `scale-${sc.key}`, seed: 9000 + n, ops: [["ctx", sc.key, (n * 7) % 12], ["regenerate"]] });
});

const prng = [1, 42, 123456789, -7].map(seed => { const r = mulberry32(seed); return { seed, values: Array.from({ length: 8 }, r) }; });

writeFileSync(OUT, JSON.stringify({ prng, cases: cases.map(run) }));
console.log(`${cases.length} cases -> ${OUT}`);
