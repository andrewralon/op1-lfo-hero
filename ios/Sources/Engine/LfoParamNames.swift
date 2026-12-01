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
        Preset(name: "screenshot", slots: [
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
        for a in 0..<LfoParamAddress.count { v[UInt64(a)] = LfoParamDefaults.value(UInt64(a)) }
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
    static let currentVersion = 4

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
}
