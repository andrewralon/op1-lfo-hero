import AVFoundation
import AudioToolbox
import CryptoKit

// Hosts the registered "op1 lfo hero" Audio Unit (aumi / olfh / Arln) the way a host does, drives a fixed
// scenario, and writes everything observable to a text file, so two builds can be compared with `diff`.
//
//   swiftc -O audiff.swift -o audiff && ./audiff out.txt
//
// It loads whichever build is registered (`pluginkit -mv -i com.andrewralon.op1-lfo-hero.mac.au`). What it
// records: the parameter tree (identifier, name, address, range, strings), every MIDI message the plug-in
// sends while the host plays at 120 bpm with notes arriving and a parameter changed mid-run and a stop and
// restart, and the parameter values after loading saved states of several versions.

func fourCC(_ s: String) -> FourCharCode { s.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) } }
let desc = AudioComponentDescription(componentType: fourCC("aumi"), componentSubType: fourCC("olfh"),
                                     componentManufacturer: fourCC("Arln"), componentFlags: 0, componentFlagsMask: 0)

func makeUnit() -> AUAudioUnit {
    var unit: AUAudioUnit?
    var done = false
    AUAudioUnit.instantiate(with: desc, options: [.loadInProcess]) { u, error in
        if let error { FileHandle.standardError.write(Data("instantiate failed: \(error)\n".utf8)) }
        unit = u
        done = true
    }
    let deadline = Date().addingTimeInterval(20)
    while !done && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    guard let unit else { print("could not instantiate the Audio Unit"); exit(2) }
    return unit
}

var out: [String] = []
func line(_ s: String) { out.append(s) }

// MARK: the parameter tree
do {
    let au = makeUnit()
    line("== parameter tree")
    func walk(_ node: AUParameterNode, _ depth: Int) {
        if let g = node as? AUParameterGroup {
            line("\(String(repeating: " ", count: depth))group \(g.identifier) '\(g.displayName)'")
            for c in g.children { walk(c, depth + 1) }
        } else if let p = node as? AUParameter {
            line("\(String(repeating: " ", count: depth))\(p.identifier) '\(p.displayName)' @\(p.address) \(p.minValue)...\(p.maxValue) unit=\(p.unit.rawValue) strings=\(p.valueStrings?.count ?? 0) first='\(p.valueStrings?.first ?? "")' last='\(p.valueStrings?.last ?? "")' default=\(p.value)")
        }
    }
    for n in au.parameterTree?.children ?? [] { walk(n, 0) }
    line("presets: \((au.factoryPresets ?? []).map { "\($0.number)=\($0.name)" }.joined(separator: ", "))")
}

// MARK: a hosted run
do {
    let au = makeUnit()
    let sampleRate = 48_000.0, frames: AUAudioFrameCount = 512, tempo = 120.0
    var beat = 0.0, playing = true
    var sent: [(Int64, [UInt8])] = []

    // "auto" device would follow whatever hardware is plugged in; fix the device by hand so runs compare.
    au.fullState = ["op1lfohero.version": 4, "op1lfohero.params": [String: NSNumber](), "op1lfohero.deviceAuto": false]
    au.maximumFramesToRender = frames
    au.musicalContextBlock = { t, num, den, b, offset, down in
        t?.pointee = tempo; num?.pointee = 4; den?.pointee = 4; b?.pointee = beat
        offset?.pointee = 0; down?.pointee = (beat / 4).rounded(.down) * 4
        return true
    }
    au.transportStateBlock = { flags, pos, _, _ in
        flags?.pointee = playing ? [.moving] : []
        pos?.pointee = beat * 60 / tempo * sampleRate
        return true
    }
    au.midiOutputEventBlock = { time, _, length, bytes in
        sent.append((Int64(time), Array(UnsafeBufferPointer(start: bytes, count: min(length, 3)))))
        return noErr
    }
    guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2),
          let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { exit(3) }
    pcm.frameLength = frames
    try au.outputBusses[0].setFormat(format)
    try au.allocateRenderResources()

    let immediate = AUEventSampleTime(bitPattern: 0xFFFF_FFFF_0000_0000)
    let slot0Center = LfoAddr.slot0 + 5
    let beatsPerBuffer = Double(frames) / sampleRate * tempo / 60
    var t: Double = 0
    for i in 0..<640 {
        playing = !(i >= 420 && i < 470)            // a stop and a restart
        if i == 100 { au.scheduleMIDIEventBlock?(immediate, 0, 3, [0x90, 60, 100]) }
        if i == 150 { au.scheduleMIDIEventBlock?(immediate, 0, 3, [0x80, 60, 0]) }
        if i == 200 { au.parameterTree?.parameter(withAddress: slot0Center)?.value = 20 }
        if i == 300 { au.parameterTree?.parameter(withAddress: LfoAddr.slot0 + 6)?.value = 70 }
        var ts = AudioTimeStamp()
        ts.mSampleTime = t
        ts.mFlags = .sampleTimeValid
        var flags = AudioUnitRenderActionFlags()
        let status = au.renderBlock(&flags, &ts, frames, 0, pcm.mutableAudioBufferList, nil)
        if status != noErr { line("render \(i) failed: \(status)") }
        t += Double(frames)
        if playing { beat += beatsPerBuffer }
    }
    au.deallocateRenderResources()

    line("== midi sent over the run: \(sent.count) messages")
    let body = sent.map { "\($0.0) " + $0.1.map { String($0) }.joined(separator: " ") }
    let digest = SHA256.hash(data: Data(body.joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined().prefix(16)
    line("digest \(digest)")
    for l in body { line("  " + l) }
}

// MARK: saved states
enum LfoAddr { static let slot0: UInt64 = 100 }
func stateValues(_ label: String, _ state: [String: Any]) {
    let au = makeUnit()
    au.fullState = state
    let values = (au.parameterTree?.allParameters ?? []).sorted { $0.address < $1.address }
    line("== state \(label)")
    line(values.map { "\($0.address)=\($0.value)" }.joined(separator: " "))
}
func params(_ d: [UInt64: Double]) -> [String: NSNumber] { Dictionary(uniqueKeysWithValues: d.map { (String($0.key), NSNumber(value: $0.value)) }) }

stateValues("version 1 (old clock mode and ratio, old param indices)", [
    "op1lfohero.version": 1,
    "op1lfohero.params": params([1: 1, 2: 3, 0: 0, 100: 1, 101: 1, 102: 4, 120: 1, 121: 2, 122: 12, 140: 1, 141: 0, 142: 5])])
stateValues("version 2", [
    "op1lfohero.version": 2,
    "op1lfohero.params": params([1: 2, 2: 6, 0: 1, 100: 1, 101: 2, 102: 9, 110: 3, 111: 8])])
stateValues("version 3 (param list without the tempo entry)", [
    "op1lfohero.version": 3,
    "op1lfohero.params": params([0: 2, 100: 1, 101: 3, 102: 2, 110: 4, 111: 7, 120: 1, 121: 1, 122: 5])])
stateValues("version 4 (current)", [
    "op1lfohero.version": 4,
    "op1lfohero.params": params([0: 1, 1: 1, 3: 96, 6: 3, 7: 2, 100: 1, 101: 2, 102: 6, 103: 3, 104: 9, 105: 40, 106: 33, 108: 1, 110: 5, 111: 4])])
stateValues("no version at all", ["op1lfohero.params": params([1: 1, 2: 4, 100: 1, 102: 3])])

let path = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "audiff.txt"
try? out.joined(separator: "\n").appending("\n").write(toFile: path, atomically: true, encoding: .utf8)
print("wrote \(path): \(out.count) lines")
