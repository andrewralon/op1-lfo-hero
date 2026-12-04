import XCTest
import AudioToolbox
@testable import op1_lfo_hero

// MARK: - Parameter table

/// The render thread rebuilds slots from raw parameter values through `LfoParamTable`. It must
/// produce exactly the slot `LfoSlot.make` does, or host automation would behave differently
/// from the same settings made any other way.
final class LfoParamTableTests: XCTestCase {

    func testTableMatchesMakeForEveryParameterTrackAndWave() {
        let table = LfoParamTable()
        var compared = 0
        for (d, profile) in LfoParamTable.devices.enumerated() {
            for (j, spec) in LfoParamTable.params[d].enumerated() {
                for track in 0...LfoParamTable.maxTrack {
                    for (w, wave) in LfoWave.allCases.enumerated() {
                        let rate = 1 + (j + track + w) % 25
                        let center = Double((j * 31 + track * 7 + w) % 100)
                        let depth = Double((j * 17 + w * 3) % 100)
                        let inverted = (j + w) % 2 == 0
                        let mode = UInt8((j + w) % 3)
                        let made = LfoSlot.make(profile: profile, track: track, paramId: spec.id,
                                                wave: wave, rateIndex: rate, centerDisplay: center,
                                                depthDisplay: depth, inverted: inverted, mode: mode)
                        let built = table.slot(device: d, track: track, param: j, wave: w, rate: rate,
                                               centerDisplay: center, depthDisplay: depth,
                                               inverted: inverted, enabled: true, mode: mode)
                        XCTAssertEqual(built, made, "\(profile.id) \(spec.id) track \(track) \(wave)")
                        compared += 1
                    }
                }
            }
        }
        XCTAssertGreaterThan(compared, 1000)
    }

    /// Where a parameter's default slider position maps to its rest value (pitch bend 49 → 8192).
    func testDefaultCentreMapsToRestValue() {
        let table = LfoParamTable()
        let j = LfoParamTable.params[0].firstIndex { $0.id == "op1.pitchbend" }!
        let s = table.slot(device: 0, track: 0, param: j, wave: 0, rate: 5, centerDisplay: 49,
                           depthDisplay: 10, inverted: false, enabled: true)
        XCTAssertEqual(s.center, 8192)
    }

    func testOutOfRangeIndicesAreClampedOrDisabled() {
        let table = LfoParamTable()
        XCTAssertFalse(table.slot(device: 9, track: 99, param: 9_999, wave: 99, rate: 99,
                                  centerDisplay: 50, depthDisplay: 50, inverted: false, enabled: true).enabled)
        XCTAssertNoThrow(table.slot(device: -1, track: -1, param: 0, wave: -1, rate: -1,
                                    centerDisplay: 0, depthDisplay: 0, inverted: false, enabled: true))
    }

    func testAddressesNeverOverlap() {
        var seen = Set<UInt64>()
        let globals: [UInt64] = [LfoParamAddress.device, LfoParamAddress.clockMode, LfoParamAddress.clockRatio,
                                 LfoParamAddress.fixedBpm, LfoParamAddress.whenStopped, LfoParamAddress.onStop,
                                 LfoParamAddress.fixedBeats, LfoParamAddress.fixedUnit]
        for a in globals { XCTAssertTrue(seen.insert(a).inserted) }
        for d in 0..<LfoParamTable.devices.count {
            for s in 0..<LfoKernel.capacity {
                for f: UInt64 in 0..<LfoParamAddress.slotStride {
                    XCTAssertTrue(seen.insert(LfoParamAddress.slot(s, f, device: d)).inserted, "device \(d) slot \(s) field \(f)")
                }
            }
        }
        XCTAssertEqual(seen.max().map { Int($0) + 1 }, LfoParamAddress.count)
    }

    /// The frozen layout, spelled out. If this fails, saved Logic projects would load wrong.
    func testAddressLayoutIsFrozen() {
        XCTAssertEqual([LfoParamAddress.device, LfoParamAddress.clockMode, LfoParamAddress.clockRatio,
                        LfoParamAddress.fixedBpm, LfoParamAddress.whenStopped, LfoParamAddress.onStop,
                        LfoParamAddress.fixedBeats, LfoParamAddress.fixedUnit], Array(0...7))
        XCTAssertEqual(LfoParamAddress.slot(0, LfoParamAddress.Slot.on), 100)
        XCTAssertEqual(LfoParamAddress.slot(2, LfoParamAddress.Slot.depth), 146)
        XCTAssertEqual(LfoParamAddress.slot(7, LfoParamAddress.Slot.invert), 247)
        XCTAssertEqual(LfoParamTable.devices.map(\.id), ["op1", "tx6", "tp7"])
        XCTAssertEqual(LfoParamAddress.slot(0, LfoParamAddress.Slot.paramTX6), 110)
        XCTAssertEqual(LfoParamAddress.slot(0, LfoParamAddress.Slot.paramTP7), 111)
        XCTAssertEqual(LfoParamAddress.Slot.param(forDevice: 0), LfoParamAddress.Slot.param)
        XCTAssertEqual(LfoParamAddress.Slot.param(forDevice: 1), LfoParamAddress.Slot.paramTX6)
        XCTAssertEqual(LfoParamAddress.Slot.param(forDevice: 2), LfoParamAddress.Slot.paramTP7)
    }
}

// MARK: - Render core

final class LfoRenderCoreTests: XCTestCase {

    private func timing(_ beat: Double, playing: Bool = true, frames: Int = 512) -> LfoHostTiming {
        LfoHostTiming(playing: playing, beat: beat, tempo: 130, sampleRate: 48_000, frames: frames)
    }

    private func outs(_ core: borrowing LfoRenderCore) -> [LfoOutEvent] {
        (0..<core.outCount).map { core.out[$0] }
    }

    /// The factory state is the reference screenshot's three LFOs, following the project's bars:
    /// same bytes as the kernel set up by hand.
    func testDefaultsAreTheScreenshotFollowingTheProject() {
        XCTAssertEqual(LfoParamDefaults.value(LfoParamAddress.clockMode), Float(LfoClockSettings.Choice.project.rawValue))
        XCTAssertEqual(LfoClockSettings.ratios[Int(LfoParamDefaults.value(LfoParamAddress.clockRatio))].value, 1)
        var core = LfoRenderCore()
        var reference = LfoKernel()
        reference.clock.perBar = true
        let p = DeviceProfile.op1Field
        for (i, (id, c, d, inv)) in [("par 1", 84.0, 15.0, false), ("par 3", 84, 15, true),
                                     ("par 2", 35, 20, true)].enumerated() {
            reference.setSlot(i, .make(profile: p, track: 1, paramId: id, wave: .sine, rateIndex: 7,
                                       centerDisplay: c, depthDisplay: d, inverted: inv))
        }
        let beatsPerBuffer = 512.0 / 48_000 * 130 / 60
        for i in 0..<2_000 {
            let t = timing(Double(i) * beatsPerBuffer)
            core.render(sampleTime: Int64(i * 512), timing: t, events: nil)
            let buf = UnsafeMutablePointer<LfoKernelEvent>.allocate(capacity: 64)
            defer { buf.deallocate() }
            var sink = LfoEventSink(base: buf, capacity: 64)
            reference.render(t, into: &sink)
            let want = (0..<sink.count).map { LfoOutEvent(sampleTime: Int64(i * 512) + Int64(buf[$0].offset),
                                                          length: 3, status: buf[$0].status,
                                                          data1: buf[$0].data1, data2: buf[$0].data2) }
            XCTAssertEqual(outs(core), want, "buffer \(i)")
        }
    }

