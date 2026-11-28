// node tools/logic/selftest.js
//
// Runs op1-lfo-hero.js (the Logic Scripter port) against stubbed Scripter APIs: 30 s at 130 bpm
// in 512-sample blocks at 48 kHz, with the default settings (the reference screenshot). Checks
// every CC against the app's formula, computed independently here, and against the values the
// Swift kernel's LfoKernelHostSyncTests pin. No Logic needed. Exits non-zero on any failure.
"use strict";
const fs = require("fs"), vm = require("vm"), path = require("path");

const src = fs.readFileSync(path.join(__dirname, "op1-lfo-hero.js"), "utf8");
const sent = [];
let timing;
const ctx = {
  Math, String, Trace: () => {},
  GetTimingInfo: () => timing,
  ControlChange: function () {
    this.send = () => sent.push({ ...this, beat: timing.blockStartBeat });
    this.sendAtBeat = (b) => sent.push({ ...this, beat: b });
  },
};
vm.createContext(ctx);
vm.runInContext(src, ctx);
const values = ctx.PluginParameters.map((p) => p.defaultValue);
ctx.GetParameter = (i) => values[i];

const bpm = 130, sr = 48000, block = 512, dBeat = (block / sr) * bpm / 60;
let beat = 1;
for (let i = 0; i < (30 * sr) / block; i++) {
  timing = { playing: true, tempo: bpm, blockStartBeat: beat, blockEndBeat: beat + dBeat, cycling: false };
  ctx.ProcessMIDI();
  beat += dBeat;
}

let failures = 0;
const check = (ok, msg) => { if (!ok) { failures++; console.error("FAIL " + msg); } };

// The app's formula (Models.swift uiToMidi, AutomationEngine.scaled), independently.
const ui = (v) => Math.floor((v * 127 + 98) / 99);
const chips = { 46: [85, 15, 1], 48: [85, 15, -1], 47: [35, 20, -1] };   // p1, p3 ↑↓, p2 ↑↓
for (const e of sent) {
  const tick = Math.round((e.beat - 1) * (2 / 3) * 24);
  const [c, d, sign] = chips[e.number];
  const want = Math.max(0, Math.min(127, Math.round(ui(c) + sign * Math.sin((2 * Math.PI * (tick % 192)) / 192) * ui(d))));
  check(e.value === want && e.channel === 1, `cc${e.number} at beat ${e.beat.toFixed(3)}: ${e.value} != ${want}`);
}

// Pinned in ios/Tests/LfoKernelTests.swift (testMatchesScripterSimulator) — keep in step.
const vals = (cc) => sent.filter((e) => e.number === cc).map((e) => e.value);
const eq = (a, b) => JSON.stringify(a) === JSON.stringify(b);
check(sent.length === 1356, `event count ${sent.length} != 1356`);
check(eq(vals(46).slice(0, 4), [110, 111, 112, 113]), "cc46 start");
check(eq(vals(48).slice(0, 4), [110, 109, 108, 107]), "cc48 start");
check(eq(vals(47).slice(0, 4), [45, 44, 43, 42]), "cc47 start");
check(Math.min(...vals(46)) === 90 && Math.max(...vals(46)) === 127, "cc46 range");
check(Math.min(...vals(47)) === 19 && Math.max(...vals(47)) === 71, "cc47 range");
check(sent.every((e, i) => i === 0 || e.beat >= sent[i - 1].beat), "beats not monotonic");

if (failures) { console.error(`${failures} failure(s)`); process.exit(1); }
console.log(`ok — ${sent.length} CCs, all match the app's formula`);
