import Foundation

// The shipping engine behind a plain C interface, so the C++ VST3 shell (Source/OlfhPlugin.cpp) can drive it
// without any Audio Unit types. Compiled together with the engine files by `build.sh`; nothing here is copied from
// them. The engine, its parameter list, its state, its device rule ("auto") and its MIDI out (`LfoMidiOut`) are
// the Audio Unit's own, so the Logic and the Ableton Live plug-ins cannot drift apart.
//
// Everything is flat integers, doubles and byte buffers on purpose: no struct layout is shared
// with C, so the two sides cannot disagree about padding.

// MARK: - Instance

/// A render core, the buffer the host's events are unpacked into (fixed, never grown), and the MIDI out. Plain
/// pointers and values only, so the render path can read it without reference counting.
struct OlfhInstance {
    let core: UnsafeMutablePointer<LfoRenderCore>
    let events: UnsafeMutablePointer<LfoInEvent>
    let sender: LfoMidiSender
    /// The `LfoMidiOut` that owns `sender`, retained here; released by `olfh_destroy`.
    let midiOut: Unmanaged<LfoMidiOut>
}

public typealias OlfhHandle = UnsafeMutableRawPointer

@inline(__always)
func instance(_ h: OlfhHandle) -> UnsafeMutablePointer<OlfhInstance> {
    h.assumingMemoryBound(to: OlfhInstance.self)
}

@_cdecl("olfh_create")
public func olfh_create() -> OlfhHandle {
    let core = UnsafeMutablePointer<LfoRenderCore>.allocate(capacity: 1)
    core.initialize(to: LfoRenderCore())
    let events = UnsafeMutablePointer<LfoInEvent>.allocate(capacity: LfoRenderCore.inCapacity)
    events.initialize(repeating: LfoInEvent(), count: LfoRenderCore.inCapacity)
    // The connected devices go to the engine, which resolves "auto" itself.
    let midiOut = LfoMidiOut { mask in core.pointee.set(LfoParamAddress.foundDevices, Float(mask)) }
    let p = UnsafeMutablePointer<OlfhInstance>.allocate(capacity: 1)
    p.initialize(to: OlfhInstance(core: core, events: events, sender: midiOut.sender,
                                  midiOut: Unmanaged.passRetained(midiOut)))
    return UnsafeMutableRawPointer(p)
}

@_cdecl("olfh_destroy")
public func olfh_destroy(_ h: OlfhHandle) {
    let p = instance(h)
    let out = p.pointee.midiOut.takeRetainedValue()
    out.stop()   // before the engine it reports to goes
    p.pointee.core.deinitialize(count: 1)
    p.pointee.core.deallocate()
    p.pointee.events.deallocate()
    p.deinitialize(count: 1)
    p.deallocate()
}

/// Any thread but the render thread: set a parameter by its (frozen) address.
@_cdecl("olfh_set")
public func olfh_set(_ h: OlfhHandle, _ address: UInt64, _ value: Float) {
    instance(h).pointee.core.pointee.set(address, value)
}

@_cdecl("olfh_get")
public func olfh_get(_ h: OlfhHandle, _ address: UInt64) -> Float {
    instance(h).pointee.core.pointee.value(address)
}

// MARK: - Render

/// The most host events one `olfh_render` call takes (more are ignored).
@_cdecl("olfh_event_capacity")
public func olfh_event_capacity() -> Int32 { Int32(LfoRenderCore.inCapacity) }