    /// Host automation arrives as a parameter event inside the render call.
    func testParameterEventInTheRenderListTakesEffect() {
        var core = LfoRenderCore()
        core.render(sampleTime: 0, timing: timing(0), events: nil)
        XCTAssertEqual(outs(core).first.map { [$0.status, $0.data1, $0.data2] }, [0xB0, 46, 108])   // uiToMidi(84)

        // Move slot 1's centre from 84 to 20 → CC 46 now centres on uiToMidi(20) = 26.
        var ev = AURenderEvent(parameter: AUParameterEvent(
            next: nil, eventSampleTime: 512, eventType: .parameter, reserved: (0, 0, 0),
            rampDurationSampleFrames: 0,
            parameterAddress: LfoParamAddress.slot(0, LfoParamAddress.Slot.center), value: 20))
        let beatsPerBuffer = 512.0 / 48_000 * 130 / 60
        withUnsafePointer(to: &ev) { core.render(sampleTime: 512, timing: timing(beatsPerBuffer), events: $0) }
        XCTAssertEqual(core.value(LfoParamAddress.slot(0, LfoParamAddress.Slot.center)), 20)

        // Values go out on LFO ticks, as in the app, so the new centre is heard at the next one:
        // tick 1 → 26 + 20 × sin(2π/192) = 26.65 → 27.
        var first: UInt8? = outs(core).first { $0.data1 == 46 }?.data2
        var i = 2
        while first == nil && i < 10 {
            core.render(sampleTime: Int64(i * 512), timing: timing(Double(i) * beatsPerBuffer), events: nil)
            first = outs(core).first { $0.data1 == 46 }?.data2
            i += 1
        }
        XCTAssertEqual(first, 27)
    }

    /// The plug-in UI or `setValue` from another thread lands on the next buffer.
    func testOffThreadSetLandsOnTheNextBuffer() {
        var core = LfoRenderCore()
        core.render(sampleTime: 0, timing: timing(0), events: nil)
        let done = expectation(description: "set")
        let c = UnsafeMutablePointer<LfoRenderCore>.allocate(capacity: 1)
        c.initialize(to: core)
        DispatchQueue.global().async {
            c.pointee.set(LfoParamAddress.slot(0, LfoParamAddress.Slot.on), 0)
            done.fulfill()
        }
        wait(for: [done], timeout: 2)
        c.pointee.render(sampleTime: 512, timing: timing(512.0 / 48_000 * 130 / 60, frames: 48_000), events: nil)
        let sent = (0..<c.pointee.outCount).map { c.pointee.out[$0] }
        XCTAssertTrue(sent.allSatisfy { $0.data1 != 46 }, "slot 1 is off; nothing on CC 46")
        XCTAssertTrue(sent.contains { $0.data1 == 48 })
        c.deinitialize(count: 1); c.deallocate()
    }

    /// Notes pass through, merged with the LFO messages in time order.
    func testMidiPassesThroughInTimeOrder() {
        var core = LfoRenderCore()
        var noteOff = AURenderEvent(MIDI: AUMIDIEvent(next: nil, eventSampleTime: 47_000, eventType: .MIDI,
                                                     reserved: 0, length: 3, cable: 0, data: (0x80, 60, 0)))
        withUnsafeMutablePointer(to: &noteOff) { off in
            var noteOn = AURenderEvent(MIDI: AUMIDIEvent(next: off, eventSampleTime: 10, eventType: .MIDI,
                                                        reserved: 0, length: 3, cable: 0, data: (0x90, 60, 100)))
            withUnsafePointer(to: &noteOn) { core.render(sampleTime: 0, timing: timing(0, frames: 48_000), events: $0) }
        }
        let sent = outs(core)
        XCTAssertEqual(sent.map(\.sampleTime), sent.map(\.sampleTime).sorted())
        XCTAssertTrue(sent.contains { $0.status == 0x90 && $0.sampleTime == 10 })
        XCTAssertTrue(sent.contains { $0.status == 0x80 && $0.sampleTime == 47_000 })
        XCTAssertGreaterThan(sent.filter { $0.status == 0xB0 }.count, 30)
    }

    /// Switching device re-targets every slot: TX-6 track 1 is channel 1 too, but its param list
    /// differs, so the same index names a different parameter.
    func testDeviceSwitchRetargetsSlots() {
        var core = LfoRenderCore()
        core.set(LfoParamAddress.device, 1)   // tx6
        let tx6 = DeviceProfile.tx6
        typealias F = LfoParamAddress.Slot
        let j = LfoParamTable.params[1].firstIndex { LfoOutput.compile(spec: $0, track: 2, profile: tx6) != .none }!
        // The TX-6's own LFOs (they start off).
        core.set(LfoParamAddress.slot(0, F.on, device: 1), 1)
        core.set(LfoParamAddress.slot(0, F.param, device: 1), Float(j))
        core.set(LfoParamAddress.slot(0, F.track, device: 1), 2)
        core.render(sampleTime: 0, timing: timing(0), events: nil)
        let want = LfoOutput.compile(spec: LfoParamTable.params[1][j], track: 2, profile: tx6)
        guard case .cc(let status, let number, _) = want else { return XCTFail("not a CC: \(want)") }
        XCTAssertTrue(outs(core).contains { $0.status == status && $0.data1 == number })
    }

    /// No transport from the host (or AUM with its clock off): free-run instead of staying silent.
    func testNoHostTransportFreeRuns() {
        var core = LfoRenderCore()
        core.hostHasTransport = false
        var count = 0
        for i in 0..<200 {
            core.render(sampleTime: Int64(i * 512), timing: timing(0, playing: false), events: nil)
            count += core.outCount
        }
        XCTAssertGreaterThan(count, 20)
    }

    func testStoppedWithTransportIsSilent() {
        var core = LfoRenderCore()
        var count = 0
        for i in 0..<200 {
            core.render(sampleTime: Int64(i * 512), timing: timing(0, playing: false), events: nil)
            count += core.outCount
        }
        XCTAssertEqual(count, 0)
    }

    /// The panel's snapshot: where the LFO clock is, its tempo, and what each slot last sent.
    func testDisplaySnapshotFollowsTheHost() {
        var core = LfoRenderCore()
        var beat = 0.0
        for i in 0..<100 {
            core.render(sampleTime: Int64(i * 512), timing: timing(beat), events: nil)
            beat += 512.0 / 48_000 * 130 / 60
        }
        let snap = core.displaySnapshot()
        XCTAssertTrue(snap.running)
        // Following the project, in 4/4: four LFO beats a bar is × 1.
        XCTAssertEqual(snap.lfoBpm, 130, accuracy: 1e-9)
        XCTAssertEqual(snap.lfoBeat, beat, accuracy: 1e-6)   // end of the last buffer
        XCTAssertEqual(snap.meter, "4/4")
        XCTAssertEqual(snap.levels.count, LfoKernel.capacity)
        for i in 0..<3 { XCTAssert((0...1).contains(snap.levels[i]), "slot \(i + 1): \(snap.levels[i])") }
        for i in 3..<LfoKernel.capacity { XCTAssertEqual(snap.levels[i], -1, "slot \(i + 1) is off") }
        // Slot 1 is 84±15: its last value is in the top of the range.
        XCTAssertGreaterThan(snap.levels[0], 0.69)
    }

    /// The lfo clock and multiplier menus are saved indices, frozen from the first release
    /// (state version 2): new ratios go at the end.
    func testClockMenusAreFrozen() {
        XCTAssertEqual(LfoParamNames.clockModes, ["project", "fixed", "multiplier"])
        XCTAssertEqual(LfoClockSettings.ratios.map(\.label),
                       ["× 1/4", "× 1/2", "× 2/3", "× 3/4", "× 1", "× 4/3", "× 3/2", "× 2", "× 4"])
        let frozen: [Double] = [0.25, 0.5, 2.0 / 3.0, 0.75, 1, 4.0 / 3.0, 1.5, 2, 4]
        XCTAssertEqual(LfoClockSettings.ratios.map(\.value), frozen)
        XCTAssertEqual(LfoParamNames.fixedUnits, ["2", "4", "8", "16"])
        XCTAssertEqual(LfoParamNames.onStop, ["hold", "reset"])
    }

