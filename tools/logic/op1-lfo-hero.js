/*
 * op1 lfo hero — logic pro scripter port
 *
 * Paste into Logic Pro's Scripter MIDI FX (Script Editor → Run), on a Software Instrument track
 * whose instrument slot holds the External Instrument plug-in pointed at the OP-1 Field.
 *
 * It reproduces the iOS app's LFO engine (ios/Sources/Engine/AutomationEngine.swift + Models.swift):
 *   - the same waves, 24 PPQN evaluation grid, centre ± depth, inversion and clamping
 *   - the same 0-99 → 0-127 conversion the app uses (uiToMidi: (v * 127 + 98) / 99)
 *   - the same OP-1 CC table (ios/Sources/Engine/DeviceProfiles.swift), track n on MIDI channel n,
 *     master on channel 1
 *
 * Differences from the app, on purpose:
 *   - phase is locked to Logic's song position (bar 1 beat 1 = phase 0), not to when a chip was
 *     created, so every playback, loop and bounce is identical
 *   - the LFO clock is a ratio of the project tempo ("lfo clock"), so it stays bar-aligned:
 *     130 bpm × 2/3 = 86.67 bpm, and a "2" (8-beat) cycle lasts exactly 12 project beats = 3 bars
 *   - runs only while Logic's transport plays
 *
 * Defaults reproduce this app screen:
 *   1·p1·sin·2·85±15·↻     1↑↓·p3·sin·2·85±15·↻     1↑↓·p2·sin·2·35±20·↻     tempo 86.7
 */

var NeedsTimingInfo = true;

var PPQN = 24;

// App rate indices 1-8, in the app's order. The label is what the app shows on the chip.
var RATES = [
  { label: "8 (1/8 beat)",  ticks: PPQN / 8 },
  { label: "7 (1/4 beat)",  ticks: PPQN / 4 },
  { label: "6 (1/2 beat)",  ticks: PPQN / 2 },
  { label: "5 (1 beat)",    ticks: PPQN },
  { label: "4 (2 beats)",   ticks: 2 * PPQN },
  { label: "3 (4 beats)",   ticks: 4 * PPQN },
  { label: "2 (8 beats)",   ticks: 8 * PPQN },
  { label: "1 (16 beats)",  ticks: 16 * PPQN },
];

// LFO clock as a fraction of the project tempo.
var CLOCKS = [
  { label: "× 1/2",  ratio: 1 / 2 },
  { label: "× 2/3",  ratio: 2 / 3 },
  { label: "× 3/4",  ratio: 3 / 4 },
  { label: "× 1",    ratio: 1 },
  { label: "× 4/3",  ratio: 4 / 3 },
  { label: "× 3/2",  ratio: 3 / 2 },
  { label: "× 2",    ratio: 2 },
];

// OP-1 Field parameters. `cc` = per-track CC, `masterCC` = master CC (null = track only).
var OP1_PARAMS = [
  { label: "vol",  cc: 7,  masterCC: null },
  { label: "pan",  cc: 10, masterCC: null },
  { label: "p1",   cc: 46, masterCC: null },
  { label: "p2",   cc: 47, masterCC: null },
  { label: "p3",   cc: 48, masterCC: null },
  { label: "p4",   cc: 49, masterCC: null },
  { label: "eA",   cc: 50, masterCC: null },
  { label: "eD",   cc: 51, masterCC: null },
  { label: "eS",   cc: 52, masterCC: null },
  { label: "eR",   cc: 53, masterCC: null },
  { label: "fx1",  cc: 54, masterCC: 70 },
  { label: "fx2",  cc: 55, masterCC: 71 },
  { label: "fx3",  cc: 56, masterCC: 72 },
  { label: "fx4",  cc: 57, masterCC: 73 },
  { label: "l1 (master: comp 1)", cc: 58, masterCC: 74 },
  { label: "l2 (master: comp 2)", cc: 59, masterCC: 75 },
  { label: "l3 (master: comp 3)", cc: 60, masterCC: 76 },
  { label: "l4 (master: comp 4)", cc: 61, masterCC: 77 },
];

var TRACKS = ["1", "2", "3", "4", "m"];
var WAVES = ["sine", "triangle", "saw", "square", "log", "exp", "sweep up", "sweep dn", "random"];
var SLOTS = 4;

