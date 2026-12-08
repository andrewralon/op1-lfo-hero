import CoreMIDI
import Foundation

// Reproduces the TP-7 freeze (notes/TP7_MIDI_FREEZE.md): a steady stream of track 1 volume (CC 7, channel 1), a
// 1-beat sine at 65 bpm, centre 69 ± 30 in the app's 0-99 scale, the way the app sends (one message per send,
// timestamp 0). Sends N messages a second for S seconds, then puts the volume back to its centre.
//
//   ./ccflood <port name> [messages a second, default 35] [seconds, default 120]
//
// SENDS to the device. A TP-7 that freezes needs a power cycle, then a cable replug before its MIDI port is back.

setvbuf(stdout, nil, _IOLBF, 0)
let args = CommandLine.arguments
guard args.count > 1 else {
    print("usage: ccflood <port name> [messages a second] [seconds]")
    exit(2)
}
let portName = args[1]
let rate = args.count > 2 ? Double(args[2]) ?? 35 : 35
let seconds = args.count > 3 ? Double(args[3]) ?? 120 : 120

var client = MIDIClientRef(), port = MIDIPortRef()
MIDIClientCreate("ccflood" as CFString, nil, nil, &client)
MIDIOutputPortCreate(client, "out" as CFString, &port)
var dest: MIDIEndpointRef = 0
for i in 0..<MIDIGetNumberOfDestinations() {
    var name: Unmanaged<CFString>?
    MIDIObjectGetStringProperty(MIDIGetDestination(i), kMIDIPropertyDisplayName, &name)
    if (name?.takeRetainedValue() as String?) == portName { dest = MIDIGetDestination(i) }
}
guard dest != 0 else { print("no destination named '\(portName)'"); exit(1) }

/// The app's 0-99 display value to MIDI 0-127 (the ceiling inverse of the device's `v * 99 / 127`).
func midi(_ display: Double) -> UInt8 {
    let v = Int(max(0, min(99, display.rounded())))
    return UInt8((v * 127 + 98) / 99)
}

func send(_ value: UInt8) {
    var list = MIDIPacketList()
    let packet = MIDIPacketListInit(&list)
    let bytes: [UInt8] = [0xB0, 0x07, value]
    _ = MIDIPacketListAdd(&list, MemoryLayout<MIDIPacketList>.size, packet, 0, bytes.count, bytes)
    MIDISend(port, dest, &list)
}

let period = 60.0 / 65.0   // one beat at 65 bpm
print("sending CC 7 on channel 1 to '\(portName)': \(rate) a second for \(Int(seconds)) s. watch the device.")
let start = Date()
var sent = 0
var nextReport = 10.0
while true {
    let t = Date().timeIntervalSince(start)
    if t >= seconds { break }
    send(midi(69 + 30 * sin(2 * .pi * t / period)))
    sent += 1
    if t >= nextReport { print(String(format: "%4.0f s: %d sent", t, sent)); nextReport += 10 }
    Thread.sleep(forTimeInterval: 1 / rate)
}
send(midi(69))
print("done: \(sent) messages in \(Int(seconds)) s; volume back at 69")