    /// Version 1 (before release): mode follow host / fixed bpm, and the ratio list
    /// × 1/2, × 2/3, × 3/4, × 1, × 4/3, × 3/2, × 2, follow project, × 1/4, × 4.
    func testVersion1ClockMigrates() {
        typealias M = LfoStateMigration
        let project = Float(LfoClockSettings.Choice.project.rawValue)
        let fixed = Float(LfoClockSettings.Choice.fixed.rawValue)
        let multiplier = Float(LfoClockSettings.Choice.multiplier.rawValue)
        func ratio(_ label: String) -> Float { Float(LfoClockSettings.ratios.firstIndex { $0.label == label }!) }
        XCTAssertEqual(M.clockFromV1(mode: 0, ratio: 7).choice, project)          // follow project
        XCTAssertEqual(M.clockFromV1(mode: 0, ratio: 1).choice, multiplier)       // × 2/3
        XCTAssertEqual(M.clockFromV1(mode: 0, ratio: 1).ratio, ratio("× 2/3"))
        XCTAssertEqual(M.clockFromV1(mode: 0, ratio: 8).ratio, ratio("× 1/4"))
        XCTAssertEqual(M.clockFromV1(mode: 0, ratio: 9).ratio, ratio("× 4"))
        XCTAssertEqual(M.clockFromV1(mode: 1, ratio: 7).choice, fixed)
        XCTAssertEqual(M.clockFromV1(mode: 1, ratio: 3).ratio, ratio("× 1"))
        XCTAssertEqual(M.clockFromV1(mode: 0, ratio: 99).choice, multiplier)      // clamped to × 4
    }

    /// What the plug-in leaves out (`LfoParamTable.leftOut`): exactly the parameters it cannot
    /// drive on any track: the OP-1's tempo and seven TP-7 entries. Nothing else is missing.
    func testUndrivableParamsAreLeftOut() {
        let leftOut: [[String]] = [
            ["tempo"],
            [],
            ["tp7.rec", "tp7.direction", "tp7.playPress", "tp7.play", "tp7.recSeq", "tp7.cueRec", "tp7.loop"],
        ]
        for (d, profile) in LfoParamTable.devices.enumerated() {
            XCTAssertEqual(LfoParamTable.params[d].map(\.id),
                           profile.params.map(\.id).filter { !leftOut[d].contains($0) }, profile.id)
            for spec in LfoParamTable.params[d] {
                XCTAssertTrue((0...profile.trackCount).contains {
                    LfoOutput.compile(spec: spec, track: $0, profile: profile) != .none
                }, "\(profile.id) \(spec.id)")
            }
            XCTAssertFalse(LfoParamNames.params(device: d).contains { $0.contains("(n/a)") }, profile.id)
        }
    }

    /// Saved param indices are remapped by id. Versions 1-2 indexed the whole profile (OP-1
    /// tempo at 3); version 3 the profile without tempo (the TP-7's seven still in).
    func testSavedParamIndicesMigrate() {
        typealias M = LfoStateMigration
        for (version, d) in [(2, 0), (2, 1), (2, 2), (3, 0), (3, 1), (3, 2)] {
            let profile = LfoParamTable.devices[d]
            let old = version <= 2 ? profile.params : profile.params.filter { $0.role != .tempo }
            for (i, spec) in old.enumerated() {
                let new = M.param(fromVersion: version, device: d, index: Float(i))
                if let j = LfoParamTable.params[d].firstIndex(where: { $0.id == spec.id }) {
                    XCTAssertEqual(new, Float(j), "v\(version) \(profile.id) \(spec.id)")
                } else {
                    XCTAssertNil(new, "v\(version) \(profile.id) \(spec.id)")
                }
            }
        }
        XCTAssertNil(M.param(fromVersion: 2, device: 0, index: 3))                    // tempo
        XCTAssertEqual(M.param(fromVersion: 2, device: 0, index: 4), 3)               // par 1
        XCTAssertEqual(M.param(fromVersion: 3, device: 0, index: 3), 3)               // par 1, already
        XCTAssertEqual(M.param(fromVersion: 2, device: 0, index: 99), 99)             // out of range: as is
    }

    func testPerBarFromTheParameterAndTheSnapshotsBars() {
        var core = LfoRenderCore()
        core.set(LfoParamAddress.clockMode, Float(LfoClockSettings.Choice.project.rawValue))
        let t = LfoHostTiming(playing: true, beat: 0, tempo: 130, sampleRate: 48_000, frames: 512,
                              beatsPerBar: 3, meterBeat: 0.5, barStart: 0)
        core.render(sampleTime: 0, timing: t, events: nil)
        let snap = core.displaySnapshot()
        XCTAssertEqual(snap.lfoBpm, 130 * 4 / 3, accuracy: 1e-9)
        XCTAssertEqual(snap.barBeats, 4, accuracy: 1e-12)
        XCTAssertEqual(snap.meterBeat, 2.0 / 3, accuracy: 1e-12)
        XCTAssertEqual(snap.hostTempo, 130)
        XCTAssertEqual(snap.meter, "6/8")

        // Fixed: its own bars, whatever the host's. 4/4 by default: the plain fixed tempo.
        core.set(LfoParamAddress.clockMode, 1)
        core.render(sampleTime: 512, timing: t, events: nil)
        var fixed = core.displaySnapshot()
        XCTAssertEqual(fixed.lfoBpm, 120, accuracy: 1e-9)
        XCTAssertEqual(fixed.barBeats, 4, accuracy: 1e-12)
        XCTAssertEqual(fixed.meterBeat, 1, accuracy: 1e-12)

        // 6/8: four LFO beats to each of its bars, so 120 bpm (quarter notes) runs at 160.
        core.set(LfoParamAddress.fixedBeats, 6)
        core.set(LfoParamAddress.fixedUnit, 2)     // "8"
        core.render(sampleTime: 1024, timing: t, events: nil)
        fixed = core.displaySnapshot()
        XCTAssertEqual(fixed.lfoBpm, 120 * 4 / 3, accuracy: 1e-9)
        XCTAssertEqual(fixed.barBeats, 4, accuracy: 1e-12)
        XCTAssertEqual(fixed.meterBeat, 2.0 / 3, accuracy: 1e-12)
    }

    /// The defaults stay inside 0-99: a centre plus its depth that passed 99 would clip flat.
    func testDefaultSlotsStayInRange() {
        typealias F = LfoParamAddress.Slot
        for s in 0..<LfoKernel.capacity {
            let c = LfoParamDefaults.value(LfoParamAddress.slot(s, F.center))
            let d = LfoParamDefaults.value(LfoParamAddress.slot(s, F.depth))
            XCTAssertLessThanOrEqual(c + d, 99, "slot \(s + 1)")
            XCTAssertGreaterThanOrEqual(c - d, 0, "slot \(s + 1)")
        }
        for (n, preset) in LfoFactoryPresets.all.enumerated() {
            let v = LfoFactoryPresets.values(n)
            for s in 0..<LfoKernel.capacity {
                let c = v[LfoParamAddress.slot(s, F.center)] ?? 0, d = v[LfoParamAddress.slot(s, F.depth)] ?? 0
                XCTAssertLessThanOrEqual(c + d, 99, "\(preset.name) slot \(s + 1)")
            }
        }
    }

    func testDisplaySnapshotStopsWithTheHost() {
        var core = LfoRenderCore()
        core.render(sampleTime: 0, timing: timing(0), events: nil)
        XCTAssertTrue(core.displaySnapshot().running)
        core.render(sampleTime: 512, timing: timing(0, playing: false), events: nil)
        XCTAssertFalse(core.displaySnapshot().running, "silent when stopped: no playhead")
    }

    /// Every value a menu parameter can take has a label, so Logic's Controls view never shows
    /// a raw number.
    func testEveryMenuValueHasALabel() {
        XCTAssertEqual(LfoParamNames.rates.count, 25)
        XCTAssertEqual(LfoParamNames.rates.first, "8")
        XCTAssertEqual(LfoParamNames.rates[6], "2")     // the default, rate index 7
        XCTAssertEqual(LfoParamNames.rates.last, "f17")
        for d in LfoParamTable.devices.indices {
            XCTAssertEqual(LfoParamNames.params(device: d).count, LfoParamTable.params[d].count)
        }
        XCTAssertEqual(LfoParamNames.params(device: 0)[Int(LfoParamDefaults.value(LfoParamAddress.slot(0, LfoParamAddress.Slot.param)))], "par 1")
    }

