import CoreMIDI
import Foundation

// MARK: - Names (off the render thread)

/// Labels for the plug-in's parameters, for hosts and the plug-in UI. Lowercase, as everywhere.
enum LfoParamNames {
    static let devices = LfoParamTable.devices.map { $0.id }      // "op1", "tx6", "tp7"
    static let tracks = ["m", "1", "2", "3", "4", "5", "6"]
    static let waves = LfoWave.allCases.map { $0.rawValue }
    /// By `LfoClockSettings.Choice`.
    static let clockModes = ["project", "fixed", "multiplier"]
    /// The fixed time signature's beat unit, by `LfoParamAddress.fixedUnit`. Append only.
    static let fixedUnits = ["2", "4", "8", "16"]
    static let whenStopped = ["silent", "free-run"]
    /// hold: send nothing. reset: each parameter's neutral value (bend centred, flat EQ,
    /// sustain off) where it has one, else the LFO's center.
    static let onStop = ["hold", "reset"]
    /// By `LfoSlot` mode. "1x": once, as the app's one-shot chips; short enough for the panel's column.
    static let modes = ["loop", "1x on play", "1x on note"]

    /// Rate labels as the app shows them on chips: 8…1 for tempo-synced, f1…f17 for free.
    static func rate(_ index: Int) -> String { rateChipLabel(for: index) }

    /// Value strings for the 0-based rate parameter (rate index − 1).
    static let rates = (1...25).map { rateChipLabel(for: $0) }

    /// Value strings for a device's param parameter: every entry of `LfoParamTable.params`, by index.
    static func params(device: Int) -> [String] {
        let d = max(0, min(LfoParamTable.devices.count - 1, device))
        return LfoParamTable.params[d].indices.map { param(device: d, index: $0) }
    }

    /// Parameter label for a device. Every entry can be driven on at least one track
    /// (`LfoParamTable.leftOut`).
    static func param(device: Int, index: Int) -> String {
        let d = max(0, min(LfoParamTable.devices.count - 1, device))
        let list = LfoParamTable.params[d]
        return list.indices.contains(index) ? list[index].name : "—"
    }
}

// MARK: - Parameter descriptions (off the render thread)

/// One published parameter, as every host sees it. **The single list of what the plug-in exposes**:
/// the Audio Unit builds its parameter tree from it (`LfoParameterTree`), and the VST3 shell reads
/// it through the C interface, so the two cannot disagree. Identifiers and addresses are frozen
/// (hosts save both); names, strings, grouping and order are free to change.
struct LfoParamDescriptor: Equatable {
    enum Unit: Equatable { case indexed, bpm, generic }

    let identifier: String
    let name: String
    let address: UInt64
    let min: Float
    let max: Float
    let unit: Unit
    /// Value strings for a menu (value i is `strings[i]`); empty for a plain number.
    let strings: [String]
    /// The group it is listed under, if any ("lfo1"..., "stop").
    let groupId: String?
    let groupName: String?

    var isMenu: Bool { !strings.isEmpty }
}

