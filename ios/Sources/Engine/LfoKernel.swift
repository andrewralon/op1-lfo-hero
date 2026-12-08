import Foundation
import AudioToolbox
import os

// The LFO engine for the Audio Unit extension: the app's LFO maths, restated so it can run on a
// host's real-time render thread.
//
// `AutomationEngine` cannot run there — it locks, keys dictionaries by UUID and allocates every
// tick. This kernel is plain value types with fixed capacity, so `render` neither locks nor
// allocates (asserted by LfoKernelRealtimeTests). Everything that needs a `DeviceProfile`,
// a dictionary or a string happens once, off the render thread, in `LfoSlot.make`.
//
// The two engines must not drift: LfoKernelParityTests drives both over the same ticks and
// requires identical wire bytes. Change the maths in one place and that test tells you where
// the other one is.
//
// Timing differs from the app on purpose. The app's phase starts when a chip starts; here it is
// locked to the host's song position (beat 0 = Logic's bar 1), so every playback, loop and bounce
// is identical. The LFO clock is a ratio of the host tempo — 130 bpm × 2/3 = 86.67 bpm — so it
// stays bar-aligned. tools/logic/op1-lfo-hero.js (Logic Scripter) does the same, and is the
// third reference.

// MARK: - Render-thread arithmetic

// `Double.rounded(_:)` takes a `FloatingPointRoundingRule`, and touching that type's metadata can
// allocate, so `@_noLocks` rejects it. These are exact replacements, built on the integer
// conversion (a single instruction). Valid for |x| < 2^63, far beyond any value here.

/// Toward zero.
@inline(__always) private func kTrunc(_ x: Double) -> Double { Double(Int64(x)) }

/// Toward -infinity, as `x.rounded(.down)`.
@inline(__always) private func kFloor(_ x: Double) -> Double {
    let t = kTrunc(x)
    return t > x ? t - 1 : t
}

/// To nearest, ties away from zero, as `x.rounded()`. `x - t` is exact, so no double rounding.
@inline(__always) private func kRound(_ x: Double) -> Double {
    let t = kTrunc(x)
    let d = x - t
    if d >= 0.5 { return t + 1 }
    if d <= -0.5 { return t - 1 }
    return t
}

// libm: real-time safe (no locks, no allocation), but a C call is opaque to `@_noLocks`.
// `_unsafePerformance` (the check's escape hatch) is used only for these three and for
// `LfoRenderCore`'s mailbox `trylock`/`unlock`, which never wait — keep it that way.
@inline(__always) private func kLog1p(_ x: Double) -> Double { _unsafePerformance { Foundation.log1p(x) } }
@inline(__always) private func kLog(_ x: Double) -> Double { _unsafePerformance { Foundation.log(x) } }
@inline(__always) private func kPow(_ x: Double, _ y: Double) -> Double { _unsafePerformance { Foundation.pow(x, y) } }

@inline(__always) private func kClamp7(_ v: Int) -> Int { v < 0 ? 0 : (v > 127 ? 127 : v) }

// MARK: - Wave shapes (render-thread copy)

/// The app's clock resolution, restated here: `PPQN` lives in Models.swift, and in a Debug build
/// (compiled file by file) a body in another file is opaque to `@_noLocks`. Pinned equal to
/// `PPQN` by a test.
let kPPQN = 24

/// `LfoWave.value(at:)` (Models.swift), restated so evaluation never leaves this file — see
/// `kPPQN`. LfoKernelParityTests compares every shape, at every rate, byte for byte against the
/// app's engine, so a change to one copy without the other fails there.
enum LfoShape: UInt8 {
    case sine, triangle, saw, slope, square, log, exp, sweepUp, sweepDn, random, hold

    init(_ w: LfoWave) {
        switch w {
        case .sine: self = .sine
        case .triangle: self = .triangle
        case .saw: self = .saw
        case .slope: self = .slope
        case .square: self = .square
        case .log: self = .log
        case .exp: self = .exp
        case .sweepUp: self = .sweepUp
        case .sweepDn: self = .sweepDn
        case .random: self = .random
        case .hold: self = .hold
        }
    }

    @inline(__always)
    func value(at phase: Double) -> Double {
        let p = phase - kFloor(phase)
        switch self {
        case .sine:
            return sin(2 * .pi * p)
        case .triangle:
            if p < 0.25 { return 4 * p }
            if p < 0.75 { return 2 - 4 * p }
            return 4 * p - 4
        case .saw, .slope:
            return 2 * p - 1
        case .square:
            return p < 0.5 ? 1 : -1
        // The same expressions as Models.swift, operand for operand, so results are bit-identical.
        case .log:
            if p < 0.5 { return 2 * kLog1p(p * 2 * 9) / kLog(10) - 1 }
            return 1 - 2 * kLog1p((p - 0.5) * 2 * 9) / kLog(10)
        case .exp:
            if p < 0.5 { return 2 * (kPow(10, p * 2) - 1) / 9 - 1 }
            return 1 - 2 * (kPow(10, (p - 0.5) * 2) - 1) / 9
        case .sweepUp:
            return sin(2 * .pi * 5 * p * p * p)
        case .sweepDn:
            let q = 1 - p
            return sin(2 * .pi * 5 * (1 - q * q * q))
        case .random, .hold:
            return 0
        }
    }
}

// MARK: - Output binding

/// Where a slot's value goes, as bytes rather than as a profile lookup. Compiled once, off the
/// render thread, from a `ParamSpec` + track + `DeviceProfile`.
enum LfoOutput: Equatable {
    case none
    case cc(status: UInt8, number: UInt8, encoding: ValueEncoding)
    case pitchBend(status: UInt8, valueMax: Double)

    /// `.none` for anything a plug-in must not drive: tempo (the host owns it), transport ops
    /// (an LFO toggling play or record on someone's device), relative encoders (they drift), and
    /// parameters that do not exist on this track.
    static func compile(spec: ParamSpec, track requested: Int, profile: DeviceProfile) -> LfoOutput {
        // A master-only parameter (the TP-7's pitch bend, the TX-6's fx buses) has no per-track binding: it drives
        // the master whatever track the slot says, as the app does (it switches the master on for such a
        // parameter). Without this it was silently dead on any other track.
        let track = spec.isMasterOnly ? 0 : requested
        guard spec.lfoTargetable, track >= 0, track <= profile.trackCount else { return .none }
        if track > 0, let tracks = spec.availableTracks, !tracks.contains(track) { return .none }
        guard let binding = profile.binding(spec, track: track) else { return .none }
        switch binding {
        case .cc(let cc, let rule, let encoding):
            if case .relative = encoding { return .none }
            let ch = profile.channel(rule, track: track)
            return .cc(status: 0xB0 | UInt8(ch & 0x0F), number: UInt8(cc & 0x7F), encoding: encoding)
        case .pitchBend(let rule):
            let ch = profile.channel(rule, track: track)
            return .pitchBend(status: 0xE0 | UInt8(ch & 0x0F), valueMax: spec.valueMax)
        case .virtualTempo, .transport:
            return .none
        }
    }

    /// A `case` match rather than `== .none`: the synthesized `==` compares the `ValueEncoding`
    /// payload through type metadata, which `@_noLocks` rejects.
    @inline(__always)
    var isNone: Bool {
        if case .none = self { return true }
        return false
    }

    /// The wire bytes for a native value — byte for byte what `Controller.send` produces.
    @inline(__always)
    func message(for value: Double) -> (UInt8, UInt8, UInt8)? {
        switch self {
        case .none:
            return nil
        case .cc(let status, let number, let encoding):
            // `ValueEncoding.wireValue`, restated with render-safe rounding. The parity tests
            // compare the bytes against `Controller` for every parameter of every device.
            let v: Int
            switch encoding {
            case .continuous:
                v = kClamp7(Int(kRound(value)))
            case .switching(let e):
                let on = Int(kRound(value)) >= e.threshold
                v = kClamp7((on != e.inverted) ? e.onValue : e.offValue)
            case .relative(let center):
                v = kClamp7(center + Int(kRound(value)))
            case .enumerated(let count):
                guard count > 1 else { v = 0; break }
                let step = Int(value / 128.0 * Double(count))
                v = step < 0 ? 0 : (step > count - 1 ? count - 1 : step)
            }
            return (status, number, UInt8(v))
        case .pitchBend(let status, let valueMax):
            let clamped = value < 0 ? 0 : (value > valueMax ? valueMax : value)
            let v = Int(kRound(clamped))
            return (status, UInt8(v & 0x7F), UInt8((v >> 7) & 0x7F))
        }
    }
}