    /// Preset 0 is the factory state, every preset follows the project, and every preset's
    /// parameters exist and can be driven.
    func testFactoryPresets() {
        let first = LfoFactoryPresets.values(0)
        for n in LfoFactoryPresets.all.indices {
            XCTAssertEqual(LfoFactoryPresets.values(n)[LfoParamAddress.clockMode],
                           Float(LfoClockSettings.Choice.project.rawValue), LfoFactoryPresets.all[n].name)
        }
        // Every published global and OP-1 LFO value: preset 0 is the factory state, except that a preset picks the
        // OP-1 by hand (the presets are the OP-1's) where a new instance starts on "auto".
        let published = LfoParamDescriptors.all.map(\.address).filter { $0 < LfoParamAddress.blockBase(1) }
        XCTAssertEqual(Set(first.keys), Set(published))
        for a in published where a != LfoParamAddress.device {
            XCTAssertEqual(first[a], LfoParamDefaults.value(a), "address \(a)")
        }
        XCTAssertEqual(first[LfoParamAddress.device], 0)
        XCTAssertEqual(LfoParamDefaults.value(LfoParamAddress.device), Float(LfoParamAddress.autoChoice))
        for n in LfoFactoryPresets.all.indices {
            XCTAssertTrue(LfoFactoryPresets.values(n).keys.allSatisfy { $0 < LfoParamAddress.blockBase(1) },
                          "\(LfoFactoryPresets.all[n].name) reaches into another device's LFOs")
        }
        let op1 = DeviceProfile.op1Field
        for preset in LfoFactoryPresets.all {
            XCTAssertLessThanOrEqual(preset.slots.count, LfoKernel.capacity)
            for slot in preset.slots {
                let spec = op1.param(slot.param)
                XCTAssertNotNil(spec, "\(preset.name): \(slot.param)")
                if let spec {
                    XCTAssertFalse(LfoOutput.compile(spec: spec, track: slot.track, profile: op1).isNone,
                                   "\(preset.name): \(slot.param) on track \(slot.track)")
                }
            }
        }
    }

    /// A note-on in the render list starts an on-note one-shot through the core.
    func testNoteOnTriggersOnNoteSlots() {
        var core = LfoRenderCore()
        core.set(LfoParamAddress.slot(0, LfoParamAddress.Slot.mode), Float(LfoSlot.oneShotOnNote))
        let beats = 512.0 / 48_000 * 130 / 60
        for i in 0..<100 {
            core.render(sampleTime: Int64(i * 512), timing: timing(Double(i) * beats), events: nil)
            XCTAssertFalse(outs(core).contains { $0.data1 == 46 }, "buffer \(i): silent before the note")
        }
        var note = AURenderEvent(MIDI: AUMIDIEvent(next: nil, eventSampleTime: 100 * 512, eventType: .MIDI,
                                                  reserved: 0, length: 3, cable: 0, data: (0x90, 60, 90)))
        var cc46 = 0
        withUnsafePointer(to: &note) {
            core.render(sampleTime: 100 * 512, timing: timing(100 * beats), events: $0)
        }
        cc46 += outs(core).filter { $0.data1 == 46 }.count
        for i in 101..<200 {
            core.render(sampleTime: Int64(i * 512), timing: timing(Double(i) * beats), events: nil)
            cc46 += outs(core).filter { $0.data1 == 46 }.count
        }
        XCTAssertGreaterThan(cc46, 10)
    }

    /// The app warns while a plug-in sends to its device (A5). A post counts for 3 s, and the
    /// notification name is shared by separately shipped binaries (app and plug-in), so it is
    /// frozen like a parameter address.
    func testPluginPresenceExpiresAndItsNameIsFrozen() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let seen = ["op1": t0, "tx6": t0.addingTimeInterval(-5)]
        XCTAssertEqual(PluginPresence.active(lastSeen: seen, now: t0.addingTimeInterval(2.9)), ["op1"])
        XCTAssertEqual(PluginPresence.active(lastSeen: seen, now: t0.addingTimeInterval(3)), [])
        XCTAssertEqual(PluginPresence.name(device: "op1"), "com.andrewralon.op1-lfo-hero.plugin-sending.op1")
        // Every device the plug-in can drive is one the app listens for.
        XCTAssertEqual(Set(LfoParamTable.devices.map(\.id)), Set(DeviceRegistry.all.map(\.id)))
    }
}

// MARK: - Host-neutral events

/// `render(sampleTime:timing:inEvents:count:)` is what a host other than an Audio Unit calls (the
/// Ableton VST3, notes/PLANS.md). The Audio Unit's `AURenderEvent` path now converts into it, so
/// these tests pin the two paths to identical output, and every existing Audio Unit test above
/// keeps covering the shared body.
final class LfoRenderCoreNeutralEventsTests: XCTestCase {

    private let beatsPerBuffer = 512.0 / 48_000 * 130 / 60

    private func timing(_ beat: Double, frames: Int = 512) -> LfoHostTiming {
        LfoHostTiming(playing: true, beat: beat, tempo: 130, sampleRate: 48_000, frames: frames)
    }

    private func outs(_ core: borrowing LfoRenderCore) -> [LfoOutEvent] {
        (0..<core.outCount).map { core.out[$0] }
    }

    /// A parameter change through either path reaches the same value and the same wire bytes.
    func testParameterEventMatchesTheAudioUnitPath() {
        var au = LfoRenderCore()
        var neutral = LfoRenderCore()
        let centre = LfoParamAddress.slot(0, LfoParamAddress.Slot.center)
        for i in 0..<12 {
            let t = timing(Double(i) * beatsPerBuffer)
            if i == 1 {
                var ev = AURenderEvent(parameter: AUParameterEvent(
                    next: nil, eventSampleTime: 512, eventType: .parameter, reserved: (0, 0, 0),
                    rampDurationSampleFrames: 0, parameterAddress: centre, value: 20))
                withUnsafePointer(to: &ev) { au.render(sampleTime: 512, timing: t, events: $0) }
                let n = [LfoInEvent.parameter(centre, 20)]
                n.withUnsafeBufferPointer { neutral.render(sampleTime: 512, timing: t, inEvents: $0.baseAddress, count: 1) }
            } else {
                au.render(sampleTime: Int64(i * 512), timing: t, events: nil)
                neutral.render(sampleTime: Int64(i * 512), timing: t, inEvents: nil, count: 0)
            }
            XCTAssertEqual(outs(neutral), outs(au), "buffer \(i)")
        }
        XCTAssertEqual(neutral.value(centre), 20)
        XCTAssertEqual(au.value(centre), 20)
    }

    /// Notes pass through, merged with the LFO messages in time order, exactly as for the Audio Unit.
    func testMidiPassThroughMatchesTheAudioUnitPath() {
        var au = LfoRenderCore()
        var noteOff = AURenderEvent(MIDI: AUMIDIEvent(next: nil, eventSampleTime: 47_000, eventType: .MIDI,
                                                     reserved: 0, length: 3, cable: 0, data: (0x80, 60, 0)))
        withUnsafeMutablePointer(to: &noteOff) { off in
            var noteOn = AURenderEvent(MIDI: AUMIDIEvent(next: off, eventSampleTime: 10, eventType: .MIDI,
                                                        reserved: 0, length: 3, cable: 0, data: (0x90, 60, 100)))
            withUnsafePointer(to: &noteOn) { au.render(sampleTime: 0, timing: timing(0, frames: 48_000), events: $0) }
        }

        var neutral = LfoRenderCore()
        let events = [LfoInEvent.midi(at: 10, length: 3, 0x90, 60, 100),
                      LfoInEvent.midi(at: 47_000, length: 3, 0x80, 60, 0)]
        events.withUnsafeBufferPointer {
            neutral.render(sampleTime: 0, timing: timing(0, frames: 48_000), inEvents: $0.baseAddress, count: 2)
        }
        let sent = outs(neutral)
        XCTAssertEqual(sent, outs(au))
        XCTAssertEqual(sent.map(\.sampleTime), sent.map(\.sampleTime).sorted())
        XCTAssertTrue(sent.contains { $0.status == 0x90 && $0.sampleTime == 10 })
        XCTAssertTrue(sent.contains { $0.status == 0x80 && $0.sampleTime == 47_000 })
        XCTAssertGreaterThan(sent.filter { $0.status == 0xB0 }.count, 30)
    }