enum LfoParamDescriptors {
    /// In the panel's order, so a host's generic view reads the same way: the header, the lfos,
    /// the footer.
    static let all: [LfoParamDescriptor] = {
        var out: [LfoParamDescriptor] = []
        func menu(_ id: String, _ name: String, _ address: UInt64, _ strings: [String],
                  group: (String, String)? = nil) {
            out.append(LfoParamDescriptor(identifier: id, name: name, address: address, min: 0,
                                          max: Float(strings.count - 1), unit: .indexed, strings: strings,
                                          groupId: group?.0, groupName: group?.1))
        }
        func number(_ id: String, _ name: String, _ address: UInt64, _ lo: Float, _ hi: Float,
                    _ unit: LfoParamDescriptor.Unit, group: (String, String)? = nil) {
            out.append(LfoParamDescriptor(identifier: id, name: name, address: address, min: lo, max: hi,
                                          unit: unit, strings: [], groupId: group?.0, groupName: group?.1))
        }

        menu("device", "device", LfoParamAddress.device, LfoParamNames.devices)
        menu("clockMode", "lfo clock", LfoParamAddress.clockMode, LfoParamNames.clockModes)
        number("fixedBpm", "fixed bpm", LfoParamAddress.fixedBpm,
               Float(TempoLimits.min), Float(TempoLimits.max), .bpm)
        number("fixedBeats", "fixed signature beats", LfoParamAddress.fixedBeats, 1, 16, .indexed)
        menu("fixedUnit", "fixed signature unit", LfoParamAddress.fixedUnit, LfoParamNames.fixedUnits)
        menu("clockRatio", "multiplier", LfoParamAddress.clockRatio, LfoClockSettings.ratios.map(\.label))

        typealias F = LfoParamAddress.Slot
        for s in 0..<LfoKernel.capacity {
            let n = s + 1
            let g = ("lfo\(n)", "lfo \(n)")
            let a = { LfoParamAddress.slot(s, $0) }
            // The editor's order: on, track (whose second click inverts), param, wave, rate,
            // mode, center, depth.
            menu("lfo\(n)On", "\(n) on", a(F.on), ["off", "on"], group: g)
            menu("lfo\(n)Track", "\(n) track", a(F.track), LfoParamNames.tracks, group: g)
            menu("lfo\(n)Invert", "\(n) invert", a(F.invert), ["off", "on"], group: g)
            menu("lfo\(n)Param", "\(n) op1 param", a(F.param), LfoParamNames.params(device: 0), group: g)
            menu("lfo\(n)Wave", "\(n) wave", a(F.wave), LfoParamNames.waves, group: g)
            menu("lfo\(n)Rate", "\(n) rate", a(F.rate), LfoParamNames.rates, group: g)
            menu("lfo\(n)Mode", "\(n) mode", a(F.mode), LfoParamNames.modes, group: g)
            number("lfo\(n)Center", "\(n) center", a(F.center), 0, 99, .generic, group: g)
            number("lfo\(n)Depth", "\(n) depth", a(F.depth), 0, 99, .generic, group: g)
        }
        // The TX-6's and the TP-7's own LFOs (state version 5): the same nine controls per slot, in blocks of their
        // own, so each device keeps its LFOs. Each `param` menu carries that device's own list.
        for d in 1..<LfoParamTable.devices.count {
            let dev = LfoParamTable.devices[d].id
            for s in 0..<LfoKernel.capacity {
                let n = s + 1
                let g = ("\(dev)lfo\(n)", "\(dev) lfo \(n)")
                let a = { LfoParamAddress.slot(s, $0, device: d) }
                menu("\(dev)Lfo\(n)On", "\(dev) \(n) on", a(F.on), ["off", "on"], group: g)
                menu("\(dev)Lfo\(n)Track", "\(dev) \(n) track", a(F.track), LfoParamNames.tracks, group: g)
                menu("\(dev)Lfo\(n)Invert", "\(dev) \(n) invert", a(F.invert), ["off", "on"], group: g)
                menu("\(dev)Lfo\(n)Param", "\(dev) \(n) param", a(F.param), LfoParamNames.params(device: d), group: g)
                menu("\(dev)Lfo\(n)Wave", "\(dev) \(n) wave", a(F.wave), LfoParamNames.waves, group: g)
                menu("\(dev)Lfo\(n)Rate", "\(dev) \(n) rate", a(F.rate), LfoParamNames.rates, group: g)
                menu("\(dev)Lfo\(n)Mode", "\(dev) \(n) mode", a(F.mode), LfoParamNames.modes, group: g)
                number("\(dev)Lfo\(n)Center", "\(dev) \(n) center", a(F.center), 0, 99, .generic, group: g)
                number("\(dev)Lfo\(n)Depth", "\(dev) \(n) depth", a(F.depth), 0, 99, .generic, group: g)
            }
        }
        // A group, so it lists after the lfos as the panel's footer does: hosts list loose
        // parameters before groups.
        let stop = ("stop", "stop")
        menu("whenStopped", "when stopped", LfoParamAddress.whenStopped, LfoParamNames.whenStopped, group: stop)
        menu("onStop", "on stop", LfoParamAddress.onStop, LfoParamNames.onStop, group: stop)
        return out
    }()
}

// MARK: - Device auto (off the render thread)

/// "auto" for the plug-in's device menu: follow whichever of the three devices is connected. One rule for
/// every host, so the Logic and the Ableton plug-ins agree. A device counts as connected when an online MIDI
/// destination's name matches its profile (`DeviceProfile.matches`, the same test the app's auto-detect uses).
enum LfoDeviceAuto {
    /// The device to drive. By hand it is `manual`. In auto it is `manual` if that device is connected, else
    /// the first connected one, else `manual` (so nothing changes while nothing is plugged in).
    static func resolve(auto: Bool, foundMask: UInt32, manual: Int) -> Int {
        let count = min(LfoParamTable.devices.count, 32)
        guard auto, foundMask != 0 else { return manual }
        if manual >= 0, manual < count, foundMask & (UInt32(1) << UInt32(manual)) != 0 { return manual }
        for d in 0..<count where foundMask & (UInt32(1) << UInt32(d)) != 0 { return d }
        return manual
    }

