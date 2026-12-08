import XCTest
import Darwin
@testable import op1_lfo_hero

// MARK: - Helpers

/// Runs `body` with a fixed-capacity sink and returns what it emitted.
private func collect(capacity: Int = 4096,
                     _ body: (inout LfoEventSink) -> Void) -> [LfoKernelEvent] {
    let buf = UnsafeMutablePointer<LfoKernelEvent>.allocate(capacity: capacity)
    defer { buf.deallocate() }
    var sink = LfoEventSink(base: buf, capacity: capacity)
    body(&sink)
    return (0..<sink.count).map { buf[$0] }
}

private func bytes(_ e: LfoKernelEvent) -> [UInt8] { [e.status, e.data1, e.data2] }

/// The three chips in the reference screenshot: OP-1 track 1, rate "2" (index 7, 8 beats).
private func screenshotKernel() -> LfoKernel {
    var k = LfoKernel()
    let p = DeviceProfile.op1Field
    k.setSlot(0, .make(profile: p, track: 1, paramId: "par 1", wave: .sine, rateIndex: 7,
                       centerDisplay: 85, depthDisplay: 15, inverted: false))
    k.setSlot(1, .make(profile: p, track: 1, paramId: "par 3", wave: .sine, rateIndex: 7,
                       centerDisplay: 85, depthDisplay: 15, inverted: true))
    k.setSlot(2, .make(profile: p, track: 1, paramId: "par 2", wave: .sine, rateIndex: 7,
                       centerDisplay: 35, depthDisplay: 20, inverted: true))
    k.clock.ratio = 2.0 / 3.0
    return k
}

/// Plays `seconds` of host time through `render` and returns every event with its absolute
/// sample position.
private func play(_ k: inout LfoKernel, tempo: Double = 130, sampleRate: Double = 48_000,
                  frames: Int = 512, seconds: Double = 30, startBeat: Double = 0)
    -> [(sample: Int, event: LfoKernelEvent)] {
    var out: [(Int, LfoKernelEvent)] = []
    // Rounded up, as the Scripter simulator's loop does (`i < seconds * sr / frames`).
    let buffers = Int((seconds * sampleRate / Double(frames)).rounded(.up))
    for i in 0..<buffers {
        let beat = startBeat + Double(i * frames) / sampleRate * tempo / 60
        let t = LfoHostTiming(playing: true, beat: beat, tempo: tempo,
                              sampleRate: sampleRate, frames: frames)
        for e in collect({ k.render(t, into: &$0) }) { out.append((i * frames + Int(e.offset), e)) }
    }
    return out
}

// MARK: - Parity with the app's engine

/// The kernel must put exactly the bytes on the wire that the app's `AutomationEngine` +
/// `Controller` do, tick for tick. If this fails, the plug-in and the app disagree about what
/// an LFO is — fix the maths, never the expectation.
final class LfoKernelParityTests: XCTestCase {

    /// `AutomationEngine` and `Controller` are main-actor isolated; releasing one as a local at
    /// the end of a test crashes the Swift runtime in `swift_task_deinitOnExecutor` (see
    /// `LfoRestartOnPlayTests`). Keep them alive for the life of the test case.
    private var keepAlive: [AnyObject] = []

    /// Every LFO-targetable parameter of every device, on master, track 1 and the last track,
    /// cycling through every deterministic wave and every tempo-synced rate.
    func testEveryParameterMatchesAutomationEngine() {
        let waves = LfoWave.allCases.filter { $0 != .random }
        var cases = 0
        for profile in [DeviceProfile.op1Field, .tx6, .tp7] {
            for (pi, spec) in profile.params.enumerated() where spec.lfoTargetable {
                for track in [0, 1, profile.trackCount] {
                    if track > 0, let r = spec.availableTracks, !r.contains(track) { continue }
                    // The app never puts a master-only parameter on a track (it switches the master on for it);
                    // the kernel drives the master then (LfoTrackRuleTests).
                    if track > 0, spec.isMasterOnly { continue }
                    let wave = waves[(pi + track) % waves.count]
                    let rate = 1 + (pi + track) % 8
                    let inverted = (pi + track) % 2 == 1
                    let center = Double((pi * 37 + track * 11) % 100)
                    let depth = Double((pi * 13 + 5) % 60)
                    assertParity(profile, spec, track: track, wave: wave, rate: rate,
                                 center: center, depth: depth, inverted: inverted)
                    cases += 1
                }
            }
        }
        XCTAssertGreaterThan(cases, 100)
    }