// MARK: - Slot

/// One LFO, fully resolved. Built off the render thread; the kernel only reads it.
struct LfoSlot: Equatable {
    static let loop: UInt8 = 0
    static let oneShotOnPlay: UInt8 = 1
    static let oneShotOnNote: UInt8 = 2

    var enabled = false
    var wave: LfoWave = .sine
    /// `wave.cycleMultiplier`, resolved off the render thread: `LfoWave` has String raw values, so
    /// comparing one can reach the stdlib's generic `RawRepresentable ==`, which compares strings.
    var cycleMultiplier: Double = 1
    var isRandom = false
    /// `wave` as the kernel's own copy of the shape, so evaluation never leaves this file.
    var shape: LfoShape = .sine
    /// `LfoSlot.loop`, `.oneShotOnPlay` or `.oneShotOnNote`.
    var mode: UInt8 = LfoSlot.loop
    /// `wave.keepsFinalValue` / `wave.finalValue()`, resolved off the render thread: a one-shot
    /// slope or hold ends on its final value and stays there; others return to rest.
    var keepsFinal = false
    var finalWave: Double = 0
    /// Clock ticks (24 PPQN of the LFO clock) per rate period, for tempo-synced rates.
    var rateTicks = 8 * kPPQN
    /// Seconds per rate period for free rates (f1-f17); nil = tempo-synced.
    var freePeriod: Double? = nil
    /// Native units (0-127, 0-16383 for bend), as `LfoClip` carries them.
    var center: Double = 0
    var depth: Double = 0
    var inverted = false
    var valueMax: Double = 127
    /// Where "return to rest" on stop puts the parameter, native units.
    var restValue: Double = 0
    var output: LfoOutput = .none

    /// Resolve a slot the way `AppState` builds an `LfoClip`: display (0-99) centre and depth
    /// through the parameter's own `nativeCenter`/`nativeDepth`, rate index through the same
    /// tables. Returns a disabled slot when the parameter cannot be driven on that track.
    static func make(profile: DeviceProfile, track: Int, paramId: String, wave: LfoWave,
                     rateIndex: Int, centerDisplay: Double, depthDisplay: Double,
                     inverted: Bool, enabled: Bool = true, mode: UInt8 = LfoSlot.loop) -> LfoSlot {
        guard let spec = profile.param(paramId) else { return LfoSlot() }
        var s = LfoSlot()
        s.output = LfoOutput.compile(spec: spec, track: track, profile: profile)
        s.enabled = enabled && s.output != .none
        s.wave = wave
        s.cycleMultiplier = wave.cycleMultiplier
        s.isRandom = wave == .random
        s.shape = LfoShape(wave)
        s.mode = mode
        s.keepsFinal = wave.keepsFinalValue
        s.finalWave = wave.finalValue()
        s.freePeriod = FREE_RATE_SECONDS[rateIndex]
        s.rateTicks = RATE_TICKS[rateIndex] ?? 4 * PPQN
        s.center = spec.nativeCenter(fromDisplay: centerDisplay)
        s.depth = spec.nativeDepth(fromDisplay: depthDisplay)
        s.inverted = inverted
        s.valueMax = spec.valueMax
        s.restValue = spec.restValue ?? s.center
        return s
    }
}

// MARK: - Clock settings

struct LfoClockSettings: Equatable {
    enum Mode: Int { case followHost = 0, fixedBpm = 1 }
    enum WhenStopped: Int { case silent = 0, freeRun = 1 }
    enum OnStop: Int { case hold = 0, returnToRest = 1 }

    var mode: Mode = .followHost
    /// LFO tempo as a fraction of the host's, in `.followHost`. 2/3: 130 bpm → 86.67 bpm.
    var ratio: Double = 2.0 / 3.0
    /// In `.followHost`, ignore `ratio` and fit four LFO beats to each of the host's bars, in
    /// whatever time signature: 4/4 → × 1, 6/8 and 3/4 → × 4/3, 7/8 → × 8/7. Bar-length rates
    /// (4, 8, 16 beats) then land on the host's bar lines.
    var perBar = false
    var fixedBpm: Double = 120
    /// In `.fixedBpm`, its own time signature, in quarter notes as the host's is: 6/8 → 3 and
    /// 0.5. Four LFO beats fit each of its bars, as `perBar` does for the host's, so rates are
    /// whole bars here too. 4/4 (the default) is the plain fixed tempo.
    var fixedBeatsPerBar: Double = 4
    var fixedMeterBeat: Double = 1
    var whenStopped: WhenStopped = .silent
    var onStop: OnStop = .hold

    /// The plug-in's lfo clock parameter (`LfoParamAddress.clockMode`), as the panel shows it:
    /// - project: the host's tempo, four LFO beats to each of its bars (`perBar`);
    /// - fixed: a tempo and time signature of its own;
    /// - multiplier: the host's tempo × `ratios`, rates in beats.
    enum Choice: Int { case project = 0, fixed = 1, multiplier = 2 }

    /// The multiplier parameter's values, in value order. **Frozen** from the first release: a
    /// saved project stores the index, so new ratios go at the end. (Version 1 states, saved
    /// before release, used another order; `LfoStateMigration` converts them.)
    static let ratios: [(label: String, value: Double)] = [
        ("× 1/4", 1.0 / 4), ("× 1/2", 1.0 / 2), ("× 2/3", 2.0 / 3), ("× 3/4", 3.0 / 4), ("× 1", 1),
        ("× 4/3", 4.0 / 3), ("× 3/2", 3.0 / 2), ("× 2", 2), ("× 4", 4),
    ]
    /// × 1: what a multiplier starts at.
    static let defaultRatioIndex = 4
}

// MARK: - Events

/// One MIDI message at a sample offset within the current buffer.
struct LfoKernelEvent: Equatable {
    var offset: Int32
    var status: UInt8
    var data1: UInt8
    var data2: UInt8
}

/// The host's view of time for one buffer.
struct LfoHostTiming {
    var playing: Bool
    /// Host beat at the first sample of the buffer; 0 = song start (Logic's bar 1, beat 1).
    var beat: Double
    var tempo: Double
    var sampleRate: Double
    var frames: Int
    /// The time signature, in host beats (quarter notes: Logic's tempo is always quarter notes).
    /// 4/4 → 4 and 1, 6/8 → 3 and 0.5. Hosts that do not say leave 4/4.
    var beatsPerBar: Double = 4
    var meterBeat: Double = 1
    /// Host beat of the current bar's downbeat.
    var barStart: Double = 0
}

/// A caller-owned output buffer. Never grows: events past `capacity` are counted and dropped.
struct LfoEventSink {
    let base: UnsafeMutablePointer<LfoKernelEvent>
    let capacity: Int
    private(set) var count = 0
    private(set) var dropped = 0
    var offset: Int32 = 0

    init(base: UnsafeMutablePointer<LfoKernelEvent>, capacity: Int) {
        self.base = base
        self.capacity = capacity
    }

    @inline(__always)
    mutating func emit(_ m: (UInt8, UInt8, UInt8)) {
        guard count < capacity else { dropped += 1; return }
        base[count] = LfoKernelEvent(offset: offset, status: m.0, data1: m.1, data2: m.2)
        count += 1
    }

    mutating func reset() { count = 0; dropped = 0; offset = 0 }
}

// MARK: - Kernel

/// Non-copyable, with storage in fixed raw buffers: reading a Swift `Array` retains its buffer,
/// and a reference-count operation can take a lock. `render` and `evaluate` are `@_noLocks`, so
/// the compiler rejects any change that would lock or allocate on the render thread — in Debug
/// and Release alike. That replaced a runtime malloc counter, which the iOS 26 allocator made
/// unreliable (see LfoKernelTests).
struct LfoKernel: ~Copyable {
    static let capacity = 8

    var clock = LfoClockSettings()

    private struct SlotState {
        var lastSent: Double? = nil
        var randStep = -1
        var randState: UInt64 = 0
        var randValue = 0.0
        /// One-shots: running, and the tick / time the run started (`Int.min` = on the next tick).
        var shotActive = false
        var shotStartTick = Int.min
        var shotStartSeconds = 0.0
    }
    private let slots: UnsafeMutablePointer<LfoSlot>
    private let state: UnsafeMutablePointer<SlotState>

