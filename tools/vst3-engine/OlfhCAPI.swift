import Foundation

// The shipping engine behind a plain C interface, so a C++ VST3 shell can drive it without any
// Audio Unit types (notes/PLANS.md, "The real plug-in: scope and plan", steps V0-V2). Compiled
// together with the engine files by `build.sh`; nothing here is copied from them.
//
// Everything is flat integers, doubles and byte buffers on purpose: no struct layout is shared
// with C, so the two sides cannot disagree about padding.

// MARK: - Instance

/// A render core plus the buffer the host's events are unpacked into (fixed, never grown).
struct OlfhInstance {
    let core: UnsafeMutablePointer<LfoRenderCore>
    let events: UnsafeMutablePointer<LfoInEvent>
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
    let p = UnsafeMutablePointer<OlfhInstance>.allocate(capacity: 1)
    p.initialize(to: OlfhInstance(core: core, events: events))
    return UnsafeMutableRawPointer(p)
}

@_cdecl("olfh_destroy")
public func olfh_destroy(_ h: OlfhHandle) {
    let p = instance(h)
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

/// Render thread: one buffer. `packed` holds `count` events of four Int64s each, in time order:
///   [0] kind (0 parameter, 1 midi) | length << 8 | status << 16 | data1 << 24 | data2 << 32
///   [1] absolute sample time (midi)      [2] parameter address      [3] the parameter value's Float bits
/// Afterwards `olfh_out_count` / `olfh_out_get` give the MIDI to send.
@_cdecl("olfh_render")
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

// MARK: - Saved state

/// The state as bytes: the same content as the Audio Unit's `fullState` (`op1lfohero.version` and
/// `op1lfohero.params` by address), as JSON, so a state means the same in either, plus the shell's own keys:
/// `olfh.port` (the MIDI port this instance was told to use; empty = pick it by the device's name) and
/// `olfh.deviceAuto` (whether the device follows whichever one is connected; `autoDevice` < 0 omits it).
/// `manualDevice` ≥ 0 saves that device instead of the engine's current one: under "auto" the engine's device
/// is the detected one, and what should be restored is the last one chosen by hand.
/// Returns the number of bytes (more than `cap` means it did not fit and nothing was written).
@_cdecl("olfh_state_save")
public func olfh_state_save(_ h: OlfhHandle, _ port: UnsafePointer<CChar>?, _ autoDevice: Int32, _ manualDevice: Int32,
                            _ buf: UnsafeMutablePointer<UInt8>?, _ cap: Int32) -> Int32 {
    let core = instance(h).pointee.core
    var params: [String: NSNumber] = [:]
    for d in LfoParamDescriptors.all { params[String(d.address)] = NSNumber(value: core.pointee.value(d.address)) }
    if manualDevice >= 0 { params[String(LfoParamAddress.device)] = NSNumber(value: manualDevice) }
    var state: [String: Any] = ["op1lfohero.version": LfoStateMigration.currentVersion, "op1lfohero.params": params]
    if let port, port.pointee != 0 { state["olfh.port"] = String(cString: port) }
    if autoDevice >= 0 { state["olfh.deviceAuto"] = autoDevice != 0 }
    guard let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]) else { return 0 }
    if let buf = buf, data.count <= Int(cap) { data.copyBytes(to: buf, count: data.count) }
    return Int32(data.count)
}

/// The saved `olfh.deviceAuto`: 1 or 0, or −1 if the state has none (a state from before the setting existed:
/// it keeps the device it saved).
@_cdecl("olfh_state_auto")
public func olfh_state_auto(_ bytes: UnsafePointer<UInt8>?, _ len: Int32) -> Int32 {
    guard let bytes = bytes, len > 0,
          let root = (try? JSONSerialization.jsonObject(with: Data(bytes: bytes, count: Int(len)))) as? [String: Any],
          let on = root["olfh.deviceAuto"] as? Bool else { return -1 }
    return on ? 1 : 0
}

