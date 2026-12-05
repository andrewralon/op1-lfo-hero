import CoreMIDI
import Foundation

// Does a hardware device's CoreMIDI driver honour a *future* timestamp on a send?
//
// The Ableton VST3 plan (notes/PLANS.md, E8) relies on it: the plug-in timestamps every CC to the
// moment of its LFO tick, which on the virtual IAC bus came out as steady as Live's own routing.
// The OP-1 transmits nothing back, so this cannot be measured by machine: it is read off the
// OP-1's own MIDI monitor, which prints each incoming message ("CONTROL 01 10 20").
//
// All the messages are handed to CoreMIDI in one go, timestamped `spacing` seconds apart. If the
// driver honours the stamps, the monitor shows them one at a time, `spacing` seconds apart, as the
// lines below print "due". If it ignores them, every line appears at once, immediately.
//
//   ./futuresend [device] [spacing seconds] [count]
// Sends CC 10 (pan) on channel 1, values 20, 40, 60, ... then restores pan 64 on channels 1-4.

func str(_ e: MIDIObjectRef, _ p: CFString) -> String {
    var s: Unmanaged<CFString>?
    guard MIDIObjectGetStringProperty(e, p, &s) == noErr, let v = s else { return "" }
    return v.takeRetainedValue() as String
}

var tb = mach_timebase_info_data_t()
mach_timebase_info(&tb)
func ticks(seconds: Double) -> UInt64 { UInt64(seconds * 1e9 * Double(tb.denom) / Double(tb.numer)) }

let args = CommandLine.arguments
let target = args.count > 1 ? args[1] : "OP-1"
let spacing = args.count > 2 ? Double(args[2])! : 3.0
let count = args.count > 3 ? Int(args[3])! : 4

var dest: MIDIEndpointRef = 0
for i in 0..<MIDIGetNumberOfDestinations() {
    let e = MIDIGetDestination(i)
    if str(e, kMIDIPropertyDisplayName).lowercased().contains(target.lowercased()) { dest = e; break }
}
guard dest != 0 else { print("NO DESTINATION named \(target)"); exit(1) }

var client = MIDIClientRef(); MIDIClientCreate("futuresend" as CFString, nil, nil, &client)
var port = MIDIPortRef(); MIDIOutputPortCreate(client, "out" as CFString, &port)

func send(channel: Int, cc: Int, value: Int, at stamp: UInt64) {
    let bytes: [UInt8] = [UInt8(0xB0 | ((channel - 1) & 0x0F)), UInt8(cc & 0x7F), UInt8(value & 0x7F)]
    var buf = [UInt8](repeating: 0, count: 64)
    buf.withUnsafeMutableBytes { raw in
        let list = raw.baseAddress!.assumingMemoryBound(to: MIDIPacketList.self)
        let pkt = MIDIPacketListInit(list)
        _ = MIDIPacketListAdd(list, 64, pkt, stamp, 3, bytes)
        MIDISend(port, dest, list)
    }
}

print("sending to '\(str(dest, kMIDIPropertyDisplayName))': \(count) pan values, \(spacing)s apart")
print("watch the OP-1's MIDI monitor. each line below prints when its message is DUE.\n")
fflush(stdout)

let start = mach_absolute_time()
for i in 0..<count {
    send(channel: 1, cc: 10, value: 20 * (i + 1), at: start + ticks(seconds: spacing * Double(i + 1)))
}
print("all \(count) handed to CoreMIDI at t=0 (the first is due at \(spacing)s)"); fflush(stdout)

for i in 0..<count {
    Thread.sleep(forTimeInterval: spacing)
    print(String(format: "  t=%4.1fs  due: CONTROL 01 10 %d", spacing * Double(i + 1), 20 * (i + 1)))
    fflush(stdout)
}
Thread.sleep(forTimeInterval: 0.5)
for ch in 1...4 { send(channel: ch, cc: 10, value: 64, at: 0) }
print("\nrestored pan 64 on channels 1-4")