    /// The screenshot settings specifically, and the clamp at 127 that 85 ± 15 runs into.
    func testScreenshotChips() {
        let p = DeviceProfile.op1Field
        for (id, c, d, inv) in [("par 1", 85.0, 15.0, false), ("par 3", 85, 15, true),
                                ("par 2", 35, 20, true)] {
            assertParity(p, p.param(id)!, track: 1, wave: .sine, rate: 7,
                         center: c, depth: d, inverted: inv)
        }
    }

    func testAllWavesAllRatesOnOneParameter() {
        let p = DeviceProfile.op1Field
        let spec = p.param("fx 2")!
        for wave in LfoWave.allCases where wave != .random {
            for rate in 1...8 {
                for inv in [false, true] {
                    assertParity(p, spec, track: 3, wave: wave, rate: rate,
                                 center: 50, depth: 49, inverted: inv)
                }
            }
        }
    }

    private func assertParity(_ profile: DeviceProfile, _ spec: ParamSpec, track: Int,
                              wave: LfoWave, rate: Int, center: Double, depth: Double,
                              inverted: Bool, file: StaticString = #filePath, line: UInt = #line) {
        let ticks = Int(Double(RATE_TICKS[rate]!) * wave.cycleMultiplier) * 2 + 7

        // The app.
        let dest = RecordingDestination()
        let ctrl = Controller(router: dest)
        ctrl.setProfile(profile)
        let engine = AutomationEngine()
        engine.controller = ctrl
        engine.setProfile(profile)
        keepAlive += [dest, ctrl, engine]
        engine.add(LfoClip(deviceId: profile.id, track: track, paramId: spec.id, wave: wave,
                           rateTicks: RATE_TICKS[rate]!,
                           depth: spec.nativeDepth(fromDisplay: depth),
                           centerValue: spec.nativeCenter(fromDisplay: center),
                           inverted: inverted, loop: true, originalValue: 0))
        var app: [[Int]] = []
        for tick in 0..<ticks {
            let before = dest.packets.count
            engine.onTick(tick)
            for pkt in dest.packets[before...] { app.append([tick] + pkt.map(Int.init)) }
        }

        // The kernel.
        var k = LfoKernel()
        k.setSlot(0, .make(profile: profile, track: track, paramId: spec.id, wave: wave,
                           rateIndex: rate, centerDisplay: center, depthDisplay: depth,
                           inverted: inverted))
        var kern: [[Int]] = []
        for tick in 0..<ticks {
            for e in collect({ k.evaluate(tick: tick, seconds: 0, into: &$0) }) {
                kern.append([tick] + bytes(e).map(Int.init))
            }
        }

        XCTAssertEqual(kern, app,
                       "\(profile.id) \(spec.id) track \(track) \(wave) rate \(rate) "
                       + "\(center)±\(depth) inv \(inverted)", file: file, line: line)
    }

    /// Random can't match value for value (the app seeds from the system RNG, the plug-in from a
    /// saved seed so bounces repeat), but it must have the same shape: a new held value at each
    /// half cycle and nothing in between.
    func testRandomHoldsForHalfCycles() {
        var k = LfoKernel()
        k.setSlot(0, .make(profile: .op1Field, track: 1, paramId: "fx 1", wave: .random,
                           rateIndex: 4, centerDisplay: 50, depthDisplay: 49, inverted: false))
        var sendTicks: [Int] = []
        for tick in 0..<(24 * 8) where !collect({ k.evaluate(tick: tick, seconds: 0, into: &$0) }).isEmpty {
            sendTicks.append(tick)
        }
        XCTAssertFalse(sendTicks.isEmpty)
        XCTAssertTrue(sendTicks.allSatisfy { $0 % 12 == 0 }, "\(sendTicks)")
    }

    func testRandomRepeatsAcrossPlaybacks() {
        func run() -> [[UInt8]] {
            var k = LfoKernel()
            k.setSlot(0, .make(profile: .op1Field, track: 1, paramId: "fx 1", wave: .random,
                               rateIndex: 4, centerDisplay: 50, depthDisplay: 49, inverted: false))
            return play(&k, seconds: 5).map { bytes($0.event) }
        }
        XCTAssertEqual(run(), run())
    }