    private var wasPlaying = false
    /// Host beat where the next buffer should begin if playback is continuous.
    private var expectedBeat = 0.0
    /// LFO-clock beat position while free-running with the host stopped.
    private var freeLfoBeat = 0.0
    /// The host's time signature, from the last buffer (see `LfoHostTiming`).
    private(set) var beatsPerBar = 4.0
    private(set) var meterBeat = 1.0
    /// Mixed into every random slot's seed; saved with the plug-in state so a bounce repeats.
    var randomSeed: UInt64 = 0x6F70_316C_666F_6821

    /// For the plug-in panel: the LFO clock's position (in LFO beats) at the end of the last
    /// buffer, and whether it is moving (host playing, or free-running while stopped).
    private(set) var displayBeat = 0.0
    private(set) var displayRunning = false

    init() {
        slots = .allocate(capacity: Self.capacity)
        slots.initialize(repeating: LfoSlot(), count: Self.capacity)
        state = .allocate(capacity: Self.capacity)
        state.initialize(repeating: SlotState(), count: Self.capacity)
        var i = 0
        while i < Self.capacity { state[i].randState = seed(for: i); i += 1 }
    }

    deinit {
        slots.deinitialize(count: Self.capacity); slots.deallocate()
        state.deinitialize(count: Self.capacity); state.deallocate()
    }

    func slot(_ i: Int) -> LfoSlot { slots[i] }

    /// The last value slot `i` sent, in native units, or −1 if it has sent nothing since the
    /// last resend.
    func lastSent(_ i: Int) -> Double {
        if let v = state[i].lastSent { return v }   // not `??`: an autoclosure, which `@_noLocks` rejects
        return -1
    }

    private func seed(for slot: Int) -> UInt64 {
        let s = randomSeed ^ (0x9E37_79B9_7F4A_7C15 &* UInt64(slot + 1))
        return s == 0 ? 0x2545_F491_4F6C_DD1D : s
    }

    /// Replace a slot. Its next value is always sent, even if unchanged, so an edit is heard.
    mutating func setSlot(_ i: Int, _ slot: LfoSlot) {
        guard i >= 0, i < Self.capacity else { return }
        slots[i] = slot
        state[i].lastSent = nil
    }

    /// Forget what was sent, so every enabled slot sends on its next evaluation.
    mutating func resendAll() {
        var i = 0
        while i < Self.capacity { state[i].lastSent = nil; i += 1 }
    }

    /// Restart every random sequence from its seed (transport start, for repeatable bounces).
    mutating func reseed() {
        var i = 0
        while i < Self.capacity {
            state[i].randState = seed(for: i)
            state[i].randStep = -1
            i += 1
        }
    }

    /// Start every one-shot slot of `mode` from the beginning of its wave on the next tick.
    /// A one-shot already running restarts.
    mutating func trigger(_ mode: UInt8) {
        var i = 0
        while i < Self.capacity {
            if slots[i].mode == mode {
                state[i].shotActive = true
                state[i].shotStartTick = Int.min
                state[i].lastSent = nil
            }
            i += 1
        }
    }

    // MARK: Tick evaluation — the app's maths

    /// Evaluate every enabled slot at LFO-clock tick `tick` and emit what changed.
    /// `seconds` is the time at that tick, for free-rate slots.
    @_noLocks
    mutating func evaluate(tick: Int, seconds: Double, into sink: inout LfoEventSink) {
        // `while`, not `for i in 0..<n`, everywhere on the render path: an unoptimized (Debug)
        // build heap-allocates on every step of a `Range` iteration. Debug builds are what run
        // inside Logic during development.
        var i = -1
        while i + 1 < Self.capacity {
            i += 1
            let slot = slots[i]
            guard slot.enabled else { continue }
            let phase: Double
            if slot.mode != LfoSlot.loop {
                // A one-shot: silent until triggered, then one cycle from the start of the wave.
                guard state[i].shotActive else { continue }
                if state[i].shotStartTick == Int.min {
                    state[i].shotStartTick = tick
                    state[i].shotStartSeconds = seconds
                }
                let progress: Double
                if let period = slot.freePeriod {
                    progress = (seconds - state[i].shotStartSeconds) / (period * slot.cycleMultiplier)
                } else {
                    let cycle = max(1, Int(Double(slot.rateTicks) * slot.cycleMultiplier))
                    progress = Double(tick - state[i].shotStartTick) / Double(cycle)
                }
                if progress >= 1 {
                    // Finished: slope/hold stay on their final value; anything else goes to rest.
                    state[i].shotActive = false
                    let end = slot.keepsFinal ? scaled(slot.finalWave, slot) : slot.restValue
                    if state[i].lastSent != end, let m = slot.output.message(for: end) {
                        state[i].lastSent = end
                        sink.emit(m)
                    }
                    continue
                }
                phase = progress
            } else if let period = slot.freePeriod {
                let cycle = period * slot.cycleMultiplier
                // x - floor(x), not truncatingRemainder: both are exact, but this one never calls
                // out of the module (`@_noLocks` rejects opaque calls), and it is never negative.
                let x = seconds / cycle
                phase = x - kFloor(x)
            } else {
                let cycle = max(1, Int(Double(slot.rateTicks) * slot.cycleMultiplier))
                phase = Double(((tick % cycle) + cycle) % cycle) / Double(cycle)
            }
            let value = scaled(waveValue(slot: i, phase: phase), slot)
            if state[i].lastSent == value { continue }
            state[i].lastSent = value
            if let m = slot.output.message(for: value) { sink.emit(m) }
        }
    }

    /// `AutomationEngine.evaluate`: the wave, or for random a value held for each half cycle
    /// from a per-slot xorshift64.
    private mutating func waveValue(slot i: Int, phase: Double) -> Double {
        guard slots[i].isRandom else { return slots[i].shape.value(at: phase) }
        let p = phase - kFloor(phase)
        let step = Int(p * 2) % 2
        if step != state[i].randStep {
            var s = state[i].randState
            s ^= s << 13; s ^= s >> 7; s ^= s << 17
            state[i].randState = s
            state[i].randStep = step
            state[i].randValue = Double(s) / Double(UInt64.max) * 2.0 - 1.0
        }
        return state[i].randValue
    }

    /// `AutomationEngine.scaled`, minus the tempo branch (a plug-in has no tempo target).
    @inline(__always)
    private func scaled(_ wave: Double, _ s: LfoSlot) -> Double {
        let y = s.inverted ? -wave : wave
        let v = kRound(s.center + y * s.depth)
        return v < 0 ? 0 : (v > s.valueMax ? s.valueMax : v)
    }

    // MARK: Host sync

    /// The LFO clock's tempo for a given host tempo.
    func lfoBpm(hostTempo: Double) -> Double {
        let bpm: Double
        switch clock.mode {
        case .followHost: bpm = hostTempo * hostRatio
        case .fixedBpm:   bpm = clock.fixedBpm * fixedRatio
        }
        // TempoLimits.min ... 2 × TempoLimits.max, as literals: reading the `static let`s is an
        // opaque call that `@_noLocks` rejects. LfoKernelHostSyncTests pins them to TempoLimits.
        return bpm < 20 ? 20 : (bpm > 880 ? 880 : bpm)
    }

    /// LFO beats per host beat, in `.followHost` (before `lfoBpm`'s clamp).
    var hostRatio: Double { clock.perBar ? 4 / beatsPerBar : clock.ratio }

    /// LFO beats per beat of the fixed tempo, in `.fixedBpm`: four to each of its bars.
    var fixedRatio: Double { clock.fixedBeatsPerBar > 0 ? 4 / clock.fixedBeatsPerBar : 1 }

    /// The bar and the meter's beat, in LFO beats, for drawing a grid: the host's when following
    /// it, otherwise the fixed time signature's.
    var barLfoBeats: Double {
        clock.mode == .followHost ? beatsPerBar * hostRatio : clock.fixedBeatsPerBar * fixedRatio
    }
    var meterBeatLfoBeats: Double {
        clock.mode == .followHost ? meterBeat * hostRatio : clock.fixedMeterBeat * fixedRatio
    }