    /// Parameter and MIDI events interleaved in one list: the parameter takes effect, the MIDI passes through.
    func testMixedEventsInOneList() {
        var core = LfoRenderCore()
        let on = LfoParamAddress.slot(0, LfoParamAddress.Slot.on)
        let events = [LfoInEvent.midi(at: 5, length: 3, 0x90, 64, 80),
                      LfoInEvent.parameter(on, 0),
                      LfoInEvent.midi(at: 9, length: 3, 0x80, 64, 0)]
        events.withUnsafeBufferPointer {
            core.render(sampleTime: 0, timing: timing(0), inEvents: $0.baseAddress, count: 3)
        }
        let sent = outs(core)
        XCTAssertEqual(core.value(on), 0)
        XCTAssertEqual(sent.filter { $0.status & 0xF0 != 0xB0 }.map(\.sampleTime), [5, 9])
        XCTAssertTrue(sent.allSatisfy { $0.data1 != 46 }, "slot 1 is off: nothing on CC 46")
    }

    /// A note-on in the neutral list starts an on-note one-shot, as through the Audio Unit.
    func testNoteOnTriggersOnNoteSlots() {
        var core = LfoRenderCore()
        core.set(LfoParamAddress.slot(0, LfoParamAddress.Slot.mode), Float(LfoSlot.oneShotOnNote))
        for i in 0..<100 {
            core.render(sampleTime: Int64(i * 512), timing: timing(Double(i) * beatsPerBuffer), inEvents: nil, count: 0)
            XCTAssertFalse(outs(core).contains { $0.data1 == 46 }, "buffer \(i): silent before the note")
        }
        var cc46 = 0
        let note = [LfoInEvent.midi(at: 100 * 512, length: 3, 0x90, 60, 90)]
        note.withUnsafeBufferPointer {
            core.render(sampleTime: 100 * 512, timing: timing(100 * beatsPerBuffer), inEvents: $0.baseAddress, count: 1)
        }
        cc46 += outs(core).filter { $0.data1 == 46 }.count
        for i in 101..<200 {
            core.render(sampleTime: Int64(i * 512), timing: timing(Double(i) * beatsPerBuffer), inEvents: nil, count: 0)
            cc46 += outs(core).filter { $0.data1 == 46 }.count
        }
        XCTAssertGreaterThan(cc46, 10)
    }

    /// A note-off (or a note-on with velocity 0) is not a trigger.
    func testNoteOffAndZeroVelocityDoNotTrigger() {
        var core = LfoRenderCore()
        core.set(LfoParamAddress.slot(0, LfoParamAddress.Slot.mode), Float(LfoSlot.oneShotOnNote))
        let events = [LfoInEvent.midi(at: 0, length: 3, 0x80, 60, 64), LfoInEvent.midi(at: 1, length: 3, 0x90, 60, 0)]
        var cc46 = 0
        for i in 0..<100 {
            if i == 0 {
                events.withUnsafeBufferPointer {
                    core.render(sampleTime: 0, timing: timing(0), inEvents: $0.baseAddress, count: 2)
                }
            } else {
                core.render(sampleTime: Int64(i * 512), timing: timing(Double(i) * beatsPerBuffer), inEvents: nil, count: 0)
            }
            cc46 += outs(core).filter { $0.data1 == 46 }.count
        }
        XCTAssertEqual(cc46, 0)
    }

    /// A nil list, or a count that cannot be right, renders as an empty buffer rather than reading
    /// through a bad pointer.
    func testNilOrNegativeCountIsAnEmptyList() {
        var core = LfoRenderCore()
        core.render(sampleTime: 0, timing: timing(0), inEvents: nil, count: 7)
        XCTAssertTrue(outs(core).allSatisfy { $0.status == 0xB0 })
        let one = [LfoInEvent.midi(at: 0, length: 3, 0x90, 60, 90)]
        one.withUnsafeBufferPointer {
            core.render(sampleTime: 512, timing: timing(beatsPerBuffer), inEvents: $0.baseAddress, count: -3)
        }
        XCTAssertFalse(outs(core).contains { $0.status == 0x90 })
    }

    /// A message longer than three bytes (SysEx) is passed on as its first three, as the Audio Unit path always did.
    func testLengthIsCappedAtThree() {
        XCTAssertEqual(LfoInEvent.midi(at: 0, length: 9, 0xF0, 1, 2).length, 3)
        XCTAssertEqual(LfoInEvent.midi(at: 0, length: 2, 0xC0, 5, 0).length, 2)
        XCTAssertEqual(LfoInEvent.midi(at: 0, length: -1, 0xC0, 5, 0).length, 0)
    }

    /// More host events than the Audio Unit path has room for are counted, never allocated for.
    func testAudioUnitPathCountsEventsItHasNoRoomFor() {
        let extra = 5
        let total = LfoRenderCore.inCapacity + extra
        let events = UnsafeMutablePointer<AURenderEvent>.allocate(capacity: total)
        defer { events.deallocate() }
        for i in 0..<total {
            let next: UnsafeMutablePointer<AURenderEvent>? = i + 1 < total ? events + i + 1 : nil
            (events + i).initialize(to: AURenderEvent(MIDI: AUMIDIEvent(
                next: next, eventSampleTime: AUEventSampleTime(i), eventType: .MIDI, reserved: 0,
                length: 3, cable: 0, data: (0xB0, 1, 2))))
        }
        var core = LfoRenderCore()
        core.render(sampleTime: 0, timing: timing(0), events: UnsafePointer(events))
        XCTAssertEqual(core.inDropped, extra)
    }
}

// MARK: - Parameter descriptions and state migration

/// `LfoParamDescriptors.all` is the one list of what the plug-in publishes: the Audio Unit builds its
/// tree from it and the VST3 reads it through the C interface. Identifiers and addresses are saved
/// by hosts, so they are spelled out here.
final class LfoParamDescriptorTests: XCTestCase {

    private let all = LfoParamDescriptors.all

    func testEveryPublishedParameterIsListedOnceWithinTheAddressSpace() {
        XCTAssertEqual(all.count, 224)   // 80 (the header, the OP-1's block, the stop group) + 72 each for the TX-6 and the TP-7
        XCTAssertEqual(Set(all.map(\.address)).count, all.count, "addresses are unique")
        XCTAssertEqual(Set(all.map(\.identifier)).count, all.count, "identifiers are unique")
        XCTAssertTrue(all.allSatisfy { Int($0.address) < LfoParamAddress.count })
    }

    /// The identifiers and addresses of the header and the footer, and of the first and last lfo.
    func testFrozenIdentifiersAndAddresses() {
        let header = all.prefix(6).map { "\($0.identifier)@\($0.address)" }
        XCTAssertEqual(header, ["device@0", "clockMode@1", "fixedBpm@3", "fixedBeats@6", "fixedUnit@7", "clockRatio@2"])
        let footer = all.suffix(2).map { "\($0.identifier)@\($0.address)" }
        XCTAssertEqual(footer, ["whenStopped@4", "onStop@5"])
        let lfo1 = all.filter { $0.groupId == "lfo1" }.map { "\($0.identifier)@\($0.address)" }
        XCTAssertEqual(lfo1, ["lfo1On@100", "lfo1Track@101", "lfo1Invert@107", "lfo1Param@102",
                              "lfo1Wave@103", "lfo1Rate@104", "lfo1Mode@108", "lfo1Center@105",
                              "lfo1Depth@106"])
        let lfo8 = all.filter { $0.groupId == "lfo8" }
        XCTAssertEqual(lfo8.first?.address, 240)
        XCTAssertEqual(lfo8.last?.address, 246)
        XCTAssertEqual(Set(all.compactMap(\.groupId)),
                       Set((1...8).flatMap { ["lfo\($0)", "tx6lfo\($0)", "tp7lfo\($0)"] } + ["stop"]))
        // The TX-6's and the TP-7's own LFOs, added with state version 5.
        let tx6 = all.filter { $0.groupId == "tx6lfo1" }.map { "\($0.identifier)@\($0.address)" }
        XCTAssertEqual(tx6, ["tx6Lfo1On@300", "tx6Lfo1Track@301", "tx6Lfo1Invert@307", "tx6Lfo1Param@302", "tx6Lfo1Wave@303",
                             "tx6Lfo1Rate@304", "tx6Lfo1Mode@308", "tx6Lfo1Center@305", "tx6Lfo1Depth@306"])
        XCTAssertEqual(all.filter { $0.groupId == "tp7lfo8" }.last.map { "\($0.identifier)@\($0.address)" }, "tp7Lfo8Depth@646")
    }

