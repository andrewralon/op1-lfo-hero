import CoreMIDI
import Foundation

// Passive timing probe for the Ableton VST3 experiment (notes/PLANS.md, "op1 lfo hero in Ableton Live").
//
// The probe plug-in sends a controller on every 16th note of the host's playhead, by three paths:
//   CC 21  through Live's own MIDI routing (a receiver track with "MIDI To" = the IAC bus)
//   CC 41  straight to CoreMIDI from processBlock, "now"        (timestamp 0)
//   CC 61  straight to CoreMIDI from processBlock, timestamped  (the 16th's own moment)
// The value is the 16th-note index mod 128, so the same 16th can be matched across the paths.
//
// This tool stamps each message with the mach time at which *it* receives it (not the packet's
// timestamp, which for a scheduled send is the intended time, not the arrival time) and reports,
// per path, how even the spacing is, and how much later or earlier each direct path lands than the
// Live-routed one.
//
//   ./miditimes <device> [seconds]      start the transport in Live part way through the window

func str(_ e: MIDIObjectRef, _ p: CFString) -> String {
    var s: Unmanaged<CFString>?
    guard MIDIObjectGetStringProperty(e, p, &s) == noErr, let v = s else { return "" }
    return v.takeRetainedValue() as String
}

var tb = mach_timebase_info_data_t()
mach_timebase_info(&tb)
func ms(_ ticks: UInt64) -> Double { Double(ticks) * Double(tb.numer) / Double(tb.denom) / 1_000_000 }

let args = CommandLine.arguments
let target = args.count > 1 ? args[1] : "IAC"
let seconds = args.count > 2 ? Int(args[2])! : 25

var src: MIDIEndpointRef = 0
for i in 0..<MIDIGetNumberOfSources() {
    let e = MIDIGetSource(i)
    if str(e, kMIDIPropertyDisplayName).lowercased().contains(target.lowercased()) { src = e; break }
}
guard src != 0 else { print("NO SOURCE named \(target)"); exit(1) }

struct Hit { let cc: Int; let value: Int; let t: UInt64 }
final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var hits: [Hit] = []
    func add(_ h: Hit) { lock.lock(); hits.append(h); lock.unlock() }
    func count() -> Int { lock.lock(); defer { lock.unlock() }; return hits.count }
    func all() -> [Hit] { lock.lock(); defer { lock.unlock() }; return hits }
}
let log = Log()

var client = MIDIClientRef(); MIDIClientCreate("miditimes" as CFString, nil, nil, &client)
var port = MIDIPortRef()
MIDIInputPortCreateWithBlock(client, "in" as CFString, &port) { pkts, _ in
    let now = mach_absolute_time()
    for p in pkts.unsafeSequence() {
        let mp = UnsafeMutableRawPointer(mutating: p).advanced(by: 10).assumingMemoryBound(to: UInt8.self)
        var i = 0
        let n = Int(p.pointee.length)
        while i + 2 < n {
            if mp[i] & 0xF0 == 0xB0 { log.add(Hit(cc: Int(mp[i + 1]), value: Int(mp[i + 2]), t: now)); i += 3 }
            else { i += 1 }
        }
    }
}
MIDIPortConnectSource(port, src, nil)
print("listening to '\(str(src, kMIDIPropertyDisplayName))' for \(seconds)s — press play in Live part way through")
fflush(stdout)

var last = 0
for sec in 1...seconds {
    Thread.sleep(forTimeInterval: 1.0)
    let c = log.count()
    print(String(format: "  %2ds  %3d msgs", sec, c - last)); fflush(stdout)
    last = c
}

let hits = log.all()
let paths: [(name: String, cc: Int)] = [("live-routed  (CC 21)", 21), ("direct now   (CC 41)", 41), ("direct sched (CC 61)", 61)]

func stats(_ xs: [Double]) -> String {
    guard !xs.isEmpty else { return "no data" }
    let mean = xs.reduce(0, +) / Double(xs.count)
    let sd = (xs.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(xs.count)).squareRoot()
    return String(format: "mean %7.2f  sd %6.2f  min %7.2f  max %7.2f  (n=%d)", mean, sd, xs.min()!, xs.max()!, xs.count)
}

print("\nspacing between consecutive 16ths, ms (an even clock has a small sd):")
for (name, cc) in paths {
    let h = hits.filter { $0.cc == cc }
    let gaps = zip(h, h.dropFirst()).map { ms($1.t - $0.t) }
    // A skipped or repeated 16th shows as a value step other than +1.
    let jumps = zip(h, h.dropFirst()).filter { ($1.value - $0.value + 128) % 128 != 1 }.count
    print("  \(name)  \(stats(gaps))  value jumps: \(jumps)")
}

print("\nwhen each direct path lands relative to the live-routed one, ms (positive = later):")
let ref = hits.filter { $0.cc == 21 }
for (name, cc) in paths.dropFirst() {
    let h = hits.filter { $0.cc == cc }
    var d: [Double] = []
    for r in ref {
        // match the same 16th: same value, nearest in time, within half a second
        let m = h.filter { $0.value == r.value }.min { abs(ms($0.t &- r.t)) < abs(ms($1.t &- r.t)) }
        if let m = m {
            let delta = m.t >= r.t ? ms(m.t - r.t) : -ms(r.t - m.t)
            if abs(delta) < 500 { d.append(delta) }
        }
    }
    print("  \(name)  \(stats(d))")
}