    func testNothingAPlugInMustNotDrive() {
        let op1 = DeviceProfile.op1Field
        XCTAssertEqual(LfoOutput.compile(spec: op1.param("tempo")!, track: 0, profile: op1), .none)
        for profile in [DeviceProfile.op1Field, .tx6, .tp7] {
            for spec in profile.params {
                for track in 0...profile.trackCount {
                    guard let b = profile.binding(spec, track: track) else { continue }
                    let out = LfoOutput.compile(spec: spec, track: track, profile: profile)
                    switch b {
                    case .transport, .virtualTempo:
                        XCTAssertEqual(out, .none, "\(profile.id) \(spec.id) must not be driven")
                    case .cc(_, _, .relative):
                        XCTAssertEqual(out, .none, "\(profile.id) \(spec.id) is relative")
                    default:
                        break
                    }
                }
            }
        }
    }
}

// MARK: - Host sync

final class LfoKernelHostSyncTests: XCTestCase {

    /// 130 bpm × 2/3 = 86.67 bpm LFO clock; rate "2" = 8 LFO beats = 12 host beats = 3 bars.
    func testScreenshotCycleIsThreeBarsAt130() {
        var k = screenshotKernel()
        XCTAssertEqual(k.lfoBpm(hostTempo: 130), 86.666_666, accuracy: 1e-4)
        let events = play(&k, seconds: 30)
        let samplesPerBeat = 48_000.0 * 60 / 130
        let p1 = events.filter { $0.event.data1 == 46 }

        // One cycle later, the same value at the same point in the bar.
        let at = { (beat: Double) in p1.last { Double($0.sample) <= beat * samplesPerBeat + 1 }!.event.data2 }
        for beat in stride(from: 0.5, to: 12, by: 0.75) {
            XCTAssertEqual(at(beat), at(beat + 12), "beat \(beat)")
        }
        // Peak a quarter of the way through: host beat 3 (clamped at 127 since 110 + 20 > 127).
        XCTAssertEqual(at(3), 127)
        // Trough three quarters through: host beat 9 → 110 - 20.
        XCTAssertEqual(at(9), 90)
    }

    /// Values the Scripter port (tools/logic/op1-lfo-hero.js) produced in its own simulator.
    func testMatchesScripterSimulator() {
        var k = screenshotKernel()
        let events = play(&k, seconds: 30)
        func values(_ cc: UInt8) -> [Int] { events.filter { $0.event.data1 == cc }.map { Int($0.event.data2) } }
        XCTAssertEqual(Array(values(46).prefix(4)), [110, 111, 112, 113])
        XCTAssertEqual(Array(values(48).prefix(4)), [110, 109, 108, 107])
        XCTAssertEqual(Array(values(47).prefix(4)), [45, 44, 43, 42])
        XCTAssertEqual(values(46).min(), 90);  XCTAssertEqual(values(46).max(), 127)
        XCTAssertEqual(values(47).min(), 19);  XCTAssertEqual(values(47).max(), 71)
        XCTAssertEqual(events.count, 1356)   // what the Scripter simulator sent in 30 s
        XCTAssertTrue(events.allSatisfy { $0.event.status == 0xB0 })   // channel 1
    }

    /// Render output must be the tick-by-tick evaluation, just placed at sample offsets — and the
    /// same whatever the buffer size or sample rate.
    func testBufferSizeAndSampleRateDoNotChangeOutput() {
        var reference: [[UInt8]]? = nil
        for sr in [44_100.0, 48_000.0] {
            for frames in [64, 512, 1024] {
                var k = screenshotKernel()
                let events = play(&k, sampleRate: sr, frames: frames, seconds: 12)
                let seq = events.map { bytes($0.event) }
                // Each event lands within one sample of its tick's exact time.
                let samplesPerLfoTick = sr * 60 / (130 * 2.0 / 3.0) / 24
                XCTAssertTrue(events.allSatisfy { e in
                    let ticks = Double(e.sample) / samplesPerLfoTick
                    return abs(ticks - ticks.rounded()) * samplesPerLfoTick < 1.0 + 1e-6   // floor() to a whole sample
                }, "sr \(sr) frames \(frames)")
                if let r = reference {
                    let n = min(r.count, seq.count) - 8   // a run may stop a tick short of the other
                    XCTAssertEqual(Array(seq.prefix(n)), Array(r.prefix(n)), "sr \(sr) frames \(frames)")
                } else {
                    reference = seq
                }
            }
        }
    }