    /// Bit d is set when some name in `destinationNames` matches device d.
    static func foundMask(destinationNames: [String]) -> UInt32 {
        var mask: UInt32 = 0
        for (d, profile) in LfoParamTable.devices.enumerated() where d < 32 {
            if destinationNames.contains(where: { profile.matches(endpointName: $0) }) { mask |= UInt32(1) << UInt32(d) }
        }
        return mask
    }

    /// The online MIDI destinations' display names.
    static func destinationNames() -> [String] {
        var names: [String] = []
        for i in 0..<MIDIGetNumberOfDestinations() {
            let e = MIDIGetDestination(i)
            var offline: Int32 = 0
            MIDIObjectGetIntegerProperty(e, kMIDIPropertyOffline, &offline)
            var name: Unmanaged<CFString>?
            guard offline == 0, MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &name) == noErr,
                  let n = name?.takeRetainedValue() else { continue }
            names.append(n as String)
        }
        return names
    }

    /// Which devices are connected right now.
    static func scan() -> UInt32 { foundMask(destinationNames: destinationNames()) }
}

// MARK: - Factory presets (off the render thread)

/// The plug-in's factory presets, as complete parameter states. All are for the OP-1 Field.
/// Order is a persistence contract (hosts save the preset number): append only.
enum LfoFactoryPresets {
    struct Slot {
        var param: String           // ParamSpec.id on the OP-1
        var track: Int              // 0 = master
        var wave: LfoWave = .sine
        var rate: Int               // app rate index 1-25
        var center: Float
        var depth: Float
        var invert = false
    }
    struct Preset {
        let name: String
        let slots: [Slot]   // every factory preset keeps the default clock: project
    }

    static let all: [Preset] = [
        // The three LFOs of the reference screen the plug-in was built against (which ran at
        // 130 bpm × 2/3; the preset follows the project instead).
        Preset(name: "pulse flute-peggios", slots: [
            Slot(param: "par 1", track: 1, rate: 7, center: 84, depth: 15),
            Slot(param: "par 3", track: 1, rate: 7, center: 84, depth: 15, invert: true),
            Slot(param: "par 2", track: 1, rate: 7, center: 35, depth: 20, invert: true),
        ]),
        // Volume on every track, a quarter cycle apart.
        Preset(name: "tremolo, all tracks", slots: (1...4).map {
            Slot(param: "volume", track: $0, wave: .sine, rate: 4, center: 75, depth: 20, invert: $0 % 2 == 0)
        }),
        // Master fx 1-4, slow triangles at different rates so they never line up.
        Preset(name: "master fx drift", slots: [
            Slot(param: "fx 1", track: 0, wave: .triangle, rate: 8, center: 50, depth: 30),
            Slot(param: "fx 2", track: 0, wave: .triangle, rate: 7, center: 50, depth: 25),
            Slot(param: "fx 3", track: 0, wave: .sine, rate: 8, center: 50, depth: 20, invert: true),
            Slot(param: "fx 4", track: 0, wave: .sine, rate: 6, center: 50, depth: 15),
        ]),
    ]

    /// Every parameter's value for preset `n`: the defaults, then the preset's clock and slots;
    /// slots the preset does not use are switched off.
    static func values(_ n: Int) -> [UInt64: Float] {
        let preset = all[max(0, min(all.count - 1, n))]
        var v: [UInt64: Float] = [:]
        // The globals and the OP-1's own LFOs: the presets are the OP-1's and must not touch another device's set.
        for a in 0..<Int(LfoParamAddress.blockBase(1)) { v[UInt64(a)] = LfoParamDefaults.value(UInt64(a)) }
        v[LfoParamAddress.device] = 0
        let op1 = LfoParamTable.params[0]
        typealias F = LfoParamAddress.Slot
        for i in 0..<LfoKernel.capacity {
            let a = { LfoParamAddress.slot(i, $0) }
            guard i < preset.slots.count else { v[a(F.on)] = 0; continue }
            let s = preset.slots[i]
            v[a(F.on)] = 1
            v[a(F.track)] = Float(s.track)
            v[a(F.param)] = Float(op1.firstIndex { $0.id == s.param } ?? 0)
            v[a(F.wave)] = Float(LfoWave.allCases.firstIndex(of: s.wave) ?? 0)
            v[a(F.rate)] = Float(s.rate - 1)
            v[a(F.center)] = s.center
            v[a(F.depth)] = s.depth
            v[a(F.invert)] = s.invert ? 1 : 0
        }
        return v
    }
}

