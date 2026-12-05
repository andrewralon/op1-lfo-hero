import CoreMIDI
import Foundation

// fakedevice [seconds] [name]: a virtual MIDI destination named like a device (default
// "OP-1 loopback test", which the app matches as an OP-1 Field), recording what an app sends to it.
// Reports the clock rate in bpm, transport bytes and CCs. No hardware needed: this is how the Mac
// app's USB send path was checked (2026-12-02: auto-connected, clock at exactly its 100.00 bpm).
//
// Note: the app only sees it while it exists, and treats it as USB ("(usb)" in the status bar).

let args = Array(CommandLine.arguments.dropFirst())
let seconds = args.first.flatMap(Double.init) ?? 12
let name = args.count > 1 ? args[1] : "OP-1 loopback test"

var client = MIDIClientRef(), dest = MIDIEndpointRef()
var clocks: [UInt64] = [], starts = 0, stops = 0, conts = 0, other = 0
var ccs: [(ch: Int, cc: Int, value: Int)] = []
let lock = NSLock()

MIDIClientCreateWithBlock("fakedevice" as CFString, &client, nil)
MIDIDestinationCreateWithBlock(client, name as CFString, &dest) { list, _ in
    var p = list.pointee.packet
    for _ in 0..<list.pointee.numPackets {
        let bytes = withUnsafeBytes(of: p.data) { Array($0.prefix(Int(p.length))) }
        lock.lock()
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            switch b {
            case 0xF8: clocks.append(mach_absolute_time()); i += 1
            case 0xFA: starts += 1; i += 1
            case 0xFB: conts += 1; i += 1
            case 0xFC: stops += 1; i += 1
            case 0xB0...0xBF where i + 2 < bytes.count:
                ccs.append((Int(b & 0x0F), Int(bytes[i + 1]), Int(bytes[i + 2]))); i += 3
            default: other += 1; i += 1
            }
        }
        lock.unlock()
        p = MIDIPacketNext(&p).pointee
    }
}
print("listening as '\(name)' for \(seconds)s"); fflush(stdout)
RunLoop.main.run(until: Date().addingTimeInterval(seconds))

lock.lock()
var tb = mach_timebase_info(); mach_timebase_info(&tb)
func secs(_ a: UInt64, _ b: UInt64) -> Double { Double(b - a) * Double(tb.numer) / Double(tb.denom) / 1e9 }
if clocks.count > 48 {
    // Skip the first beat: the stream may start mid-beat while the app connects.
    let bpm = Double(clocks.count - 25) / 24 / secs(clocks[24], clocks.last!) * 60
    print(String(format: "clock: %d ticks, %.2f bpm", clocks.count, bpm))
} else {
    print("clock: \(clocks.count) ticks")
}
print("start \(starts)  continue \(conts)  stop \(stops)  other bytes \(other)")
print("cc: \(ccs.count)" + (ccs.isEmpty ? "" : "  first: ")
      + ccs.prefix(12).map { "ch\($0.ch + 1) cc\($0.cc)=\($0.value)" }.joined(separator: ", "))
