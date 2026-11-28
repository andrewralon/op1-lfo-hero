import Foundation

// MARK: - Names (off the render thread)

/// Labels for the plug-in's parameters, for hosts and the plug-in UI. Lowercase, as everywhere.
enum LfoParamNames {
    static let devices = LfoParamTable.devices.map { $0.id }      // "op1", "tx6", "tp7"
    static let tracks = ["m", "1", "2", "3", "4", "5", "6"]
    static let waves = LfoWave.allCases.map { $0.rawValue }
    static let clockModes = ["follow host", "fixed bpm"]
    static let whenStopped = ["silent", "free-run"]
    static let onStop = ["hold", "return to rest"]
    static let modes = ["loop", "one-shot on play", "one-shot on note"]

    /// Rate labels as the app shows them on chips: 8…1 for tempo-synced, f1…f17 for free.
    static func rate(_ index: Int) -> String { rateChipLabel(for: index) }

    /// Value strings for the 0-based rate parameter (rate index − 1).
    static let rates = (1...25).map { rateChipLabel(for: $0) }

    /// Value strings for a device's param parameter: every entry of its profile, by index.
    static func params(device: Int) -> [String] {
        let profile = LfoParamTable.devices[max(0, min(LfoParamTable.devices.count - 1, device))]
        return profile.params.indices.map { param(device: device, index: $0) }
    }

    /// Parameter label for a device. Parameters the plug-in will not drive are marked.
    static func param(device: Int, index: Int) -> String {
        let d = max(0, min(LfoParamTable.devices.count - 1, device))
        let profile = LfoParamTable.devices[d]
        guard index >= 0, index < profile.params.count else { return "—" }
        let spec = profile.params[index]
        let drivable = (0...profile.trackCount).contains {
            LfoOutput.compile(spec: spec, track: $0, profile: profile) != .none
        }
        return drivable ? spec.name : "\(spec.name) (n/a)"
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
        /// Index into LfoClockSettings.ratios. Every factory preset follows the project's bars.
        var ratio: Int = LfoClockSettings.projectIndex
        let slots: [Slot]
    }

    static let all: [Preset] = [
        // The three LFOs of the reference screen the plug-in was built against (which ran at
        // 130 bpm × 2/3; the preset follows the project instead).
        Preset(name: "screenshot", slots: [
            Slot(param: "par 1", track: 1, rate: 7, center: 85, depth: 15),
            Slot(param: "par 3", track: 1, rate: 7, center: 85, depth: 15, invert: true),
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
        v[LfoParamAddress.clockRatio] = Float(preset.ratio)
        let op1 = DeviceProfile.op1Field.params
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