    /// Loose parameters come first, then the groups, each contiguous and in order.
    func testLooseParametersThenContiguousGroups() {
        var seen: [String] = []
        for d in all {
            guard let g = d.groupId else { XCTAssertTrue(seen.isEmpty, "\(d.identifier) is loose but follows a group"); continue }
            if seen.last != g { XCTAssertFalse(seen.contains(g), "\(g) is split"); seen.append(g) }
        }
        XCTAssertEqual(seen, (1...8).map { "lfo\($0)" } + (1...8).map { "tx6lfo\($0)" } + (1...8).map { "tp7lfo\($0)" } + ["stop"])
    }

    func testMenusAndNumbersAreWellFormed() {
        for d in all {
            if d.isMenu {
                XCTAssertEqual(d.min, 0, d.identifier)
                XCTAssertEqual(d.max, Float(d.strings.count - 1), d.identifier)
                XCTAssertEqual(d.unit, .indexed, d.identifier)
            } else {
                XCTAssertLessThan(d.min, d.max, d.identifier)
            }
            let v = LfoParamDefaults.value(d.address)
            XCTAssertGreaterThanOrEqual(v, d.min, "\(d.identifier) default")
            XCTAssertLessThanOrEqual(v, d.max, "\(d.identifier) default")
        }
        let bpm = all.first { $0.identifier == "fixedBpm" }!
        XCTAssertEqual(bpm.unit, .bpm)
        XCTAssertEqual(bpm.min, Float(TempoLimits.min))
        XCTAssertEqual(bpm.max, Float(TempoLimits.max))
        XCTAssertEqual(all.first { $0.identifier == "lfo3Center" }.map { [$0.min, $0.max] }, [0, 99])
        XCTAssertEqual(all.first { $0.identifier == "fixedBeats" }.map { [$0.min, $0.max] }, [1, 16])
    }

    /// A slot's three param menus carry each device's own list, and the value strings match the
    /// names the panel shows.
    func testParamMenusCarryEachDevicesList() {
        for (device, id) in ["lfo2Param", "tx6Lfo2Param", "tp7Lfo2Param"].enumerated() {
            let d = all.first { $0.identifier == id }!
            XCTAssertEqual(d.strings, LfoParamNames.params(device: device), id)
        }
        XCTAssertEqual(all.first { $0.identifier == "lfo1Rate" }?.strings.count, 25)
        XCTAssertEqual(all.first { $0.identifier == "lfo1Track" }?.strings, ["m", "1", "2", "3", "4", "5", "6"])
    }
}

final class LfoStateMigrationTests: XCTestCase {

    /// `migrate` is the Audio Unit setter's two blocks, moved: it must give what calling the pieces
    /// by hand gives.
    func testVersion1ClockIsConvertedAndParamsAreRemapped() {
        var values: [UInt64: Float] = [LfoParamAddress.clockMode: 1, LfoParamAddress.clockRatio: 3,
                                       LfoParamAddress.device: 0]
        let slotParam = LfoParamAddress.slot(0, LfoParamAddress.Slot.param)
        values[slotParam] = 4
        let want = LfoStateMigration.clockFromV1(mode: 1, ratio: 3)
        let wantParam = LfoStateMigration.param(fromVersion: 1, device: 0, index: 4)
        LfoStateMigration.migrate(&values, fromVersion: 1)
        XCTAssertEqual(values[LfoParamAddress.clockMode], want.choice)
        XCTAssertEqual(values[LfoParamAddress.clockRatio], want.ratio)
        XCTAssertEqual(values[slotParam], wantParam)
    }

    func testCurrentVersionIsLeftAlone() {
        let original: [UInt64: Float] = [LfoParamAddress.clockMode: 2, LfoParamAddress.clockRatio: 5,
                                         LfoParamAddress.slot(1, LfoParamAddress.Slot.param): 7]
        var values = original
        LfoStateMigration.migrate(&values, fromVersion: LfoStateMigration.currentVersion)
        XCTAssertEqual(values, original)
    }

    /// A parameter the plug-in no longer offers is reset to its default and, on the device in
    /// use, its slot is switched off (it could never drive anything).
    func testAParameterThatNoLongerExistsSwitchesItsSlotOff() {
        // Version 3 indexed the list without the OP-1's tempo; an index past the end is returned as is,
        // so find one that maps to nothing by trying every saved index.
        let slot = 2
        let paramAddress = LfoParamAddress.slot(slot, LfoParamAddress.Slot.param)
        let onAddress = LfoParamAddress.slot(slot, LfoParamAddress.Slot.on)
        let all = LfoParamTable.devices[0].params
        let gone = (0..<all.count).first { LfoStateMigration.param(fromVersion: 1, device: 0, index: Float($0)) == nil }
        guard let gone else { return }   // every old entry still exists: nothing to switch off
        var values: [UInt64: Float] = [LfoParamAddress.device: 0, paramAddress: Float(gone), onAddress: 1]
        LfoStateMigration.migrate(&values, fromVersion: 1)
        XCTAssertEqual(values[paramAddress], LfoParamDefaults.value(paramAddress))
        XCTAssertEqual(values[onAddress], 0)
    }
}

// MARK: - Device auto

/// The rule behind the device menu's "auto" (`LfoParamAddress.resolveDevice`), which the engine itself applies, so
/// the Logic and the Ableton plug-ins cannot disagree.
final class LfoDeviceAutoTests: XCTestCase {
    private func bit(_ d: Int) -> UInt32 { UInt32(1) << UInt32(d) }
    private let auto = LfoParamAddress.autoChoice
    private func resolve(_ choice: Int, _ found: UInt32, _ current: Int) -> Int {
        LfoParamAddress.resolveDevice(choice: choice, found: found, current: current)
    }

    func testByHandIsAlwaysTheChosenDevice() {
        for mask in [UInt32(0), bit(1), bit(0) | bit(2), 0b111] {
            for choice in 0..<3 { for current in 0..<3 { XCTAssertEqual(resolve(choice, mask, current), choice) } }
        }
    }

    func testAutoFollowsTheConnectedDevice() {
        XCTAssertEqual(resolve(auto, bit(2), 0), 2, "only a TP-7: the TP-7")
        XCTAssertEqual(resolve(auto, bit(1), 0), 1)
    }

    func testAutoKeepsTheCurrentDeviceWhileItIsConnected() {
        XCTAssertEqual(resolve(auto, bit(0) | bit(2), 2), 2)
        XCTAssertEqual(resolve(auto, bit(0) | bit(2), 0), 0)
    }

    func testAutoPicksTheFirstWhenTheCurrentOneIsNotConnected() {
        XCTAssertEqual(resolve(auto, bit(1) | bit(2), 0), 1)
    }

    func testAutoWithNothingConnectedChangesNothing() {
        for current in 0..<3 { XCTAssertEqual(resolve(auto, 0, current), current) }
    }

    func testOutOfRangeValuesStayInRange() {
        XCTAssertEqual(resolve(auto, bit(1), 9), 1)
        XCTAssertEqual(resolve(auto, 0, 9), 2)
        XCTAssertEqual(resolve(auto, 0, -1), 0)
        XCTAssertEqual(resolve(7, 0, 1), 1, "a choice past auto is treated as auto")
    }

    /// A new instance follows the connected device; a device picked by hand is kept whatever is connected.
    func testTheEngineResolvesTheDeviceItself() {
        var core = LfoRenderCore()
        XCTAssertEqual(core.value(LfoParamAddress.device), Float(auto), "auto by default")
        XCTAssertEqual(core.value(LfoParamAddress.activeDevice), 0, "nothing connected: the OP-1")
        core.set(LfoParamAddress.foundDevices, Float(bit(2)))
        XCTAssertEqual(core.value(LfoParamAddress.activeDevice), 2, "the panel sees the TP-7 before any render")
        core.render(sampleTime: 0, timing: LfoHostTiming(playing: false, beat: 0, tempo: 120, sampleRate: 48_000,
                                                         frames: 512), events: nil)
        XCTAssertEqual(core.activeDeviceIndex, 2)
        core.set(LfoParamAddress.device, 1)   // the TX-6 by hand, though only a TP-7 is connected
        core.render(sampleTime: 512, timing: LfoHostTiming(playing: false, beat: 0, tempo: 120, sampleRate: 48_000,
                                                           frames: 512), events: nil)
        XCTAssertEqual(core.activeDeviceIndex, 1)
        // The device in use is the engine's own: a host or a state cannot set it.
        core.set(LfoParamAddress.activeDevice, 0)
        XCTAssertEqual(core.value(LfoParamAddress.activeDevice), 1)
        // Host automation of the device parameter goes through the same rule (here: back to auto).
        var ev = [LfoInEvent.parameter(LfoParamAddress.device, Float(auto))]
        core.render(sampleTime: 1024, timing: LfoHostTiming(playing: false, beat: 0, tempo: 120, sampleRate: 48_000,
                                                            frames: 512), inEvents: &ev, count: 1)
        XCTAssertEqual(core.activeDeviceIndex, 2, "auto again: the connected TP-7")
    }