    func testLoopJumpResendsFromTheLoopStart() {
        var k = screenshotKernel()
        _ = play(&k, seconds: 2)                         // playing from beat 0
        let t = LfoHostTiming(playing: true, beat: 0, tempo: 130, sampleRate: 48_000, frames: 512)
        let afterJump = collect { k.render(t, into: &$0) }
        // Every slot resends its beat-0 value at the first sample, even though values repeat.
        XCTAssertEqual(afterJump.prefix(3).map(bytes),
                       [[0xB0, 46, 110], [0xB0, 48, 110], [0xB0, 47, 45]])
        XCTAssertTrue(afterJump.prefix(3).allSatisfy { $0.offset == 0 })
    }

    func testStartMidSongStartsMidWave() {
        var k = screenshotKernel()
        // Host beat 3 = LFO tick 48 = a quarter of the way through: p1's peak.
        let t = LfoHostTiming(playing: true, beat: 3, tempo: 130, sampleRate: 48_000, frames: 512)
        let first = collect { k.render(t, into: &$0) }
        XCTAssertEqual(first.first.map(bytes), [0xB0, 46, 127])
    }

    func testStopHoldsByDefaultAndCanReturnToRest() {
        let stop = LfoHostTiming(playing: false, beat: 4, tempo: 130, sampleRate: 48_000, frames: 512)

        var hold = screenshotKernel()
        _ = play(&hold, seconds: 1)
        XCTAssertTrue(collect { hold.render(stop, into: &$0) }.isEmpty)

        var rest = screenshotKernel()
        rest.clock.onStop = .returnToRest
        _ = play(&rest, seconds: 1)
        XCTAssertEqual(collect { rest.render(stop, into: &$0) }.map(bytes),
                       [[0xB0, 46, 110], [0xB0, 48, 110], [0xB0, 47, 45]])
        // And nothing more while stopped.
        XCTAssertTrue(collect { rest.render(stop, into: &$0) }.isEmpty)
    }

    func testFreeRunWhileStopped() {
        var k = screenshotKernel()
        k.clock.whenStopped = .freeRun
        var sent = 0
        for _ in 0..<400 {
            let t = LfoHostTiming(playing: false, beat: 0, tempo: 130, sampleRate: 48_000, frames: 512)
            sent += collect { k.render(t, into: &$0) }.count
        }
        XCTAssertGreaterThan(sent, 100)
    }

    // MARK: 4 per bar (the host's time signature)

    private func meter(_ beat: Double, _ beatsPerBar: Double, _ meterBeat: Double, barStart: Double? = nil,
                       tempo: Double = 130) -> LfoHostTiming {
        LfoHostTiming(playing: true, beat: beat, tempo: tempo, sampleRate: 48_000, frames: 512,
                      beatsPerBar: beatsPerBar, meterBeat: meterBeat,
                      barStart: barStart ?? (beat / beatsPerBar).rounded(.down) * beatsPerBar)
    }

    /// 6/8 is 3 quarter notes a bar, so 4 LFO beats a bar is × 4/3, and rate "2" (8 LFO beats)
    /// is exactly 2 bars: the same value at the same point of every second bar.
    func testPerBarFitsFourLfoBeatsToEachBarIn68() {
        var k = screenshotKernel()
        k.clock.perBar = true
        var p1: [(beat: Double, value: UInt8)] = []
        var beat = 0.0
        for _ in 0..<1_000 {
            for e in collect({ k.render(meter(beat, 3, 0.5), into: &$0) }) where e.data1 == 46 {
                p1.append((beat + Double(e.offset) / 48_000 * 130 / 60, e.data2))
            }
            beat += 512.0 / 48_000 * 130 / 60
        }
        XCTAssertEqual(k.lfoBpm(hostTempo: 130), 130 * 4 / 3, accuracy: 1e-9)
        XCTAssertEqual(k.barLfoBeats, 4, accuracy: 1e-12)
        XCTAssertEqual(k.meterBeatLfoBeats, 2.0 / 3, accuracy: 1e-12)
        let at = { (b: Double) in p1.last { $0.beat <= b + 1e-9 }!.value }
        for b in stride(from: 0.25, to: 6, by: 0.5) {
            XCTAssertEqual(at(b), at(b + 6), "beat \(b)")      // 2 bars of 6/8 later
        }
        XCTAssertEqual(at(1.5), 127)   // a quarter of the cycle: half a bar in, the peak
    }