/// Render thread: one buffer. `frames` may be 0: a host's parameter-only call, whose parameter changes are applied
/// all the same (VST3 hosts flush parameters that way). `packed` holds `count` events of four Int64s each, in time order:
///   [0] kind (0 parameter, 1 midi) | length << 8 | status << 16 | data1 << 24 | data2 << 32
///   [1] absolute sample time (midi)      [2] parameter address      [3] the parameter value's Float bits
/// Afterwards `olfh_out_count` / `olfh_out_get` give the MIDI to send.
@_cdecl("olfh_render")
@_noLocks
public func olfh_render(_ h: OlfhHandle, _ sampleTime: Int64, _ playing: Bool, _ beat: Double,
                        _ tempo: Double, _ sampleRate: Double, _ frames: Int32,
                        _ beatsPerBar: Double, _ meterBeat: Double, _ barStart: Double,
                        _ packed: UnsafePointer<Int64>?, _ count: Int32) {
    let inst = instance(h).pointee
    var n = 0
    if let packed = packed {
        let limit = min(Int(count), LfoRenderCore.inCapacity)
        while n < limit {
            let w = packed[n * 4]
            let kind = UInt8(truncatingIfNeeded: w)
            if kind == LfoInEvent.kindParameter {
                inst.events[n] = LfoInEvent.parameter(UInt64(bitPattern: packed[n * 4 + 2]),
                                                      Float(bitPattern: UInt32(truncatingIfNeeded: packed[n * 4 + 3])))
            } else {
                inst.events[n] = LfoInEvent.midi(at: packed[n * 4 + 1], length: Int((w >> 8) & 0xFF),
                                                 UInt8(truncatingIfNeeded: w >> 16),
                                                 UInt8(truncatingIfNeeded: w >> 24),
                                                 UInt8(truncatingIfNeeded: w >> 32))
            }
            n += 1
        }
    }
    var timing = LfoHostTiming(playing: playing, beat: beat, tempo: tempo, sampleRate: sampleRate,
                               frames: Int(frames))
    timing.beatsPerBar = beatsPerBar
    timing.meterBeat = meterBeat
    timing.barStart = barStart
    inst.core.pointee.hostHasTransport = true
    inst.core.pointee.render(sampleTime: sampleTime, timing: timing, inEvents: UnsafePointer(inst.events), count: n)
}

/// Render thread, after `olfh_render`: sends this buffer's MIDI to the port of the device in use, each message at
/// its own moment. `hostTime` is the host time (mach ticks) of sample `bufferStart`.
@_cdecl("olfh_midi_send")
@_noLocks
public func olfh_midi_send(_ h: OlfhHandle, _ bufferStart: Int64, _ sampleRate: Double, _ hostTime: UInt64,
                           _ playing: Bool) {
    let inst = instance(h).pointee
    inst.sender.send(UnsafePointer(inst.core.pointee.out), count: inst.core.pointee.outCount,
                     device: inst.core.pointee.activeDeviceIndex, bufferStart: bufferStart, sampleRate: sampleRate,
                     hostTime: hostTime, playing: playing)
}

@_cdecl("olfh_out_count")
public func olfh_out_count(_ h: OlfhHandle) -> Int32 {
    Int32(instance(h).pointee.core.pointee.outCount)
}

/// Fills `out` with sampleTime, status, data1, data2, length (five Int64s).
@_cdecl("olfh_out_get")
public func olfh_out_get(_ h: OlfhHandle, _ i: Int32, _ out: UnsafeMutablePointer<Int64>) {
    let e = instance(h).pointee.core.pointee.out[Int(i)]
    out[0] = e.sampleTime
    out[1] = Int64(e.status)
    out[2] = Int64(e.data1)
    out[3] = Int64(e.data2)
    out[4] = Int64(e.length)
}

// MARK: - The published parameters (LfoParamDescriptors, shared with the Audio Unit)

/// Copies `s` as UTF-8 into `buf` (NUL-terminated, truncated to fit); returns the length written.
private func copyUTF8(_ s: String, _ buf: UnsafeMutablePointer<CChar>?, _ cap: Int32) -> Int32 {
    guard let buf = buf, cap > 0 else { return 0 }
    var n = 0
    for b in s.utf8 {
        if n >= Int(cap) - 1 { break }
        buf[n] = CChar(bitPattern: b)
        n += 1
    }
    buf[n] = 0
    return Int32(n)
}

private func descriptor(_ i: Int32) -> LfoParamDescriptor? {
    let all = LfoParamDescriptors.all
    return i >= 0 && Int(i) < all.count ? all[Int(i)] : nil
}