    /// Names as CoreMIDI shows them, matched by each profile's tokens (the app's own auto-detect test).
    func testFoundMaskFromEndpointNames() {
        XCTAssertEqual(LfoMidiOut.foundMask(destinationNames: []), 0)
        XCTAssertEqual(LfoMidiOut.foundMask(destinationNames: ["IAC Driver Bus 1", "Akai Network - MIDI"]), 0)
        XCTAssertEqual(LfoMidiOut.foundMask(destinationNames: ["OP-1"]), bit(0))
        XCTAssertEqual(LfoMidiOut.foundMask(destinationNames: ["TP-7"]), bit(2))
        XCTAssertEqual(LfoMidiOut.foundMask(destinationNames: ["TX-6", "IAC Driver Bus 1", "tp7 Bluetooth"]), bit(1) | bit(2))
    }

    /// The simulator has no MIDI: the live scan must simply find nothing there, not fail, and report once.
    func testScanDoesNotCrash() {
        var reports: [UInt32] = []
        let out = LfoMidiOut { reports.append($0) }
        out.start()
        out.stop()
        XCTAssertEqual(reports.count, 1, "the first scan always reports, so the engine knows")
        XCTAssertEqual(out.foundMask, reports.first)
    }

    /// The host's time is used unless it is missing or absurd: a wrong one would schedule every message out of reach
    /// (a virtual port holds a message until its time).
    func testHostTimeIsUsedUnlessMissingOrFarFromNow() {
        let out = LfoMidiOut { _ in }
        let s = out.sender
        let now: UInt64 = 1_000_000_000_000
        let ms = UInt64(1.0e6 * s.ticksPerNs)
        XCTAssertEqual(s.hostTime(now + 30 * ms, valid: true, now: now), now + 30 * ms, "a pre-rendering host: kept")
        XCTAssertEqual(Int64(bitPattern: s.stats[4]), Int64(30 * ms), "and its lead recorded")
        XCTAssertEqual(s.hostTime(now - 5 * ms, valid: true, now: now), now - 5 * ms, "slightly late: kept")
        XCTAssertEqual(s.hostTime(now + 60_000 * ms, valid: true, now: now), now, "a minute ahead: now")
        XCTAssertEqual(s.hostTime(now / 2, valid: true, now: now), now, "far in the past: now")
        XCTAssertEqual(s.hostTime(0, valid: false, now: now), now, "not valid: now")
        XCTAssertEqual(s.stats[5], 3, "three replaced")
        XCTAssertEqual(s.stats[6], 5, "of five buffers")
    }

    /// A state from before "auto" was a device value keeps what it meant.
    func testAutoSavedBesideTheParametersBecomesTheDeviceValue() {
        var on: [UInt64: Float] = [LfoParamAddress.device: 1]
        LfoStateMigration.migrate(&on, fromVersion: 5, deviceAuto: true)
        XCTAssertEqual(on[LfoParamAddress.device], Float(auto))
        var off: [UInt64: Float] = [LfoParamAddress.device: 1]
        LfoStateMigration.migrate(&off, fromVersion: 5, deviceAuto: false)
        XCTAssertEqual(off[LfoParamAddress.device], 1)
        var none: [UInt64: Float] = [LfoParamAddress.device: 2]
        LfoStateMigration.migrate(&none, fromVersion: 4)
        XCTAssertEqual(none[LfoParamAddress.device], 2, "a state from before the setting keeps its device")
        XCTAssertEqual(LfoStateMigration.legacyDeviceAuto(["olfh.deviceAuto": true]), true, "the VST3's key")
        XCTAssertEqual(LfoStateMigration.legacyDeviceAuto(["op1lfohero.deviceAuto": false]), false, "the AU's key")
        XCTAssertNil(LfoStateMigration.legacyDeviceAuto([:]))
        XCTAssertEqual(LfoStateMigration.port(["olfh.port": "IAC"]), "IAC")
        XCTAssertEqual(LfoStateMigration.port([LfoStateMigration.portKey: "TP-7"]), "TP-7")
        // The engine's own values are never restored, whatever the version.
        var stray: [UInt64: Float] = [LfoParamAddress.activeDevice: 2, LfoParamAddress.foundDevices: 7]
        LfoStateMigration.migrate(&stray, fromVersion: LfoStateMigration.currentVersion)
        XCTAssertTrue(stray.isEmpty)
    }
}

/// The address layout every saved project depends on, checked so that adding a device cannot silently alias one
/// device's LFOs onto another's.
final class LfoAddressLayoutTests: XCTestCase {
    func testTheDeviceCountLiteralMatchesTheProfiles() {
        XCTAssertEqual(LfoParamAddress.deviceCount, LfoParamTable.devices.count,
                       "a new device needs its own block of LFOs, param list and state version: see blockBase")
        XCTAssertEqual(LfoParamNames.deviceChoices.count, LfoParamAddress.autoChoice + 1, "auto is the last value")
    }

    func testBlocksDoNotOverlapAndKeepTheirAddresses() {
        XCTAssertLessThanOrEqual(LfoParamAddress.blockSize, LfoParamAddress.blockStride)
        XCTAssertEqual((0..<3).map { LfoParamAddress.blockBase($0) }, [100, 300, 500], "frozen: saved projects use them")
        XCTAssertEqual(LfoParamAddress.count, 660)
        for d in 0..<LfoParamAddress.deviceCount {
            let base = LfoParamAddress.blockBase(d)
            XCTAssertEqual(LfoParamAddress.locate(base)?.device, d)
            XCTAssertEqual(LfoParamAddress.locate(base + LfoParamAddress.blockSize - 1)?.device, d)
        }
    }

    func testPublishedAddressesAreUniqueAndNeverTheEnginesOwn() {
        let addresses = LfoParamDescriptors.all.map(\.address)
        XCTAssertEqual(Set(addresses).count, addresses.count, "two parameters on one address fail auval")
        XCTAssertFalse(addresses.contains(LfoParamAddress.activeDevice))
        XCTAssertFalse(addresses.contains(LfoParamAddress.foundDevices))
        XCTAssertTrue(addresses.allSatisfy { Int($0) < LfoParamAddress.count })
        for n in LfoFactoryPresets.all.indices {
            let keys = LfoFactoryPresets.values(n).keys
            XCTAssertFalse(keys.contains(LfoParamAddress.activeDevice) || keys.contains(LfoParamAddress.foundDevices),
                           "a preset must not pin the device in use or the connected devices")
            XCTAssertTrue(keys.allSatisfy { $0 < LfoParamAddress.blockBase(1) }, "presets touch only the OP-1's LFOs")
        }
    }
}

// MARK: - Which track a parameter lives on

/// A master-only parameter (the TP-7's pitch bend, the TX-6's fx buses) has no per-track binding. The panel
/// used to let a slot pick it on track 1 and then send nothing; the app switches the master on for it.
final class LfoTrackRuleTests: XCTestCase {