// What the screenshot shows. param/rate/wave are indices into the tables above.
var DEFAULTS = [
  { on: 1, track: 0, param: 2, wave: 0, rate: 6, center: 85, depth: 15, invert: 0 }, // 1·p1·sin·2·85±15
  { on: 1, track: 0, param: 4, wave: 0, rate: 6, center: 85, depth: 15, invert: 1 }, // 1↑↓·p3·sin·2·85±15
  { on: 1, track: 0, param: 3, wave: 0, rate: 6, center: 35, depth: 20, invert: 1 }, // 1↑↓·p2·sin·2·35±20
  { on: 0, track: 0, param: 5, wave: 0, rate: 6, center: 50, depth: 20, invert: 0 },
];

// ---------------------------------------------------------------------------------------------
// Parameters

var PluginParameters = [];
var INDEX = {};   // "clock", "onStop", "<slot>.<key>" → PluginParameters index

function addParam(key, p) {
  INDEX[key] = PluginParameters.length;
  PluginParameters.push(p);
}

function labels(list) {
  return list.map(function (x) { return x.label; });
}

addParam("clock", { name: "lfo clock (of project tempo)", type: "menu",
                    valueStrings: labels(CLOCKS), defaultValue: 1 });
addParam("onStop", { name: "on stop", type: "menu",
                     valueStrings: ["hold last value", "return to center"], defaultValue: 0 });

for (var s = 0; s < SLOTS; s++) {
  var d = DEFAULTS[s], n = String(s + 1);
  PluginParameters.push({ name: "———— lfo " + n + " ————", type: "text" });
  addParam(s + ".on",     { name: n + " · on",     type: "menu", valueStrings: ["off", "on"], defaultValue: d.on });
  addParam(s + ".track",  { name: n + " · track",  type: "menu", valueStrings: TRACKS, defaultValue: d.track });
  addParam(s + ".param",  { name: n + " · param",  type: "menu", valueStrings: labels(OP1_PARAMS), defaultValue: d.param });
  addParam(s + ".wave",   { name: n + " · wave",   type: "menu", valueStrings: WAVES, defaultValue: d.wave });
  addParam(s + ".rate",   { name: n + " · rate",   type: "menu", valueStrings: labels(RATES), defaultValue: d.rate });
  addParam(s + ".center", { name: n + " · center", type: "lin", minValue: 0, maxValue: 99, numberOfSteps: 99, defaultValue: d.center });
  addParam(s + ".depth",  { name: n + " · depth",  type: "lin", minValue: 0, maxValue: 99, numberOfSteps: 99, defaultValue: d.depth });
  addParam(s + ".invert", { name: n + " · invert (↑↓)", type: "menu", valueStrings: ["off", "on"], defaultValue: d.invert });
}

function param(key) {
  return GetParameter(INDEX[key]);
}

// ---------------------------------------------------------------------------------------------
// The app's math

// 0-99 display value → 0-127 MIDI, as the app converts it (Models.swift uiToMidi).
function uiToMidi(v) {
  return Math.floor((Math.round(v) * 127 + 98) / 99);
}

// Models.swift LfoWave.value(at:). `p` is the phase in 0..1.
function waveValue(wave, p) {
  switch (WAVES[wave]) {
    case "sine":     return Math.sin(2 * Math.PI * p);
    case "triangle":
      if (p < 0.25) return 4 * p;
      if (p < 0.75) return 2 - 4 * p;
      return 4 * p - 4;
    case "saw":      return 2 * p - 1;
    case "square":   return p < 0.5 ? 1 : -1;
    case "log":
      if (p < 0.5) return 2 * Math.log(1 + p * 2 * 9) / Math.LN10 - 1;
      return 1 - 2 * Math.log(1 + (p - 0.5) * 2 * 9) / Math.LN10;
    case "exp":
      if (p < 0.5) return 2 * (Math.pow(10, p * 2) - 1) / 9 - 1;
      return 1 - 2 * (Math.pow(10, (p - 0.5) * 2) - 1) / 9;
    case "sweep up": return Math.sin(2 * Math.PI * 5 * p * p * p);
    case "sweep dn": var q = 1 - p; return Math.sin(2 * Math.PI * 5 * (1 - q * q * q));
  }
  return 0;
}

// Random: two held values per cycle, a new one at each half (AutomationEngine.evaluate).
var randKey = [], randVal = [];