    /// Render one buffer: map the host's beat range onto LFO-clock ticks and evaluate each one
    /// at its sample offset. Real-time safe — no locks, no allocation.
    @_noLocks
    mutating func render(_ t: LfoHostTiming, into sink: inout LfoEventSink) {
        guard t.frames > 0, t.sampleRate > 0, t.tempo > 0 else { return }
        if t.beatsPerBar > 0 && t.meterBeat > 0 { beatsPerBar = t.beatsPerBar; meterBeat = t.meterBeat }
        let bpm = lfoBpm(hostTempo: t.tempo)
        let lfoBeatsInBuffer = Double(t.frames) / t.sampleRate * bpm / 60

        let start: Double
        var includeStart = false

        if t.playing {
            // A transport start, a locate or a cycle jump: the phase moves, so resend from here.
            let jumped = !wasPlaying || abs(t.beat - expectedBeat) > 0.01
            if jumped {
                resendAll()
                if !wasPlaying { reseed(); trigger(LfoSlot.oneShotOnPlay) }
                includeStart = true
            }
            wasPlaying = true
            expectedBeat = t.beat + Double(t.frames) / t.sampleRate * t.tempo / 60
            if clock.perBar && clock.mode == .followHost {
                // Count from the bar's downbeat, so every downbeat is a multiple of 4 LFO beats even
                // after a time-signature change. The bar number is the downbeat over the current
                // bar length: exact while the meter holds, and still a whole number after a change.
                let bars = kRound(t.barStart / beatsPerBar)
                start = bars * 4 + (t.beat - t.barStart) * (bpm / t.tempo)
            } else {
                start = t.beat * (bpm / t.tempo)
            }
            freeLfoBeat = start + lfoBeatsInBuffer
            displayBeat = freeLfoBeat
            displayRunning = true
        } else {
            if wasPlaying {
                wasPlaying = false
                sink.offset = 0
                if clock.onStop == .returnToRest { emitRest(into: &sink) }
                resendAll()
                includeStart = true
            }
            displayRunning = clock.whenStopped == .freeRun
            guard clock.whenStopped == .freeRun else { return }
            start = freeLfoBeat
            freeLfoBeat += lfoBeatsInBuffer
            displayBeat = freeLfoBeat
        }

        let a = start * Double(kPPQN)
        let b = (start + lfoBeatsInBuffer) * Double(kPPQN)
        var tick = includeStart ? Int(kFloor(a + 1e-9)) : -Int(kFloor(-(a - 1e-9)))   // floor / ceil
        let secondsPerTick = 60 / (bpm * Double(kPPQN))
        while Double(tick) < b - 1e-9 {
            let frac = (Double(tick) - a) / (b - a)
            sink.offset = Int32(max(0, min(t.frames - 1, Int(frac * Double(t.frames)))))
            evaluate(tick: tick, seconds: Double(tick) * secondsPerTick, into: &sink)
            tick += 1
        }
    }

    private mutating func emitRest(into sink: inout LfoEventSink) {
        var i = 0
        while i < Self.capacity {
            if slots[i].enabled, let m = slots[i].output.message(for: slots[i].restValue) { sink.emit(m) }
            i += 1
        }
    }
}

// ═════════════════════════════════════════════════════════════════════════════════════════════
// Everything the render thread runs lives in this one file. Debug builds compile file by file,
// and a function body in another file is opaque to `@_noLocks`, so a render-path type that moved
// out would fail the check in Debug (Release, whole-module, would still pass).
// ═════════════════════════════════════════════════════════════════════════════════════════════

// The plug-in's parameter layout, and everything needed to turn raw parameter values into an
// `LfoSlot` on the render thread.
//
// A host automates a parameter by delivering it inside the render call, so a slot has to be
// rebuilt there — and `LfoSlot.make` cannot run there (profile lookups, dictionaries, strings).
// `LfoParamTable` precomputes, off the render thread, every (device, parameter, track) binding and
// every rate, so `slot(...)` is pure arithmetic and `@_noLocks`. LfoParamTableTests requires it to
// build exactly the slot `LfoSlot.make` does, for every combination.

// MARK: - Addresses. A persistence contract: never renumber, only append.

/// Parameter addresses as saved in host projects and presets. Renumbering one silently rewires
/// every saved Logic project that uses the plug-in.
enum LfoParamAddress {
    /// The device menu: an index into LfoParamTable.devices, or `autoChoice` (state version 6): follow whichever
    /// device is connected. The device actually driven is `activeDevice`.
    static let device: UInt64      = 0
    static let clockMode: UInt64   = 1   // LfoClockSettings.Choice (state version 2)
    static let clockRatio: UInt64  = 2   // index into LfoClockSettings.ratios (state version 2)
    static let fixedBpm: UInt64    = 3
    static let whenStopped: UInt64 = 4   // LfoClockSettings.WhenStopped
    static let onStop: UInt64      = 5   // LfoClockSettings.OnStop
    /// The fixed tempo's time signature: beats per bar (1-16), and the beat unit as an index
    /// into `LfoParamNames.fixedUnits` (2, 4, 8, 16).
    static let fixedBeats: UInt64  = 6
    static let fixedUnit: UInt64   = 7
    /// The engine's own, never published or saved: the device in use (the device menu's choice, or under "auto" the
    /// connected one), and which devices are connected (a bit mask the plug-in's MIDI out reports: bit d = device d).
    /// The panel reads `activeDevice` to show that device's LFOs.
    static let activeDevice: UInt64 = 8
    static let foundDevices: UInt64 = 9

    /// How many devices the plug-in knows: LfoParamTable.devices.count, as a literal, which the render path can
    /// read (a test keeps the two equal). Adding a device means a new block of LFOs (`blockBase`), its param list in
    /// `LfoParamDescriptors`, and a state version bump.
    static let deviceCount = 3
    /// The device menu's "auto" value: after the devices, so each device's index keeps its meaning.
    static let autoChoice = 3

    /// The device to drive. A device chosen by hand is that device. Under "auto" it is the current one while that
    /// is connected, else the first connected one, else the current one (nothing changes while nothing is plugged
    /// in). One rule for every host.
    @inline(__always)
    static func resolveDevice(choice: Int, found: UInt32, current: Int) -> Int {
        if choice >= 0 && choice < deviceCount { return choice }
        let cur = min(max(current, 0), deviceCount - 1)
        if found == 0 || found & (UInt32(1) << UInt32(cur)) != 0 { return cur }
        var d = 0
        while d < deviceCount {
            if found & (UInt32(1) << UInt32(d)) != 0 { return d }
            d += 1
        }
        return cur
    }

    static let slotBase: UInt64   = 100
    static let slotStride: UInt64 = 20
    /// Offsets within a slot's block of `slotStride` addresses.
    enum Slot {
        static let on: UInt64       = 0
        static let track: UInt64    = 1   // 0 = master, 1...6
        /// Index into the OP-1 profile's `params`. Each device has its own parameter, so every
        /// one can carry fixed value strings (Logic's Controls view ignores the dynamic string
        /// callback and shows raw numbers otherwise). The slot uses the one for `device`.
        static let param: UInt64    = 2
        static let wave: UInt64     = 3   // index into LfoWave.allCases
        /// App rate index − 1 (0-24 → rates 1-25), so the value strings can start at 0.
        static let rate: UInt64     = 4
        static let center: UInt64   = 5   // 0-99 display scale
        static let depth: UInt64    = 6   // 0-99 display scale
        static let invert: UInt64   = 7
        static let mode: UInt64     = 8   // LfoSlot.loop / .oneShotOnPlay / .oneShotOnNote
        // 9 is reserved.
        // Offsets 10 and 11 were the TX-6's and TP-7's param before each device had its own LFOs (state version 5):
        // no longer published, kept only to read a saved state (`LfoStateMigration`).
        static let paramTX6: UInt64 = 10  // index into the TX-6 profile's `params`
        static let paramTP7: UInt64 = 11  // index into the TP-7 profile's `params`

        /// The param offset for a device index (LfoParamTable.devices order).
        @inline(__always)
        static func param(forDevice d: Int) -> UInt64 {
            d == 1 ? paramTX6 : (d == 2 ? paramTP7 : param)
        }
    }

    /// How many addresses one device's block of slots takes.
    static let blockSize: UInt64 = UInt64(LfoKernel.capacity) * slotStride

    /// Where device `d`'s block of LFOs starts (LfoParamTable.devices order). **Each device has its own set of
    /// LFOs**, saved and restored independently. The OP-1's is the original block, so a saved state keeps its
    /// meaning; the TX-6's and the TP-7's were added with state version 5. A function, not an array: the render
    /// path uses it.
    @inline(__always)
    static func blockBase(_ d: Int) -> UInt64 { slotBase + UInt64(min(max(d, 0), deviceCount - 1)) * blockStride }
    /// Between the starts of two devices' blocks (100, 300, 500): room for a block (`blockSize`) and its growth.
    static let blockStride: UInt64 = 200