    func testAMasterOnlyParameterDrivesTheMasterOnEveryTrack() {
        var checked = 0
        for (d, profile) in LfoParamTable.devices.enumerated() {
            for spec in LfoParamTable.params[d] where spec.isMasterOnly && spec.lfoTargetable {
                let master = LfoOutput.compile(spec: spec, track: 0, profile: profile)
                if master.isNone { continue }   // not drivable by an LFO at all (transport and the like)
                for t in 1...profile.trackCount {
                    XCTAssertEqual(LfoOutput.compile(spec: spec, track: t, profile: profile), master, "\(profile.id) \(spec.id) on \(t)")
                }
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 2, "the TP-7's bend and the TX-6's fx buses at least")
    }

    func testATrackOnlyParameterIsNotOnTheMaster() {
        var checked = 0
        for (d, profile) in LfoParamTable.devices.enumerated() {
            for spec in LfoParamTable.params[d] where !spec.isMasterCapable && !spec.isMasterOnly {
                XCTAssertTrue(LfoOutput.compile(spec: spec, track: 0, profile: profile).isNone, "\(profile.id) \(spec.id)")
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 5)
    }

    /// The report that started this: a TP-7 pitch-bend LFO on track 1 sent nothing.
    func testTP7PitchBendOnTrack1SendsThroughTheCore() {
        var core = LfoRenderCore()
        let bend = LfoParamTable.params[2].firstIndex { $0.id == "tp7.pitchbend" }!
        core.set(LfoParamAddress.device, 2)
        // The TP-7's own LFOs: only slot 1, on track 1 (the pitch bend lives on the master).
        typealias F = LfoParamAddress.Slot
        core.set(LfoParamAddress.slot(0, F.on, device: 2), 1)
        core.set(LfoParamAddress.slot(0, F.track, device: 2), 1)
        core.set(LfoParamAddress.slot(0, F.param, device: 2), Float(bend))
        core.set(LfoParamAddress.slot(0, F.center, device: 2), 49)
        core.set(LfoParamAddress.slot(0, F.depth, device: 2), 40)
        var bends = 0
        let beatsPerBuffer = 512.0 / 48_000 * 120 / 60
        for i in 0..<300 {
            let t = LfoHostTiming(playing: true, beat: Double(i) * beatsPerBuffer, tempo: 120, sampleRate: 48_000, frames: 512)
            core.render(sampleTime: Int64(i * 512), timing: t, events: nil)
            bends += (0..<core.outCount).filter { core.out[$0].status & 0xF0 == 0xE0 }.count
        }
        XCTAssertGreaterThan(bends, 20)
    }
}


// MARK: - Each device's own LFOs

/// The TX-6 and the TP-7 each keep their own set of LFOs (state version 5). Until then every device shared one set,
/// so switching device carried the LFOs over.
final class LfoPerDeviceTests: XCTestCase {
    typealias F = LfoParamAddress.Slot
    private let beats = 512.0 / 48_000 * 120 / 60

    private func timing(_ i: Int) -> LfoHostTiming {
        LfoHostTiming(playing: true, beat: Double(i) * beats, tempo: 120, sampleRate: 48_000, frames: 512)
    }

    private func sentStatuses(_ core: inout LfoRenderCore, buffers: Int = 200) -> Set<UInt8> {
        var seen = Set<UInt8>()
        for i in 0..<buffers {
            core.render(sampleTime: Int64(i * 512), timing: timing(i), events: nil)
            for k in 0..<core.outCount { seen.insert(core.out[k].status) }
        }
        return seen
    }

    func testTheTX6AndTheTP7StartWithEveryLfoOff() {
        for d in 1..<LfoParamTable.devices.count {
            for s in 0..<LfoKernel.capacity {
                XCTAssertEqual(LfoParamDefaults.value(LfoParamAddress.slot(s, F.on, device: d)), 0, "device \(d) lfo \(s + 1)")
            }
        }
        XCTAssertEqual(LfoParamDefaults.value(LfoParamAddress.slot(0, F.on)), 1, "the OP-1 keeps its three")
        // So a fresh engine on a TX-6 sends nothing until an LFO is turned on.
        var core = LfoRenderCore()
        core.set(LfoParamAddress.device, 1)
        XCTAssertTrue(sentStatuses(&core).isEmpty)
    }

    /// Switching device swaps the whole set, and each set is kept while the other is in use.
    func testEachDeviceKeepsItsOwnLfos() {
        var core = LfoRenderCore()
        // The OP-1's defaults send CCs on channel 1 (status 0xB0). Give the TX-6 one LFO of its own, on track 2.
        let tx6 = DeviceProfile.tx6
        let j = LfoParamTable.params[1].firstIndex { LfoOutput.compile(spec: $0, track: 2, profile: tx6) != .none }!
        core.set(LfoParamAddress.slot(0, F.on, device: 1), 1)
        core.set(LfoParamAddress.slot(0, F.param, device: 1), Float(j))
        core.set(LfoParamAddress.slot(0, F.track, device: 1), 2)
        core.set(LfoParamAddress.slot(0, F.center, device: 1), 70)
        core.set(LfoParamAddress.slot(0, F.depth, device: 1), 10)

        core.set(LfoParamAddress.device, 1)
        var want = LfoOutput.compile(spec: LfoParamTable.params[1][j], track: 2, profile: tx6)
        guard case .cc(let status, let number, _) = want else { return XCTFail("not a CC") }
        want = .none
        var onTX6 = Set<UInt16>()
        for i in 0..<200 {
            core.render(sampleTime: Int64(i * 512), timing: timing(i), events: nil)
            for k in 0..<core.outCount { onTX6.insert(UInt16(core.out[k].status) << 8 | UInt16(core.out[k].data1)) }
        }
        XCTAssertEqual(onTX6, [UInt16(status) << 8 | UInt16(number)], "only the TX-6's one LFO")

        // Back to the OP-1: its three LFOs, none of the TX-6's.
        core.set(LfoParamAddress.device, 0)
        var onOP1 = Set<UInt16>()
        for i in 200..<400 {
            core.render(sampleTime: Int64(i * 512), timing: timing(i), events: nil)
            for k in 0..<core.outCount { onOP1.insert(UInt16(core.out[k].status) << 8 | UInt16(core.out[k].data1)) }
        }
        XCTAssertFalse(onOP1.isEmpty)
        XCTAssertFalse(onOP1.contains(UInt16(status) << 8 | UInt16(number)))
        // The TX-6's values were kept untouched while the OP-1 was in use.
        XCTAssertEqual(core.value(LfoParamAddress.slot(0, F.center, device: 1)), 70)
        XCTAssertEqual(core.value(LfoParamAddress.slot(0, F.center)), 84, "and the OP-1's centre is its own")
    }

    /// A state from before version 5 had one shared set: each device's set starts as that set.
    func testAVersion4StateGivesEveryDeviceItsLfos() {
        var values: [UInt64: Float] = [
            LfoParamAddress.device: 1,
            LfoParamAddress.slot(0, F.on): 1, LfoParamAddress.slot(0, F.track): 3, LfoParamAddress.slot(0, F.wave): 2,
            LfoParamAddress.slot(0, F.rate): 5, LfoParamAddress.slot(0, F.center): 40, LfoParamAddress.slot(0, F.depth): 12,
            LfoParamAddress.slot(0, F.invert): 1, LfoParamAddress.slot(0, F.mode): 1,
            LfoParamAddress.slot(0, F.paramTX6): 7, LfoParamAddress.slot(0, F.paramTP7): 2,
        ]
        LfoStateMigration.migrate(&values, fromVersion: 4)
        for d in 1..<LfoParamTable.devices.count {
            XCTAssertEqual(values[LfoParamAddress.slot(0, F.on, device: d)], 1)
            XCTAssertEqual(values[LfoParamAddress.slot(0, F.track, device: d)], 3)
            XCTAssertEqual(values[LfoParamAddress.slot(0, F.center, device: d)], 40)
            XCTAssertEqual(values[LfoParamAddress.slot(0, F.invert, device: d)], 1)
            XCTAssertEqual(values[LfoParamAddress.slot(0, F.mode, device: d)], 1)
        }
        XCTAssertEqual(values[LfoParamAddress.slot(0, F.param, device: 1)], 7, "the TX-6's own param")
        XCTAssertEqual(values[LfoParamAddress.slot(0, F.param, device: 2)], 2, "the TP-7's own param")
        // A current state is left alone.
        var current: [UInt64: Float] = [LfoParamAddress.slot(0, F.center): 40, LfoParamAddress.slot(0, F.center, device: 1): 70]
        let before = current
        LfoStateMigration.migrate(&current, fromVersion: LfoStateMigration.currentVersion)
        XCTAssertEqual(current, before)
    }
}