@_cdecl("olfh_desc_count")
public func olfh_desc_count() -> Int32 { Int32(LfoParamDescriptors.all.count) }

@_cdecl("olfh_desc_address")
public func olfh_desc_address(_ i: Int32) -> UInt64 { descriptor(i)?.address ?? 0 }

@_cdecl("olfh_desc_min")
public func olfh_desc_min(_ i: Int32) -> Double { Double(descriptor(i)?.min ?? 0) }

@_cdecl("olfh_desc_max")
public func olfh_desc_max(_ i: Int32) -> Double { Double(descriptor(i)?.max ?? 0) }

@_cdecl("olfh_desc_default")
public func olfh_desc_default(_ i: Int32) -> Double {
    guard let d = descriptor(i) else { return 0 }
    return Double(LfoParamDefaults.value(d.address))
}

/// 0 indexed, 1 bpm, 2 generic.
@_cdecl("olfh_desc_unit")
public func olfh_desc_unit(_ i: Int32) -> Int32 {
    switch descriptor(i)?.unit ?? .generic {
    case .indexed: return 0
    case .bpm: return 1
    case .generic: return 2
    }
}

/// The number of value strings: 0 for a plain number.
@_cdecl("olfh_desc_string_count")
public func olfh_desc_string_count(_ i: Int32) -> Int32 { Int32(descriptor(i)?.strings.count ?? 0) }

/// Text of a descriptor: field 0 identifier, 1 name, 2 group identifier, 3 group name, 4 value
/// string `k`. Returns the length written (0 if there is none).
@_cdecl("olfh_desc_text")
public func olfh_desc_text(_ i: Int32, _ field: Int32, _ k: Int32, _ buf: UnsafeMutablePointer<CChar>?, _ cap: Int32) -> Int32 {
    guard let d = descriptor(i) else { return copyUTF8("", buf, cap) }
    switch field {
    case 0: return copyUTF8(d.identifier, buf, cap)
    case 1: return copyUTF8(d.name, buf, cap)
    case 2: return copyUTF8(d.groupId ?? "", buf, cap)
    case 3: return copyUTF8(d.groupName ?? "", buf, cap)
    default:
        return copyUTF8(k >= 0 && Int(k) < d.strings.count ? d.strings[Int(k)] : "", buf, cap)
    }
}

// MARK: - Factory presets

@_cdecl("olfh_preset_count")
public func olfh_preset_count() -> Int32 { Int32(LfoFactoryPresets.all.count) }

@_cdecl("olfh_preset_name")
public func olfh_preset_name(_ i: Int32, _ buf: UnsafeMutablePointer<CChar>?, _ cap: Int32) -> Int32 {
    guard i >= 0, Int(i) < LfoFactoryPresets.all.count else { return copyUTF8("", buf, cap) }
    return copyUTF8(LfoFactoryPresets.all[Int(i)].name, buf, cap)
}

/// Every parameter's value for preset `i` as (address, value) pairs of doubles in `out`
/// (`cap` doubles); returns the number of pairs.
@_cdecl("olfh_preset_values")
public func olfh_preset_values(_ i: Int32, _ out: UnsafeMutablePointer<Double>?, _ cap: Int32) -> Int32 {
    guard let out = out, i >= 0, Int(i) < LfoFactoryPresets.all.count else { return 0 }
    var n = 0
    for (address, value) in LfoFactoryPresets.values(Int(i)).sorted(by: { $0.key < $1.key }) {
        if (n + 1) * 2 > Int(cap) { break }
        out[n * 2] = Double(address)
        out[n * 2 + 1] = Double(value)
        n += 1
    }
    return Int32(n)
}

// MARK: - MIDI out

private func midiOut(_ h: OlfhHandle) -> LfoMidiOut { instance(h).pointee.midiOut.takeUnretainedValue() }