    /// A slot's address in device `device`'s block (the OP-1's by default).
    static func slot(_ s: Int, _ offset: UInt64, device: Int = 0) -> UInt64 {
        blockBase(device) + UInt64(s) * slotStride + offset
    }

    /// Which device's block an address is in, and its slot and field; nil for a global or an unused address.
    @inline(__always)
    static func locate(_ address: UInt64) -> (device: Int, slot: Int, field: UInt64)? {
        var d = 0
        while d < deviceCount {
            let base = blockBase(d)
            if address >= base && address < base + blockSize {
                let rel = address - base
                return (d, Int(rel / slotStride), rel % slotStride)
            }
            d += 1
        }
        return nil
    }

    /// One past the highest address in use; sizes the raw value store.
    static let count = Int(slotBase + UInt64(deviceCount - 1) * blockStride + blockSize)
}

// MARK: - Table

struct LfoParamTable: ~Copyable {
    /// Device order of the `device` parameter. Append only.
    static let devices: [DeviceProfile] = [.op1Field, .tx6, .tp7]
    static let maxTrack = 6
    static let rateCount = 26          // indices 0...25; 0 is unused, as in the app
    static let waveCount = LfoWave.allCases.count

    /// The parameters the plug-in offers per device, in profile order. A slot's param index is a
    /// position in this list (not in the profile's `params`), and that order is a persistence
    /// contract: append only, as in the profile.
    static let params: [[ParamSpec]] = devices.map { profile in
        profile.params.filter { !leftOut($0, in: profile) }
    }

    /// Left out of the plug-in entirely: every parameter it cannot drive on any track (once shown
    /// as "(n/a)"). Removed deliberately, out of scope for now (2026-12-01):
    /// - **tempo** (the OP-1's `.virtualTempo`). In the app it retunes the app's own MIDI clock,
    ///   which the OP-1 follows. A plug-in has no such clock: Logic owns the tempo, no plug-in can
    ///   change it, and Logic drops clock and start/stop from a MIDI FX plug-in's output
    ///   (measured).
    /// - **TP-7 direction, play, play/stop** (`.transport`). In the app they go through
    ///   `ClockEngine`: MIDI start/continue/stop (dropped by Logic, as clock is), the tape's
    ///   direction state, and the stop/continue resync CC 18 needs because it is additive.
    /// - **TP-7 record, rec seq, cue rec, loop** (`lfoTargetable: false`). Out of the app's LFO
    ///   picker too: record can destroy a take, cue rec had no observable effect, and loop is a
    ///   state machine (in, then out, then off) that a sweep would only scramble.
    ///
    /// The first two groups need the plug-in to send to the device over its own CoreMIDI
    /// connection, with its own transport state: see "MIDI clock from the plug-in" in
    /// notes/RESEARCH.md. Bringing any of them back changes the indices after it, so it needs a
    /// state version and a migration (`LfoStateMigration`), as removing them did.
    static func leftOut(_ spec: ParamSpec, in profile: DeviceProfile) -> Bool {
        !(0...profile.trackCount).contains {
            !LfoOutput.compile(spec: spec, track: $0, profile: profile).isNone
        }
    }

    static let maxParams = params.map(\.count).max() ?? 0

    private struct Entry {
        var output: LfoOutput = .none
        var valueMax: Double = 127
        var restValue: Double = .nan       // NaN = none
        var defaultCenter: Double = .nan   // NaN = none
    }

    private struct WaveInfo {
        var wave: LfoWave
        var shape: LfoShape
        var cycleMultiplier: Double
        var isRandom: Bool
        var keepsFinal: Bool
        var finalWave: Double
    }

    private let entries: UnsafeMutablePointer<Entry>
    private let rateTicks: UnsafeMutablePointer<Int>
    private let freePeriods: UnsafeMutablePointer<Double>    // NaN = tempo-synced
    private let waves: UnsafeMutablePointer<WaveInfo>
    private let paramCounts: UnsafeMutablePointer<Int>
    // Copies of the computed statics: those are lazily initialised globals, which `@_noLocks`
    // (rightly) refuses on the render thread. Literal statics (`maxTrack`, `rateCount`) are fine.
    private let deviceCount: Int
    private let paramStride: Int
    private let waveCount: Int
    private let entryCount: Int
    /// `LfoClockSettings.ratios` values, by index.
    private let ratios: UnsafeMutablePointer<Double>
    let ratioCount: Int

    init() {
        deviceCount = Self.devices.count
        paramStride = Self.maxParams
        waveCount = Self.waveCount
        entryCount = deviceCount * paramStride * (Self.maxTrack + 1)
        entries = .allocate(capacity: entryCount)
        entries.initialize(repeating: Entry(), count: entryCount)
        paramCounts = .allocate(capacity: Self.devices.count)
        for (d, profile) in Self.devices.enumerated() {
            paramCounts[d] = Self.params[d].count
            for (j, spec) in Self.params[d].enumerated() {
                for t in 0...Self.maxTrack {
                    entries[(d * Self.maxParams + j) * (Self.maxTrack + 1) + t] = Entry(   // index(d, j, t)
                        output: LfoOutput.compile(spec: spec, track: t, profile: profile),
                        valueMax: spec.valueMax,
                        restValue: spec.restValue ?? .nan,
                        defaultCenter: spec.defaultCenter ?? .nan)
                }
            }
        }
        rateTicks = .allocate(capacity: Self.rateCount)
        freePeriods = .allocate(capacity: Self.rateCount)
        for r in 0..<Self.rateCount {
            rateTicks[r] = RATE_TICKS[r] ?? 4 * PPQN
            freePeriods[r] = FREE_RATE_SECONDS[r] ?? .nan
        }
        ratioCount = LfoClockSettings.ratios.count
        ratios = .allocate(capacity: ratioCount)
        for (i, r) in LfoClockSettings.ratios.enumerated() { ratios[i] = r.value }
        waves = .allocate(capacity: waveCount)
        for (i, w) in LfoWave.allCases.enumerated() {
            (waves + i).initialize(to: WaveInfo(wave: w, shape: LfoShape(w),
                                                cycleMultiplier: w.cycleMultiplier,
                                                isRandom: w == .random,
                                                keepsFinal: w.keepsFinalValue,
                                                finalWave: w.finalValue()))
        }
    }

    deinit {
        entries.deinitialize(count: entryCount); entries.deallocate()
        paramCounts.deallocate()
        rateTicks.deallocate(); freePeriods.deallocate()
        waves.deinitialize(count: waveCount); waves.deallocate()
        ratios.deallocate()
    }

    @inline(__always) private func index(_ d: Int, _ j: Int, _ t: Int) -> Int {
        (d * paramStride + j) * (Self.maxTrack + 1) + t
    }

    @inline(__always) private static func clampIndex(_ v: Int, _ hi: Int) -> Int {
        v < 0 ? 0 : (v > hi ? hi : v)
    }

    /// `LfoSlot.make`, from raw parameter values, without leaving the render thread's rules.
    /// Out-of-range indices are clamped; a parameter index past the device's list gives a
    /// disabled slot, as an unknown id does in `make`.
    @_noLocks
    func slot(device: Int, track: Int, param: Int, wave: Int, rate: Int,
              centerDisplay: Double, depthDisplay: Double, inverted: Bool, enabled: Bool,
              mode: UInt8 = LfoSlot.loop) -> LfoSlot {
        let d = Self.clampIndex(device, deviceCount - 1)
        guard param >= 0, param < paramCounts[d] else { return LfoSlot() }
        let t = Self.clampIndex(track, Self.maxTrack)
        let e = entries[index(d, param, t)]
        let w = waves[Self.clampIndex(wave, waveCount - 1)]
        let r = Self.clampIndex(rate, Self.rateCount - 1)

        var s = LfoSlot()
        s.output = e.output
        s.enabled = enabled && !e.output.isNone
        s.wave = w.wave
        s.shape = w.shape
        s.cycleMultiplier = w.cycleMultiplier
        s.isRandom = w.isRandom
        s.mode = mode > LfoSlot.oneShotOnNote ? LfoSlot.loop : mode
        s.keepsFinal = w.keepsFinal
        s.finalWave = w.finalWave
        let free = freePeriods[r]
        s.freePeriod = free.isNaN ? nil : free
        s.rateTicks = rateTicks[r]
        s.center = Self.nativeCenter(centerDisplay, e)
        s.depth = Self.nativeDepth(depthDisplay, e.valueMax)
        s.inverted = inverted
        s.valueMax = e.valueMax
        s.restValue = e.restValue.isNaN ? s.center : e.restValue
        return s
    }