    /// In 4/4, 4 per bar is × 1: byte for byte the same.
    func testPerBarIn44IsTimesOne() {
        var a = screenshotKernel(); a.clock.perBar = true
        var b = screenshotKernel(); b.clock.ratio = 1
        var beat = 0.0
        for _ in 0..<300 {
            let ea = collect { a.render(meter(beat, 4, 1), into: &$0) }
            let eb = collect { b.render(meter(beat, 4, 1), into: &$0) }
            XCTAssertEqual(ea, eb)
            beat += 512.0 / 48_000 * 130 / 60
        }
    }

    /// After a time-signature change, each downbeat is still a multiple of 4 LFO beats.
    func testPerBarCountsFromTheDownbeat() {
        var k = screenshotKernel()
        k.clock.perBar = true
        // Two bars of 4/4 (beats 0-8), then 6/8: its first bar starts at host beat 8.
        _ = collect { k.render(meter(8, 3, 0.5, barStart: 8), into: &$0) }
        let perBuffer = 512.0 / 48_000 * (130 * 4 / 3) / 60
        let atDownbeat = k.displayBeat - perBuffer
        XCTAssertEqual(atDownbeat.truncatingRemainder(dividingBy: 4), 0, accuracy: 1e-9)
    }

    /// The other ratios ignore the meter: saved projects keep their meaning.
    func testRatiosIgnoreTheMeter() {
        var k = screenshotKernel()
        _ = collect { k.render(meter(5, 3, 0.5), into: &$0) }
        XCTAssertEqual(k.lfoBpm(hostTempo: 130), 130 * 2 / 3, accuracy: 1e-9)
        XCTAssertEqual(k.displayBeat, (5 + 512.0 / 48_000 * 130 / 60) * 2 / 3, accuracy: 1e-9)
        XCTAssertEqual(k.barLfoBeats, 2, accuracy: 1e-12)       // a 6/8 bar at × 2/3
    }

    func testFixedBpmIgnoresHostTempo() {
        var k = screenshotKernel()
        k.clock.mode = .fixedBpm
        k.clock.fixedBpm = 86.67
        XCTAssertEqual(k.lfoBpm(hostTempo: 130), 86.67)
        XCTAssertEqual(k.lfoBpm(hostTempo: 90), 86.67)
    }

    func testPitchBendIsFourteenBit() {
        var k = LfoKernel()
        let p = DeviceProfile.op1Field
        k.setSlot(0, .make(profile: p, track: 0, paramId: "op1.pitchbend", wave: .sine, rateIndex: 5,
                           centerDisplay: 49, depthDisplay: 30, inverted: false))
        let first = collect { k.evaluate(tick: 0, seconds: 0, into: &$0) }
        XCTAssertEqual(first.map(bytes), [[0xE0, 0x00, 0x40]])   // 8192 = no bend, channel 1
    }

    func testOverflowIsCountedNotAllocated() {
        var k = screenshotKernel()
        let buf = UnsafeMutablePointer<LfoKernelEvent>.allocate(capacity: 2)
        defer { buf.deallocate() }
        var sink = LfoEventSink(base: buf, capacity: 2)
        k.evaluate(tick: 0, seconds: 0, into: &sink)
        XCTAssertEqual(sink.count, 2)
        XCTAssertEqual(sink.dropped, 1)
    }
}

// MARK: - Real-time safety

/// Real-time safety is enforced at compile time: `render` and `evaluate` are `@_noLocks`, so the
/// compiler rejects any lock, allocation, reference-count operation or opaque call on the render
/// path, in Debug and Release. (A runtime malloc counter was tried first: on the iOS 26
/// allocator `malloc_logger` gave different counts in different processes and could abort the
/// test host, so it was removed.)
///
/// Satisfying the check meant restating a few things inside LfoKernel.swift. These tests pin
/// each restatement to its original so they cannot drift apart.
final class LfoKernelRestatementTests: XCTestCase {

    func testClockResolutionMatchesTheApp() {
        XCTAssertEqual(kPPQN, PPQN)
    }

    /// The tempo clamp in `lfoBpm` is written as literals.
    func testTempoClampMatchesTempoLimits() {
        var k = LfoKernel()
        k.clock.mode = .fixedBpm
        k.clock.fixedBpm = 1
        XCTAssertEqual(k.lfoBpm(hostTempo: 120), TempoLimits.min)
        k.clock.fixedBpm = 10_000
        XCTAssertEqual(k.lfoBpm(hostTempo: 120), TempoLimits.max * 2)
    }

