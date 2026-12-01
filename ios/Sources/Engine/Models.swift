import Foundation

let PPQN = 24

// MARK: - Tempo limits

/// Lives here rather than on `AppState` so that files shared with the Audio Unit extension
/// (`DeviceProfile.swift`) need nothing from the app target. `AppState.minBpm`/`maxBpm` alias these.
enum TempoLimits {
    /// Musical range for any tempo the app will accept or display. 0 is kept as a separate
    /// sentinel meaning "slaved, no clock data yet", so it is deliberately outside this.
    static let min = 20.0
    /// The one tempo ceiling, used everywhere: what the app generates as clock master, the tempo LFO
    /// range, the typed and scrubbed BPM, a saved tempo, and what it accepts from a device it follows.
    /// Set to the highest of TE's own limits (OP-1 Field 440, TX-6 400, TP-7 shows 200 but is assumed to
    /// cope with 400), so no device's real tempo is ever ignored: a TX-6 at 400 over Bluetooth read 300.0
    /// when a lower ceiling rejected the reading. Becomes a per-device capability if it ever has to.
    static let max = 440.0
}

// Rate spinbox value (1-8) → ticks per LFO cycle.
// Index 1 = 8× (fastest), index 8 = 16b (slowest), matching the displayed labels 8→1.
let RATE_TICKS: [Int: Int] = [
    1: PPQN / 8,    // 8×
    2: PPQN / 4,    // 4×
    3: PPQN / 2,    // 2×
    4: PPQN,        // 1b
    5: 2  * PPQN,   // 2b
    6: 4  * PPQN,   // 4b
    7: 8  * PPQN,   // 8b
    8: 16 * PPQN,   // 16b
]

let RATE_LABELS = ["8×", "4×", "2×", "1b", "2b", "4b", "8b", "16b"]

// Free rates (f1–f17): fixed-time, tempo-independent. Rate indices 9–25.
// Period in seconds, log-spaced from FREE_RATE_MIN_S to FREE_RATE_MAX_S. Ordered like the
// OP-1's own menus: f1 is the slowest (index 9, FREE_RATE_MAX_S) and f17 the fastest (index 25,
// FREE_RATE_MIN_S). The tempo-synced rates before them still run fastest to slowest.
let FREE_RATE_MIN_S = 0.02
let FREE_RATE_MAX_S = 15.0
let FREE_RATE_SECONDS: [Int: Double] = {
    var d: [Int: Double] = [:]
    let n = 17
    let logMin = log(FREE_RATE_MIN_S), logMax = log(FREE_RATE_MAX_S)
    for i in 0..<n {
        // i counts up from the fastest rate. Exponent < 1 gives larger steps near the fast end
        // (f15-f17) and smaller steps near the slow end (f1-f3) vs pure log spacing.
        let u = i == 0 ? 0.0 : pow(Double(i) / Double(n - 1), 0.75)
        d[25 - i] = exp(logMin + u * (logMax - logMin))
    }
    return d
}()

// Label shown in the rate scrub widget (e.g. "8", "f1", "f17").
// Tempo-relative indices 1–8 display as 8→1 (fast to slow); free rates display as f1→f17.
func rateScrubLabel(for index: Int) -> String {
    index <= 8 ? String(9 - index) : "f\(index - 8)"
}

// Label shown on LFO chips (e.g. "8", "1", "f1", "f17").
func rateChipLabel(for index: Int) -> String {
    if index >= 1 && index <= 8 { return "\(9 - index)" }
    guard index >= 9 && index <= 25 else { return "?" }
    return "f\(index - 8)"
}

// MARK: - LfoWave

enum LfoWave: String, CaseIterable, Identifiable, Codable {
    case sine, triangle, saw, square, log, exp
    case sweepUp = "sweep up"
    case sweepDn = "sweep dn"
    case random
    // The one-shot shapes come last: slope is not a saw, it ends on a value and stays there.
    case slope
    case hold

    var id: String { rawValue }

    var shortName: String {
        switch self {
        case .sine:     return "sin"
        case .triangle: return "tri"
        case .saw:      return "saw"
        case .slope:    return "slp"
        case .square:   return "squ"
        case .log:      return "log"
        case .exp:      return "exp"
        case .sweepUp:  return "swu"
        case .sweepDn:  return "swd"
        case .random:   return "rnd"
        case .hold:     return "hld"
        }
    }

    /// How many rate periods one cycle of this wave spans. A slope is a single rising ramp that
    /// takes twice the period, so a free rate that tops out at 15 s can ramp for 30 s. This is
    /// the one place that says so; the engine and both waveform views multiply by it.
    var cycleMultiplier: Double { self == .slope ? 2 : 1 }