    /// The clock ratio for a `clockRatio` parameter index, clamped.
    @inline(__always)
    func ratio(_ index: Int) -> Double { ratios[Self.clampIndex(index, ratioCount - 1)] }

    /// `ParamSpec.nativeDepth(fromDisplay:)`: `uiToMidi` for 7-bit, linear for wider ranges.
    @inline(__always) private static func nativeDepth(_ d: Double, _ valueMax: Double) -> Double {
        if valueMax == 127 { return Double((Int(d) * 127 + 98) / 99) }   // uiToMidi
        return d * valueMax / 99
    }

    /// `ParamSpec.nativeCenter(fromDisplay:)`: the default slider position maps exactly to the
    /// parameter's rest value.
    @inline(__always) private static func nativeCenter(_ d: Double, _ e: Entry) -> Double {
        if !e.defaultCenter.isNaN, !e.restValue.isNaN, d == e.defaultCenter { return e.restValue }
        return nativeDepth(d, e.valueMax)
    }
}


// MARK: - Defaults

/// The plug-in's factory state: the reference screenshot — OP-1 track 1, `p1` sine 84±15,
/// `p3` inverted 84±15, `p2` inverted 35±20, all rate "2", LFO clock = project.
enum LfoParamDefaults {
    /// A new slot on the TX-6 / TP-7 starts on that device's first parameter an LFO can drive
    /// on track 1.
    private static func firstDrivable(_ device: Int) -> Float {
        let profile = LfoParamTable.devices[device]
        return Float(LfoParamTable.params[device].firstIndex {
            !LfoOutput.compile(spec: $0, track: 1, profile: profile).isNone
        } ?? 0)
    }

    static func value(_ address: UInt64) -> Float {
        switch address {
        case LfoParamAddress.device:      return Float(LfoParamAddress.autoChoice)   // follow the connected device
        case LfoParamAddress.clockMode:   return 0          // project (LfoClockSettings.Choice)
        case LfoParamAddress.clockRatio:  return Float(LfoClockSettings.defaultRatioIndex)   // × 1
        case LfoParamAddress.fixedBpm:    return 120
        case LfoParamAddress.whenStopped: return 0          // silent
        case LfoParamAddress.onStop:      return 1          // reset: each parameter's neutral value, else the LFO's centre
        case LfoParamAddress.fixedBeats:  return 4          // 4/4
        case LfoParamAddress.fixedUnit:   return 1
        default: break
        }
        guard let located = LfoParamAddress.locate(address) else { return 0 }
        let slot = located.slot
        let field = located.field
        // The TX-6's and the TP-7's sets start with every LFO off, so plugging one in moves nothing until you ask.
        if located.device != 0 {
            switch field {
            case LfoParamAddress.Slot.on:     return 0
            case LfoParamAddress.Slot.track:  return 1
            case LfoParamAddress.Slot.param:  return firstDrivable(located.device)
            case LfoParamAddress.Slot.wave:   return Float(LfoWave.allCases.firstIndex(of: .sine) ?? 0)
            case LfoParamAddress.Slot.rate:   return 6
            case LfoParamAddress.Slot.center: return 49
            case LfoParamAddress.Slot.depth:  return 20
            default:                          return 0
            }
        }
        let op1 = LfoParamTable.params[0]
        let index = { (id: String) in Float(op1.firstIndex { $0.id == id } ?? 0) }
        // (on, param, center, depth, invert) per slot; the rest share track 1, sine, rate "2". An untouched slot is
        // centred on 49: the middle of the 0-99 display (CC 64, flat on the OP-1's own scale, shows as 49).
        let preset: [(Float, Float, Float, Float, Float)] = [
            (1, index("par 1"), 84, 15, 0),   // 84 + 15 = 99: the top of the range, never past it
            (1, index("par 3"), 84, 15, 1),
            (1, index("par 2"), 35, 20, 1),
            (0, index("par 4"), 49, 20, 0),
            (0, index("fx 1"), 49, 20, 0),
            (0, index("fx 2"), 49, 20, 0),
            (0, index("fx 3"), 49, 20, 0),
            (0, index("fx 4"), 49, 20, 0),
        ]
        let p = preset[min(slot, preset.count - 1)]
        switch field {
        case LfoParamAddress.Slot.on:     return p.0
        case LfoParamAddress.Slot.track:  return 1
        case LfoParamAddress.Slot.param:  return p.1
        case LfoParamAddress.Slot.paramTX6: return firstDrivable(1)
        case LfoParamAddress.Slot.paramTP7: return firstDrivable(2)
        case LfoParamAddress.Slot.wave:   return Float(LfoWave.allCases.firstIndex(of: .sine) ?? 0)
        case LfoParamAddress.Slot.rate:   return 6          // rate index 7, "2" = 8 beats
        case LfoParamAddress.Slot.center: return p.2
        case LfoParamAddress.Slot.depth:  return p.3
        case LfoParamAddress.Slot.invert: return p.4
        default:                          return 0
        }
    }
}

// MARK: - Render core

/// One host event going into a render call, in a form that needs no host API: a parameter change
/// or an incoming MIDI message. The Audio Unit converts its `AURenderEvent` list into these
/// (`LfoRenderCore.render(sampleTime:timing:events:)`); another host's shell fills them directly
/// (`render(sampleTime:timing:inEvents:count:)`), so the engine itself is host-neutral.
struct LfoInEvent: Equatable {
    static let kindParameter: UInt8 = 0
    static let kindMIDI: UInt8 = 1

    var kind: UInt8 = kindParameter
    /// MIDI only: the absolute host sample time, "immediate" already resolved to a buffer offset.
    var sampleTime: Int64 = 0
    /// Parameter only: the frozen address (`LfoParamAddress`) and the new value.
    var address: UInt64 = 0
    var value: Float = 0
    /// MIDI only: the message (at most three bytes), as passed through.
    var length: UInt8 = 0
    var status: UInt8 = 0
    var data1: UInt8 = 0
    var data2: UInt8 = 0

    static func parameter(_ address: UInt64, _ value: Float) -> LfoInEvent {
        LfoInEvent(kind: kindParameter, address: address, value: value)
    }

    static func midi(at sampleTime: Int64, length: Int, _ status: UInt8, _ data1: UInt8, _ data2: UInt8) -> LfoInEvent {
        LfoInEvent(kind: kindMIDI, sampleTime: sampleTime, length: UInt8(min(max(length, 0), 3)),
                   status: status, data1: data1, data2: data2)
    }
}

/// One MIDI message leaving the plug-in, at an absolute host sample time.
struct LfoOutEvent: Equatable {
    var sampleTime: Int64
    var length: UInt8
    var status: UInt8
    var data1: UInt8
    var data2: UInt8
}

/// Everything the plug-in does per render call, between the host's event list and the MIDI it
/// hands back: parameter events, off-thread parameter edits, the kernel, and merging generated
/// CCs with the MIDI passing through. The `AUAudioUnit` subclass (extension only) is glue around
/// this, so all of the logic is unit-testable in the app's test target.
///
/// Threads: `render` is the render thread's; `set(_:_:)` and `value(_:)` may be called from any
/// other thread. Off-thread edits go through a small lock-protected mailbox that `render` only
/// ever *tries* to take — it never waits; a busy mailbox is drained on the next buffer.
/// The panel's view of the engine (see `LfoRenderCore.displaySnapshot`).
struct LfoDisplaySnapshot: Equatable {
    var lfoBeat: Double
    var lfoBpm: Double
    var running: Bool
    /// Per slot: the last value sent, 0…1 of the parameter's range, or −1 for none.
    var levels: [Double]
    /// The host's bar and its meter's beat, in LFO beats; 0 when unknown (fixed bpm).
    var barBeats: Double = 0
    var meterBeat: Double = 0
    /// The host's tempo (quarter notes) and time signature in quarter notes: 6/8 → 3 and 0.5.
    var hostTempo: Double = 0
    var hostBeatsPerBar: Double = 4
    var hostMeterBeat: Double = 1