function slotWave(s, wave, cycleIndex, p) {
  if (WAVES[wave] !== "random") return waveValue(wave, p);
  var key = cycleIndex * 2 + Math.floor(p * 2);
  if (randKey[s] !== key) { randKey[s] = key; randVal[s] = Math.random() * 2 - 1; }
  return randVal[s];
}

// AutomationEngine.scaled: invert, centre + y * depth, round, clamp to 0-127.
function scaled(y, center, depth, invert) {
  if (invert) y = -y;
  return Math.max(0, Math.min(127, Math.round(uiToMidi(center) + y * uiToMidi(depth))));
}

// Where a slot's CC goes, or null when the parameter has no master version.
function target(s) {
  var t = param(s + ".track"), p = OP1_PARAMS[param(s + ".param")];
  if (TRACKS[t] === "m") {
    return p.masterCC === null ? null : { cc: p.masterCC, channel: 1 };
  }
  return { cc: p.cc, channel: t + 1 };
}

// ---------------------------------------------------------------------------------------------
// Scripter callbacks

var lastSent = [];
var wasPlaying = false;

function HandleMIDI(event) {
  event.send();   // pass played notes through to the OP-1
}

function ParameterChanged(index, value) {
  lastSent = [];  // resend everything so an edit is heard on the next tick
}

function sendCC(t, value, beat) {
  var cc = new ControlChange();
  cc.number = t.cc;
  cc.value = value;
  cc.channel = t.channel;
  if (beat === undefined) cc.send(); else cc.sendAtBeat(beat);
}

// Evaluate every slot at LFO-clock tick `tick` and send what changed.
function emitTick(tick, beat) {
  for (var s = 0; s < SLOTS; s++) {
    if (!param(s + ".on")) continue;
    var t = target(s);
    if (!t) continue;
    var wave = param(s + ".wave");
    var cycle = RATES[param(s + ".rate")].ticks;
    var cycleIndex = Math.floor(tick / cycle);
    var inCycle = ((tick % cycle) + cycle) % cycle;
    var y = slotWave(s, wave, cycleIndex, inCycle / cycle);
    var v = scaled(y, param(s + ".center"), param(s + ".depth"), param(s + ".invert"));
    if (lastSent[s] === v) continue;
    lastSent[s] = v;
    sendCC(t, v, beat);
  }
}

// LFO ticks are evaluated on a 24 PPQN grid of the LFO clock, as the app's clock does.
function emitRange(startBeat, endBeat, ratio, includeStart) {
  var ticksPerBeat = ratio * PPQN;
  var a = (startBeat - 1) * ticksPerBeat;   // beat 1 (bar 1) = tick 0
  var b = (endBeat - 1) * ticksPerBeat;
  var tick = includeStart ? Math.floor(a + 1e-9) : Math.ceil(a - 1e-9);
  for (; tick < b - 1e-9; tick++) {
    var beat = Math.max(startBeat, 1 + tick / ticksPerBeat);
    emitTick(tick, beat);
  }
}

function onStop() {
  if (param("onStop") !== 1) return;
  for (var s = 0; s < SLOTS; s++) {
    if (!param(s + ".on")) continue;
    var t = target(s);
    if (t) sendCC(t, uiToMidi(param(s + ".center")));
  }
}

function ProcessMIDI() {
  var info = GetTimingInfo();
  if (!info.playing) {
    if (wasPlaying) onStop();
    wasPlaying = false;
    return;
  }

  var ratio = CLOCKS[param("clock")].ratio;
  var justStarted = !wasPlaying;
  if (justStarted) {
    wasPlaying = true;
    lastSent = [];
    Trace("op1 lfo hero: lfo clock " + (info.tempo * ratio).toFixed(2) + " bpm (project "
          + info.tempo.toFixed(2) + " " + CLOCKS[param("clock")].label + ")");
  }

  // A cycle (loop) wrap splits the block in two.
  if (info.cycling && info.blockEndBeat > info.rightCycleBeat && info.blockStartBeat < info.rightCycleBeat) {
    emitRange(info.blockStartBeat, info.rightCycleBeat, ratio, justStarted);
    lastSent = [];  // the loop jumps phase; resend from the loop start
    emitRange(info.leftCycleBeat,
              info.leftCycleBeat + (info.blockEndBeat - info.rightCycleBeat), ratio, true);
  } else {
    emitRange(info.blockStartBeat, info.blockEndBeat, ratio, justStarted);
  }
}