    /// True for waves that end a one-shot on a fixed value and stay there, instead of being put
    /// back by the on-finish setting. Restoring would undo what the shape exists to do.
    var keepsFinalValue: Bool { self == .slope || self == .hold }

    /// The wave's last value, in -1...1. `value(at: 1.0)` wraps back to the start of the cycle,
    /// so a one-shot can't ask it for where the wave ends.
    func finalValue() -> Double {
        switch self {
        case .slope: return 1
        default:     return 0
        }
    }

    func value(at phase: Double) -> Double {
        let p = phase.truncatingRemainder(dividingBy: 1.0)
        switch self {
        case .sine:
            return sin(2 * .pi * p)
        case .triangle:
            if p < 0.25 { return 4 * p }
            if p < 0.75 { return 2 - 4 * p }
            return 4 * p - 4
        case .saw:
            return 2 * p - 1
        case .slope:
            // `phase` already spans the doubled cycle (see `cycleMultiplier`), so this is one
            // ramp across it, not two.
            return 2 * p - 1
        case .square:
            return p < 0.5 ? 1 : -1
        case .log:
            if p < 0.5 {
                return 2 * Foundation.log1p(p * 2 * 9) / Foundation.log(10) - 1
            } else {
                return 1 - 2 * Foundation.log1p((p - 0.5) * 2 * 9) / Foundation.log(10)
            }
        case .exp:
            if p < 0.5 {
                return 2 * (pow(10, p * 2) - 1) / 9 - 1
            } else {
                return 1 - 2 * (pow(10, (p - 0.5) * 2) - 1) / 9
            }
        case .sweepUp:
            return sin(2 * .pi * 5 * p * p * p)
        case .sweepDn:
            let q = 1 - p
            return sin(2 * .pi * 5 * (1 - q * q * q))
        case .random:
            // Not called directly — AutomationEngine.evaluate() handles random with per-clip
            // stateful PRNG (xorshift64) so each clip and each cycle produces different values.
            return 0
        case .hold:
            // Zero, so centre + 0 * depth is the centre and inverting changes nothing.
            return 0
        }
    }
}

// MARK: - LfoClip

/// One running LFO. `paramId` and `deviceId` reference a `ParamSpec` in a `DeviceProfile`
/// rather than naming a parameter directly, so the same clip type serves every device.
///
/// This is persisted, so `init(from:)` below is hand-written: it defaults every missing key
/// instead of throwing. Swift's synthesized `Decodable` ignores property default values, which
/// means a synthesized decoder turns any added field into "all saved clips silently vanish".
struct LfoClip: Identifiable, Codable, Equatable {
    var id = UUID()
    /// Which device profile `paramId` belongs to — guards against dispatching a clip to the
    /// wrong hardware across a profile switch.
    var deviceId: String = "op1"
    var track: Int           // 0 = master, 1...trackCount = per track
    var paramId: String      // ParamSpec.id within `deviceId`'s profile
    var wave: LfoWave
    var rateTicks: Int
    var freeRatePeriod: Double? = nil  // non-nil → free rate (fixed seconds, not tempo-dependent)
    var depth: Double        // native units (ParamSpec.valueMax: 0-127, 0-16383 for bend), or BPM for tempo
    var centerValue: Double  // native units, or BPM for tempo
    var inverted: Bool
    let loop: Bool           // set at creation; not editable
    var isEnabled: Bool = true   // false = paused; chip stays in list but sends no MIDI
    let originalValue: Double    // native value of parameter captured at clip creation (for restore-on-disable)

    init(id: UUID = UUID(), deviceId: String = "op1", track: Int, paramId: String,
         wave: LfoWave, rateTicks: Int, freeRatePeriod: Double? = nil,
         depth: Double, centerValue: Double, inverted: Bool, loop: Bool,
         isEnabled: Bool = true, originalValue: Double) {
        self.id = id
        self.deviceId = deviceId
        self.track = track
        self.paramId = paramId
        self.wave = wave
        self.rateTicks = rateTicks
        self.freeRatePeriod = freeRatePeriod
        self.depth = depth
        self.centerValue = centerValue
        self.inverted = inverted
        self.loop = loop
        self.isEnabled = isEnabled
        self.originalValue = originalValue
    }