    /// "6/8".
    var meter: String {
        guard hostMeterBeat > 0 else { return "" }
        return "\(Int((hostBeatsPerBar / hostMeterBeat).rounded()))/\(Int((4 / hostMeterBeat).rounded()))"
    }
}

struct LfoRenderCore: ~Copyable {
    var kernel = LfoKernel()
    let table = LfoParamTable()
    /// False when the host gives no transport state (some hosts, and AUM without a clock): the
    /// LFOs then free-run, or they would never move.
    var hostHasTransport = true

    static let kernelCapacity = 1024
    static let outCapacity = 2048
    /// Host events per buffer the Audio Unit path can convert (never expected to fill; counted).
    static let inCapacity = 2048
    private(set) var outCount = 0
    /// Events that did not fit in this buffer's output (never expected; counted, not allocated).
    private(set) var dropped = 0
    /// Host events the Audio Unit path could not convert for lack of room (never expected; counted).
    private(set) var inDropped = 0

    private let raw: UnsafeMutablePointer<Float>          // render thread's parameter values
    private let mirror: UnsafeMutablePointer<Float>       // latest value from either side, for hosts/UI
    private let dirty: UnsafeMutablePointer<Bool>         // per slot
    private var globalsDirty = true
    private let mailboxLock: UnsafeMutablePointer<os_unfair_lock>
    private let mailbox: UnsafeMutablePointer<Float>
    private let mailboxFlags: UnsafeMutablePointer<Bool>
    private let mailboxAny: UnsafeMutablePointer<Bool>
    private let kernelEvents: UnsafeMutablePointer<LfoKernelEvent>
    let out: UnsafeMutablePointer<LfoOutEvent>
    private let inBuf: UnsafeMutablePointer<LfoInEvent>   // the AU path's converted host events
    /// Written at the end of every render for the plug-in panel; read with `displaySnapshot()`.
    /// Layout: [0] LFO beat, [1] LFO bpm, [2] running (0/1), [3 + slot] last value as 0…1 or −1.
    private let display: UnsafeMutablePointer<Double>
    /// beat, bpm, running, bar, meter beat, host tempo, host bar, host meter beat, then one level
    /// per slot.
    private static let displayHeader = 8
    private static let displayCount = displayHeader + LfoKernel.capacity

    init() {
        let n = LfoParamAddress.count
        raw = .allocate(capacity: n); mirror = .allocate(capacity: n)
        mailbox = .allocate(capacity: n); mailboxFlags = .allocate(capacity: n)
        for a in 0..<n {
            let v = LfoParamDefaults.value(UInt64(a))
            raw[a] = v; mirror[a] = v; mailbox[a] = 0; mailboxFlags[a] = false
        }
        dirty = .allocate(capacity: LfoKernel.capacity)
        dirty.initialize(repeating: true, count: LfoKernel.capacity)
        mailboxLock = .allocate(capacity: 1); mailboxLock.initialize(to: os_unfair_lock())
        mailboxAny = .allocate(capacity: 1); mailboxAny.initialize(to: false)
        kernelEvents = .allocate(capacity: Self.kernelCapacity)
        out = .allocate(capacity: Self.outCapacity)
        inBuf = .allocate(capacity: Self.inCapacity)
        display = .allocate(capacity: Self.displayCount)
        display.initialize(repeating: 0, count: Self.displayCount)
    }

    deinit {
        raw.deallocate(); mirror.deallocate(); mailbox.deallocate(); mailboxFlags.deallocate()
        dirty.deallocate(); mailboxLock.deallocate(); mailboxAny.deallocate()
        kernelEvents.deallocate(); out.deallocate(); inBuf.deallocate(); display.deallocate()
    }

    // MARK: Any thread

    /// A parameter set outside the render call (the plug-in's UI, a host's `setValue`).
    /// Blocks briefly on the mailbox lock — never call from the render thread.
    func set(_ address: UInt64, _ value: Float) {
        guard Int(address) < LfoParamAddress.count, address != LfoParamAddress.activeDevice else { return }
        mirror[Int(address)] = value
        if address == LfoParamAddress.device || address == LfoParamAddress.foundDevices {
            // So the panel shows the device in use at once, even before the next render (the render thread then
            // resolves it the same way from the same values).
            let a = Int(LfoParamAddress.activeDevice)
            mirror[a] = Float(LfoParamAddress.resolveDevice(
                choice: Int(mirror[Int(LfoParamAddress.device)].rounded()),
                found: UInt32(max(0, mirror[Int(LfoParamAddress.foundDevices)])), current: Int(mirror[a].rounded())))
        }
        os_unfair_lock_lock(mailboxLock)
        mailbox[Int(address)] = value
        mailboxFlags[Int(address)] = true
        mailboxAny.pointee = true
        os_unfair_lock_unlock(mailboxLock)
    }

    /// The latest value of a parameter, whichever side set it. A racy read of an aligned Float,
    /// which is atomic on every Apple CPU; at worst it is one buffer old.
    func value(_ address: UInt64) -> Float {
        return Int(address) < LfoParamAddress.count ? mirror[Int(address)] : 0
    }

    /// What the panel draws: the LFO clock and each slot's last output. Racy reads of aligned
    /// Doubles (atomic on every Apple CPU) written once per buffer; at worst one buffer old.
    func displaySnapshot() -> LfoDisplaySnapshot {
        var levels = [Double](repeating: -1, count: LfoKernel.capacity)
        for i in 0..<LfoKernel.capacity { levels[i] = display[Self.displayHeader + i] }
        return LfoDisplaySnapshot(lfoBeat: display[0], lfoBpm: display[1], running: display[2] > 0.5,
                                  levels: levels, barBeats: display[3], meterBeat: display[4],
                                  hostTempo: display[5], hostBeatsPerBar: display[6], hostMeterBeat: display[7])
    }

    // MARK: Render thread

    /// Process one buffer for the Audio Unit. `events` is the host's render event list (parameter
    /// changes and incoming MIDI, in time order); it is converted to `LfoInEvent`s in a fixed
    /// buffer and rendered by the host-neutral path below. Afterwards `out[0..<outCount]` holds
    /// the MIDI to send: the incoming MIDI passed through, and the LFO messages, merged in time
    /// order.
    @_noLocks
    mutating func render(sampleTime: Int64, timing: LfoHostTiming,
                         events: UnsafePointer<AURenderEvent>?) {
        var n = 0
        var e = events
        while let ev = e {
            switch ev.pointee.head.eventType {
            case .parameter, .parameterRamp:
                if n < Self.inCapacity {
                    inBuf[n] = LfoInEvent.parameter(ev.pointee.parameter.parameterAddress, ev.pointee.parameter.value)
                    n += 1
                } else { inDropped += 1 }
            case .MIDI:
                if n < Self.inCapacity {
                    let m = ev.pointee.MIDI
                    inBuf[n] = LfoInEvent.midi(at: Self.absolute(m.eventSampleTime, sampleTime),
                                               length: Int(m.length), m.data.0, m.data.1, m.data.2)
                    n += 1
                } else { inDropped += 1 }
            default:
                break
            }
            e = UnsafePointer(ev.pointee.head.next)
        }
        renderEvents(sampleTime: sampleTime, timing: timing, events: UnsafePointer(inBuf), count: n)
    }

    /// Process one buffer for any other host. `inEvents` (`count` of them, in time order) are the
    /// parameter changes and incoming MIDI; MIDI sample times are absolute, like `sampleTime`.
    /// Afterwards `out[0..<outCount]` is as above.
    @_noLocks
    mutating func render(sampleTime: Int64, timing: LfoHostTiming,
                         inEvents: UnsafePointer<LfoInEvent>?, count: Int) {
        renderEvents(sampleTime: sampleTime, timing: timing, events: inEvents, count: count)
    }