/// Starts looking for the devices' ports (now, then once a second). Not from the render thread.
@_cdecl("olfh_midi_start")
public func olfh_midi_start(_ h: OlfhHandle) { midiOut(h).start() }

@_cdecl("olfh_midi_stop")
public func olfh_midi_stop(_ h: OlfhHandle) { midiOut(h).stop() }

/// The chosen port ("" = each device's own, by name), as UTF-8.
@_cdecl("olfh_midi_port_get")
public func olfh_midi_port_get(_ h: OlfhHandle, _ buf: UnsafeMutablePointer<CChar>?, _ cap: Int32) -> Int32 {
    copyUTF8(midiOut(h).portChoice, buf, cap)
}

@_cdecl("olfh_midi_port_set")
public func olfh_midi_port_set(_ h: OlfhHandle, _ name: UnsafePointer<CChar>?) {
    midiOut(h).portChoice = name.map { String(cString: $0) } ?? ""
}

// MARK: - Saved state

/// The state as bytes: the Audio Unit's `fullState` content as JSON (`op1lfohero.version`, `op1lfohero.params` by
/// address, `op1lfohero.port`), so a state means the same in either plug-in. Returns the number of bytes (more than
/// `cap` means it did not fit and nothing was written).
@_cdecl("olfh_state_save")
public func olfh_state_save(_ h: OlfhHandle, _ buf: UnsafeMutablePointer<UInt8>?, _ cap: Int32) -> Int32 {
    let core = instance(h).pointee.core
    var params: [String: NSNumber] = [:]
    for d in LfoParamDescriptors.all { params[String(d.address)] = NSNumber(value: core.pointee.value(d.address)) }
    let state: [String: Any] = ["op1lfohero.version": LfoStateMigration.currentVersion, "op1lfohero.params": params,
                                LfoStateMigration.portKey: midiOut(h).portChoice]
    guard let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]) else { return 0 }
    if let buf = buf, data.count <= Int(cap) { data.copyBytes(to: buf, count: data.count) }
    return Int32(data.count)
}

private func stateRoot(_ bytes: UnsafePointer<UInt8>?, _ len: Int32) -> [String: Any]? {
    guard let bytes = bytes, len > 0 else { return nil }
    return (try? JSONSerialization.jsonObject(with: Data(bytes: bytes, count: Int(len)))) as? [String: Any]
}

/// The saved MIDI port choice (its earlier key, `olfh.port`, too), as UTF-8 in `out`; returns its length.
@_cdecl("olfh_state_port")
public func olfh_state_port(_ bytes: UnsafePointer<UInt8>?, _ len: Int32, _ out: UnsafeMutablePointer<CChar>?, _ cap: Int32) -> Int32 {
    copyUTF8(stateRoot(bytes, len).map(LfoStateMigration.port) ?? "", out, cap)
}

/// Parses a saved state into (address, value) pairs of doubles in `out`, migrated to the current
/// layout; returns the number of pairs, or −1 if the bytes are not a state.
@_cdecl("olfh_state_values")
public func olfh_state_values(_ bytes: UnsafePointer<UInt8>?, _ len: Int32, _ out: UnsafeMutablePointer<Double>?, _ cap: Int32) -> Int32 {
    guard let out = out, let root = stateRoot(bytes, len),
          let params = root["op1lfohero.params"] as? [String: Any] else { return -1 }
    var values: [UInt64: Float] = [:]
    for (key, value) in params {
        guard let address = UInt64(key), let n = value as? NSNumber else { continue }
        values[address] = n.floatValue
    }
    let version = (root["op1lfohero.version"] as? NSNumber)?.intValue ?? 1
    LfoStateMigration.migrate(&values, fromVersion: version, deviceAuto: LfoStateMigration.legacyDeviceAuto(root))
    var n = 0
    for (address, value) in values.sorted(by: { $0.key < $1.key }) {
        if (n + 1) * 2 > Int(cap) { break }
        out[n * 2] = Double(address)
        out[n * 2 + 1] = Double(value)
        n += 1
    }
    return Int32(n)
}