    enum CodingKeys: String, CodingKey {
        // "parameter" is the pre-multi-device key; still read so old saves survive.
        case id, deviceId, track, paramId, parameter, wave, rateTicks, freeRatePeriod
        case depth, centerValue, inverted, loop, isEnabled, originalValue
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id       = (try? c.decodeIfPresent(UUID.self,   forKey: .id))    .flatMap { $0 } ?? UUID()
        deviceId = (try? c.decodeIfPresent(String.self, forKey: .deviceId)).flatMap { $0 } ?? "op1"
        track    = (try? c.decodeIfPresent(Int.self,    forKey: .track)) .flatMap { $0 } ?? 1
        // New key first, then the legacy `parameter` raw string. The OP-1 profile's parameter
        // ids are deliberately those same raw values, so no translation table is needed.
        paramId  = (try? c.decodeIfPresent(String.self, forKey: .paramId)).flatMap { $0 }
                ?? (try? c.decodeIfPresent(String.self, forKey: .parameter)).flatMap { $0 }
                ?? "volume"
        wave     = (try? c.decodeIfPresent(LfoWave.self, forKey: .wave)).flatMap { $0 } ?? .sine
        rateTicks      = (try? c.decodeIfPresent(Int.self,    forKey: .rateTicks)).flatMap { $0 } ?? PPQN
        freeRatePeriod = (try? c.decodeIfPresent(Double.self, forKey: .freeRatePeriod)).flatMap { $0 }
        depth          = (try? c.decodeIfPresent(Double.self, forKey: .depth)).flatMap { $0 } ?? 10
        centerValue    = (try? c.decodeIfPresent(Double.self, forKey: .centerValue)).flatMap { $0 } ?? 64
        inverted       = (try? c.decodeIfPresent(Bool.self,   forKey: .inverted)).flatMap { $0 } ?? false
        loop           = (try? c.decodeIfPresent(Bool.self,   forKey: .loop)).flatMap { $0 } ?? true
        isEnabled      = (try? c.decodeIfPresent(Bool.self,   forKey: .isEnabled)).flatMap { $0 } ?? true
        originalValue  = (try? c.decodeIfPresent(Double.self, forKey: .originalValue)).flatMap { $0 }
                      ?? centerValue
    }

    /// Hand-written because `CodingKeys` carries the legacy `parameter` key, which has no
    /// property to synthesize from. Only the current keys are written.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(deviceId, forKey: .deviceId)
        try c.encode(track, forKey: .track)
        try c.encode(paramId, forKey: .paramId)
        try c.encode(wave, forKey: .wave)
        try c.encode(rateTicks, forKey: .rateTicks)
        try c.encodeIfPresent(freeRatePeriod, forKey: .freeRatePeriod)
        try c.encode(depth, forKey: .depth)
        try c.encode(centerValue, forKey: .centerValue)
        try c.encode(inverted, forKey: .inverted)
        try c.encode(loop, forKey: .loop)
        try c.encode(isEnabled, forKey: .isEnabled)
        try c.encode(originalValue, forKey: .originalValue)
    }

    var rateIndex: Int {
        if let secs = freeRatePeriod {
            return FREE_RATE_SECONDS.min(by: { abs($0.value - secs) < abs($1.value - secs) })?.key ?? 9
        }
        return RATE_TICKS.first(where: { $0.value == rateTicks })?.key ?? 3
    }

    var rateLabel: String { rateChipLabel(for: rateIndex) }
}

// MARK: - Conversion helpers

func midiToUI(_ v: Double) -> Double {
    (v * 99 / 127).rounded(.down)
}

/// `midiToUI` for a parameter whose native range is not 0-127 (pitch bend, 0-16383). 7-bit
/// parameters keep `midiToUI` exactly; wider ones scale linearly, rounding down the same way.
func nativeToUI(_ v: Double, valueMax: Double) -> Double {
    // The epsilon absorbs float error in the d*max/99 -> *99/max round trip, which otherwise
    // lands just under the integer and floors one step low (display 51 and 55 on a 16383 range).
    valueMax == 127 ? midiToUI(v) : (v * 99 / valueMax + 1e-9).rounded(.down)
}

func uiToMidi(_ v: Double) -> Int {
    (Int(v) * 127 + 98) / 99
}

/// The words for pointing at things in user-facing text: touch on iOS, the mouse on the Mac. The
/// help, tutorial and status text interpolate these ("\(GestureWord.tap) to connect a device") instead
/// of saying "tap", because the Mac app shows the same text.
enum GestureWord {
    #if os(iOS)
    static let tap = "tap"
    static let tapping = "tapping"
    static let doubleTap = "double-tap"
    static let longPress = "long-press"
    static let touch = "touch"
    #else
    static let tap = "click"
    static let tapping = "clicking"
    static let doubleTap = "double-click"
    static let longPress = "click and hold"
    static let touch = "click"
    #endif
}