/// The `olfh.port` of a saved state, as UTF-8 in `out`; returns its length (0 = none saved).
@_cdecl("olfh_state_port")
public func olfh_state_port(_ bytes: UnsafePointer<UInt8>?, _ len: Int32, _ out: UnsafeMutablePointer<CChar>?, _ cap: Int32) -> Int32 {
    guard let bytes = bytes, len > 0,
          let root = (try? JSONSerialization.jsonObject(with: Data(bytes: bytes, count: Int(len)))) as? [String: Any],
          let port = root["olfh.port"] as? String else { return copyUTF8("", out, cap) }
    return copyUTF8(port, out, cap)
}

/// Parses a saved state into (address, value) pairs of doubles in `out`, migrated to the current
/// layout; returns the number of pairs, or −1 if the bytes are not a state.
@_cdecl("olfh_state_values")
public func olfh_state_values(_ bytes: UnsafePointer<UInt8>?, _ len: Int32, _ out: UnsafeMutablePointer<Double>?, _ cap: Int32) -> Int32 {
    guard let bytes = bytes, let out = out, len > 0 else { return -1 }
    let data = Data(bytes: bytes, count: Int(len))
    guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let params = root["op1lfohero.params"] as? [String: Any] else { return -1 }
    var values: [UInt64: Float] = [:]
    for (key, value) in params {
        guard let address = UInt64(key), let n = value as? NSNumber else { continue }
        values[address] = n.floatValue
    }
    let version = (root["op1lfohero.version"] as? NSNumber)?.intValue ?? 1
    LfoStateMigration.migrate(&values, fromVersion: version)
    var n = 0
    for (address, value) in values.sorted(by: { $0.key < $1.key }) {
        if (n + 1) * 2 > Int(cap) { break }
        out[n * 2] = Double(address)
        out[n * 2 + 1] = Double(value)
        n += 1
    }
    return Int32(n)
}

// MARK: - Devices

@_cdecl("olfh_device_count")
public func olfh_device_count() -> Int32 { Int32(LfoParamTable.devices.count) }

/// The k-th name fragment that identifies device `device`'s MIDI port (lowercase, as in its profile).
@_cdecl("olfh_device_token")
public func olfh_device_token(_ device: Int32, _ k: Int32, _ buf: UnsafeMutablePointer<CChar>?, _ cap: Int32) -> Int32 {
    guard device >= 0, Int(device) < LfoParamTable.devices.count else { return copyUTF8("", buf, cap) }
    let tokens = LfoParamTable.devices[Int(device)].nameTokens
    return copyUTF8(k >= 0 && Int(k) < tokens.count ? tokens[Int(k)] : "", buf, cap)
}

@_cdecl("olfh_device_token_count")
public func olfh_device_token_count(_ device: Int32) -> Int32 {
    guard device >= 0, Int(device) < LfoParamTable.devices.count else { return 0 }
    return Int32(LfoParamTable.devices[Int(device)].nameTokens.count)
}

// MARK: - Presence

/// Tells the app a plug-in is sending to `device` (the Darwin notification the app's "plug-in is
/// sending" warning listens for, `PluginPresence`). Never from the render thread: the shell calls it
/// once a second from its own timer while it is sending.
@_cdecl("olfh_presence_post")
public func olfh_presence_post(_ device: Int32) {
    guard device >= 0, Int(device) < LfoParamTable.devices.count else { return }
    PluginPresence.post(device: LfoParamTable.devices[Int(device)].id)
}

// MARK: - Device auto

/// The device to drive: by hand, or in "auto" the connected one (`LfoDeviceAuto.resolve`, shared with the
/// Audio Unit). `foundMask` has bit d set when device d's port is found.
@_cdecl("olfh_resolve_device")
public func olfh_resolve_device(_ auto: Int32, _ foundMask: UInt32, _ manual: Int32) -> Int32 {
    Int32(LfoDeviceAuto.resolve(auto: auto != 0, foundMask: foundMask, manual: Int(manual)))
}