    @_noLocks
    private mutating func renderEvents(sampleTime: Int64, timing: LfoHostTiming,
                                       events: UnsafePointer<LfoInEvent>?, count: Int) {
        outCount = 0
        drainMailbox()
        let n = events == nil ? 0 : (count < 0 ? 0 : count)
        var noteOn = false

        // Parameter events. Applied at the start of the buffer, not at their sample offset:
        // a parameter here is a setting, not audio, so sub-buffer timing does not matter.
        var i = 0
        while i < n {
            let ev = events.unsafelyUnwrapped[i]
            if ev.kind == LfoInEvent.kindParameter {
                apply(ev.address, ev.value)
            } else if ev.length >= 3, ev.status & 0xF0 == 0x90, ev.data2 > 0 {
                noteOn = true
            }
            i += 1
        }
        rebuild()
        // A note anywhere in this buffer starts the on-note one-shots (from the buffer's first
        // tick: a setting, not audio, so sub-buffer timing does not matter).
        if noteOn { kernel.trigger(LfoSlot.oneShotOnNote) }

        var sink = LfoEventSink(base: kernelEvents, capacity: Self.kernelCapacity)
        kernel.render(timing, into: &sink)
        dropped += sink.dropped
        publishDisplay(tempo: timing.tempo)

        // Merge incoming MIDI (pass-through) with the kernel's events, both already in order.
        var k = 0
        var m = 0
        while true {
            // Next incoming MIDI event, skipping everything else.
            while m < n, events.unsafelyUnwrapped[m].kind != LfoInEvent.kindMIDI { m += 1 }
            let haveIn = m < n
            let haveK = k < sink.count
            if !haveIn && !haveK { break }
            let inTime: Int64 = haveIn ? events.unsafelyUnwrapped[m].sampleTime : 0
            let kTime: Int64 = haveK ? sampleTime + Int64(kernelEvents[k].offset) : 0
            if haveIn && (!haveK || inTime <= kTime) {
                let ev = events.unsafelyUnwrapped[m]
                push(LfoOutEvent(sampleTime: inTime, length: ev.length,
                                 status: ev.status, data1: ev.data1, data2: ev.data2))
                m += 1
            } else {
                let ke = kernelEvents[k]
                push(LfoOutEvent(sampleTime: kTime, length: 3,
                                 status: ke.status, data1: ke.data1, data2: ke.data2))
                k += 1
            }
        }
    }

    /// A host event time as an absolute sample time. "Immediate" (optionally plus an offset)
    /// means "at this buffer's start (+ offset)".
    @inline(__always)
    private static func absolute(_ t: AUEventSampleTime, _ bufferStart: Int64) -> Int64 {
        let immediate = Int64(bitPattern: 0xFFFF_FFFF_0000_0000)   // AUEventSampleTimeImmediate
        if t >= immediate && t < immediate + 0x1_0000_0000 { return bufferStart + (t - immediate) }
        return t
    }

    @inline(__always)
    private func publishDisplay(tempo: Double) {
        display[0] = kernel.displayBeat
        display[1] = kernel.lfoBpm(hostTempo: tempo)
        display[2] = kernel.displayRunning ? 1 : 0
        display[3] = kernel.barLfoBeats
        display[4] = kernel.meterBeatLfoBeats
        display[5] = tempo
        display[6] = kernel.beatsPerBar
        display[7] = kernel.meterBeat
        var i = 0
        while i < LfoKernel.capacity {
            let v = kernel.lastSent(i)
            let top = kernel.slot(i).valueMax
            display[Self.displayHeader + i] = v < 0 || top <= 0 ? -1 : v / top
            i += 1
        }
    }

    @inline(__always)
    private mutating func push(_ ev: LfoOutEvent) {
        if outCount < Self.outCapacity { out[outCount] = ev; outCount += 1 } else { dropped += 1 }
    }

    /// Off-thread edits, if the mailbox is free right now. Never waits.
    private mutating func drainMailbox() {
        let lock = mailboxLock   // a trivial pointer; capturing `self` would retain
        guard _unsafePerformance({ os_unfair_lock_trylock(lock) }) else { return }
        if mailboxAny.pointee {
            var a = 0
            while a < LfoParamAddress.count {
                if mailboxFlags[a] {
                    mailboxFlags[a] = false
                    apply(UInt64(a), mailbox[a])
                }
                a += 1
            }
            mailboxAny.pointee = false
        }
        _unsafePerformance { os_unfair_lock_unlock(lock) }
    }

    private mutating func apply(_ address: UInt64, _ value: Float) {
        let a = Int(address)
        // The device in use is the engine's own: worked out here, never set from outside.
        guard a >= 0, a < LfoParamAddress.count, address != LfoParamAddress.activeDevice else { return }
        raw[a] = value
        mirror[a] = value
        if address < LfoParamAddress.slotBase {
            globalsDirty = true
            if address == LfoParamAddress.device || address == LfoParamAddress.foundDevices { resolveDevice() }
        } else if let loc = LfoParamAddress.locate(address), loc.slot < LfoKernel.capacity {
            // Only the active device's LFOs are built; another device's set waits in `raw` until it is selected
            // (a device change marks every slot).
            if loc.device == activeDevice { dirty[loc.slot] = true }
        }
    }

    /// The device in use, from the device menu and the connected devices (`LfoParamAddress.resolveDevice`). A change
    /// rebuilds every slot from that device's own LFOs.
    private mutating func resolveDevice() {
        let a = Int(LfoParamAddress.activeDevice)
        let current = activeDevice
        let next = LfoParamAddress.resolveDevice(choice: index(LfoParamAddress.device),
                                                 found: UInt32(max(0, raw[Int(LfoParamAddress.foundDevices)])),
                                                 current: current)
        raw[a] = Float(next)
        mirror[a] = Float(next)
        if next != current { markAllSlotsDirty() }
    }

    /// The device in use, for the render thread (the MIDI out sends to its port).
    var activeDeviceIndex: Int { activeDevice }

    /// The device in use (always a valid index).
    @inline(__always)
    private var activeDevice: Int { min(max(index(LfoParamAddress.activeDevice), 0), LfoParamAddress.deviceCount - 1) }

    private func markAllSlotsDirty() {
        var i = 0
        while i < LfoKernel.capacity { dirty[i] = true; i += 1 }
    }

    @inline(__always)
    private func index(_ address: UInt64) -> Int { Int(kRound(Double(raw[Int(address)]))) }
    @inline(__always)
    private func flag(_ address: UInt64) -> Bool { raw[Int(address)] >= 0.5 }

    /// Rebuild what changed: the clock settings, and any slot whose parameters moved.
    private mutating func rebuild() {
        if globalsDirty {
            globalsDirty = false
            // LfoClockSettings.Choice, as literals (an enum's init is an opaque call here).
            let choice = index(LfoParamAddress.clockMode)
            kernel.clock.mode = choice == 1 ? .fixedBpm : .followHost
            kernel.clock.perBar = choice != 1 && choice != 2
            kernel.clock.ratio = table.ratio(index(LfoParamAddress.clockRatio))
            kernel.clock.fixedBpm = Double(raw[Int(LfoParamAddress.fixedBpm)])
            // n/d in quarter notes: n × 4/d beats to the bar, each 4/d long (d = 2, 4, 8, 16).
            let beats = Double(min(max(index(LfoParamAddress.fixedBeats), 1), 16))
            let unit = Double(2 << min(max(index(LfoParamAddress.fixedUnit), 0), 3))
            kernel.clock.fixedBeatsPerBar = beats * 4 / unit
            kernel.clock.fixedMeterBeat = 4 / unit
            kernel.clock.onStop = flag(LfoParamAddress.onStop) ? .returnToRest : .hold
        }
        // Without host transport, free-run regardless of the setting.
        kernel.clock.whenStopped = (!hostHasTransport || flag(LfoParamAddress.whenStopped)) ? .freeRun : .silent

        let device = activeDevice
        let block = LfoParamAddress.blockBase(device)   // the active device's own LFOs
        var i = 0
        while i < LfoKernel.capacity {
            if dirty[i] {
                dirty[i] = false
                let base = block + UInt64(i) * LfoParamAddress.slotStride
                kernel.setSlot(i, table.slot(
                    device: device,
                    track: index(base + LfoParamAddress.Slot.track),
                    param: index(base + LfoParamAddress.Slot.param),
                    wave: index(base + LfoParamAddress.Slot.wave),
                    rate: index(base + LfoParamAddress.Slot.rate) + 1,
                    centerDisplay: kRound(Double(raw[Int(base + LfoParamAddress.Slot.center)])),
                    depthDisplay: kRound(Double(raw[Int(base + LfoParamAddress.Slot.depth)])),
                    inverted: flag(base + LfoParamAddress.Slot.invert),
                    enabled: flag(base + LfoParamAddress.Slot.on),
                    mode: UInt8(truncatingIfNeeded: index(base + LfoParamAddress.Slot.mode))))
            }
            i += 1
        }
    }
}