    /// `LfoShape.value(at:)` must be bit-identical to `LfoWave.value(at:)`.
    func testShapesAreBitIdenticalToLfoWave() {
        for wave in LfoWave.allCases {
            let shape = LfoShape(wave)
            for i in 0..<10_000 {
                let phase = Double(i) / 10_000
                XCTAssertEqual(shape.value(at: phase).bitPattern, wave.value(at: phase).bitPattern,
                               "\(wave) at \(phase)")
            }
        }
    }

    /// The render-safe rounding must equal `Double.rounded` exactly, including the halfway cases
    /// and the value just below a half that `floor(x + 0.5)` gets wrong.
    func testRenderRoundingMatchesStdlib() {
        var k = LfoKernel()
        let spec = DeviceProfile.op1Field.param("fx 1")!
        for raw in stride(from: -3.0, through: 130.0, by: 0.125) + [0.49999999999999994, 2.5, -2.5, 126.5] {
            k.setSlot(0, LfoSlot(enabled: true, wave: .hold, shape: .hold, center: raw, depth: 0,
                                 output: LfoOutput.compile(spec: spec, track: 1, profile: .op1Field)))
            let got = collect { k.evaluate(tick: 0, seconds: 0, into: &$0) }.first?.data2
            let want = UInt8(max(0, min(127, raw.rounded())))
            XCTAssertEqual(got, want, "\(raw)")
        }
    }
}

// MARK: - One-shots

final class LfoKernelOneShotTests: XCTestCase {

    /// p1 on track 1, rate "5" (1 beat = 24 LFO ticks), 50 ± 40 → rest = centre = uiToMidi(50) = 65.
    private func oneShotKernel(_ wave: LfoWave = .sine, mode: UInt8) -> LfoKernel {
        var k = LfoKernel()
        k.setSlot(0, .make(profile: .op1Field, track: 1, paramId: "par 1", wave: wave, rateIndex: 4,
                           centerDisplay: 50, depthDisplay: 40, inverted: false, mode: mode))
        return k
    }

    func testOnPlayRunsOneCycleThenRests() {
        var k = oneShotKernel(mode: LfoSlot.oneShotOnPlay)
        let events = play(&k, seconds: 5)
        let samplesPerLfoTick = 48_000 * 60 / (130 * 2.0 / 3.0) / 24
        XCTAssertFalse(events.isEmpty)
        // Everything happens within the first cycle (24 ticks) plus the tick that ends it.
        XCTAssertTrue(events.allSatisfy { Double($0.sample) <= 25 * samplesPerLfoTick }, "\(events.map(\.sample))")
        XCTAssertEqual(events.first?.event.data2, 65)          // starts at the beginning of the wave
        XCTAssertEqual(events.last?.event.data2, 65)           // and returns to rest
        XCTAssertGreaterThan(Set(events.map(\.event.data2)).count, 10)
    }

    func testOnPlayFiresAgainOnTheNextPlay() {
        var k = oneShotKernel(mode: LfoSlot.oneShotOnPlay)
        _ = play(&k, seconds: 2)
        let stop = LfoHostTiming(playing: false, beat: 4, tempo: 130, sampleRate: 48_000, frames: 512)
        _ = collect { k.render(stop, into: &$0) }
        XCTAssertFalse(play(&k, seconds: 2).isEmpty)
    }

    func testOnNoteIsSilentUntilTriggered() {
        var k = oneShotKernel(mode: LfoSlot.oneShotOnNote)
        XCTAssertTrue(play(&k, seconds: 2).isEmpty)
        k.trigger(LfoSlot.oneShotOnNote)
        XCTAssertFalse(play(&k, seconds: 2, startBeat: 4.333).isEmpty)
    }

    /// A slope one-shot ends on its top value and stays there, as in the app.
    func testSlopeEndsOnItsFinalValue() {
        var k = oneShotKernel(.slope, mode: LfoSlot.oneShotOnPlay)
        let events = play(&k, seconds: 5)
        XCTAssertEqual(events.last?.event.data2, 65 + 52 > 127 ? 127 : UInt8(65 + 52))   // centre + uiToMidi(40)
    }

    func testLoopSlotsIgnoreTriggers() {
        var a = screenshotKernel(), b = screenshotKernel()
        b.trigger(LfoSlot.oneShotOnNote)
        b.trigger(LfoSlot.oneShotOnPlay)
        XCTAssertEqual(play(&a, seconds: 3).map { bytes($0.event) }, play(&b, seconds: 3).map { bytes($0.event) })
    }
}
