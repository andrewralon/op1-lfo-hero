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

    /// Rate labels as the app shows them on chips: 8…1 for tempo-synced, f1…f17 for free.
    static func rate(_ index: Int) -> String { rateChipLabel(for: index) }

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