// MARK: - Saved-state migration

/// Converts parameter values saved by an older version of the plug-in (`op1lfohero.version` in
/// its full state), all from before release:
/// - Version 1 had a two-way clock mode (follow host / fixed bpm) and kept "follow project" inside
///   the ratio list, which was in this order:
///   × 1/2, × 2/3, × 3/4, × 1, × 4/3, × 3/2, × 2, follow project, × 1/4, × 4.
/// - A slot's param index: versions 1-2 indexed the device profile's whole `params` list;
///   version 3 the list without the OP-1's tempo; version 4 `LfoParamTable.params`, without
///   anything the plug-in cannot drive (tempo, and seven TP-7 transport, record and loop entries).
enum LfoStateMigration {
    static let currentVersion = 5

    private static let v1Ratios: [Double] = [1.0 / 2, 2.0 / 3, 3.0 / 4, 1, 4.0 / 3, 3.0 / 2, 2, 0, 1.0 / 4, 4]

    /// Version 1's clock mode and ratio index → version 2's clock choice and ratio index.
    static func clockFromV1(mode: Float, ratio: Float) -> (choice: Float, ratio: Float) {
        let old = v1Ratios[min(max(Int(ratio.rounded()), 0), v1Ratios.count - 1)]
        let index = LfoClockSettings.ratios.firstIndex { abs($0.value - old) < 1e-9 }
            ?? LfoClockSettings.defaultRatioIndex
        let choice: LfoClockSettings.Choice = mode >= 0.5 ? .fixed : (old == 0 ? .project : .multiplier)
        return (Float(choice.rawValue), Float(index))
    }

    /// The param list a state of `version` (1-3) indexed into (see above).
    private static func savedList(version: Int, device d: Int) -> [ParamSpec] {
        let all = LfoParamTable.devices[d].params
        return version <= 2 ? all : all.filter { $0.role != .tempo }
    }

    /// A saved param index → the current index (into `LfoParamTable.params`), matched by id.
    /// Nil for a parameter the plug-in no longer offers: the caller switches that slot off, as it
    /// could never drive anything. An index past the old list is returned as is.
    static func param(fromVersion version: Int, device: Int, index: Float) -> Float? {
        let d = max(0, min(LfoParamTable.devices.count - 1, device))
        let old = savedList(version: version, device: d)
        let i = Int(index.rounded())
        guard old.indices.contains(i) else { return index }
        return LfoParamTable.params[d].firstIndex { $0.id == old[i].id }.map(Float.init)
    }

    /// Bring a saved state's parameter values up to the current layout, in place. The Audio Unit's
    /// state setter and the VST3's both call this, so a state means the same in either.
    static func migrate(_ values: inout [UInt64: Float], fromVersion version: Int) {
        if version < 2, let mode = values[LfoParamAddress.clockMode],
           let ratio = values[LfoParamAddress.clockRatio] {
            let clock = clockFromV1(mode: mode, ratio: ratio)
            values[LfoParamAddress.clockMode] = clock.choice
            values[LfoParamAddress.clockRatio] = clock.ratio
        }
        if version < 4 {   // param indices: see above
            for slot in 0..<LfoKernel.capacity {
                for device in LfoParamTable.devices.indices {
                    let address = LfoParamAddress.slot(slot, LfoParamAddress.Slot.param(forDevice: device))
                    guard let old = values[address] else { continue }
                    if let new = param(fromVersion: version, device: device, index: old) {
                        values[address] = new
                    } else {
                        values[address] = LfoParamDefaults.value(address)
                        if device == Int(values[LfoParamAddress.device] ?? 0) {
                            values[LfoParamAddress.slot(slot, LfoParamAddress.Slot.on)] = 0
                        }
                    }
                }
            }
        }
        if version < 5 {
            // Until version 5 every device shared one set of LFOs (the OP-1's block, with a param of its own per
            // device). Each device's set now starts as that shared set, so a project behaves as it did; from here
            // on they are separate.
            typealias F = LfoParamAddress.Slot
            for slot in 0..<LfoKernel.capacity {
                for device in 1..<LfoParamTable.devices.count {
                    for field in [F.on, F.track, F.wave, F.rate, F.center, F.depth, F.invert, F.mode] {
                        if let v = values[LfoParamAddress.slot(slot, field)] {
                            values[LfoParamAddress.slot(slot, field, device: device)] = v
                        }
                    }
                    if let p = values[LfoParamAddress.slot(slot, F.param(forDevice: device))] {
                        values[LfoParamAddress.slot(slot, F.param, device: device)] = p
                    }
                }
            }
        }
    }
}
