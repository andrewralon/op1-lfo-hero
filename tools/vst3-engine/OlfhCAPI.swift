import Foundation

// V0 spike (notes/PLANS.md, "The real plug-in: scope and plan"): the shipping engine
// (`LfoRenderCore`) behind a plain C interface, so a C++ VST3 shell can drive it without any
// Audio Unit types. Throwaway: the real one comes after the render core takes a neutral event list
// (step V1). Compiled together with the engine files by `build.sh`, nothing here is copied.

/// An opaque handle: a heap-allocated render core.
public typealias OlfhHandle = UnsafeMutableRawPointer

@_cdecl("olfh_create")
public func olfh_create() -> OlfhHandle {
    let p = UnsafeMutablePointer<LfoRenderCore>.allocate(capacity: 1)
    p.initialize(to: LfoRenderCore())
    return UnsafeMutableRawPointer(p)
}

@_cdecl("olfh_destroy")
public func olfh_destroy(_ h: OlfhHandle) {
    let p = h.assumingMemoryBound(to: LfoRenderCore.self)
    p.deinitialize(count: 1)
    p.deallocate()
}

/// Any thread: set a parameter by its (frozen) address.
@_cdecl("olfh_set")
public func olfh_set(_ h: OlfhHandle, _ address: UInt64, _ value: Float) {
    h.assumingMemoryBound(to: LfoRenderCore.self).pointee.set(address, value)
}

@_cdecl("olfh_get")
public func olfh_get(_ h: OlfhHandle, _ address: UInt64) -> Float {
    h.assumingMemoryBound(to: LfoRenderCore.self).pointee.value(address)
}

/// Render thread: one buffer. Afterwards `olfh_out_count` / `olfh_out_get` give the MIDI to send.
@_cdecl("olfh_render")
public func olfh_render(_ h: OlfhHandle, _ sampleTime: Int64, _ playing: Bool, _ beat: Double,
                        _ tempo: Double, _ sampleRate: Double, _ frames: Int32,
                        _ beatsPerBar: Double, _ meterBeat: Double, _ barStart: Double) {
    let core = h.assumingMemoryBound(to: LfoRenderCore.self)
    var timing = LfoHostTiming(playing: playing, beat: beat, tempo: tempo, sampleRate: sampleRate,
                               frames: Int(frames))
    timing.beatsPerBar = beatsPerBar
    timing.meterBeat = meterBeat
    timing.barStart = barStart
    core.pointee.hostHasTransport = true
    core.pointee.render(sampleTime: sampleTime, timing: timing, events: nil)
}

@_cdecl("olfh_out_count")
public func olfh_out_count(_ h: OlfhHandle) -> Int32 {
    Int32(h.assumingMemoryBound(to: LfoRenderCore.self).pointee.outCount)
}

/// Fills `out` with sampleTime, then status, data1, data2 as four Int64s.
@_cdecl("olfh_out_get")
public func olfh_out_get(_ h: OlfhHandle, _ i: Int32, _ out: UnsafeMutablePointer<Int64>) {
    let e = h.assumingMemoryBound(to: LfoRenderCore.self).pointee.out[Int(i)]
    out[0] = e.sampleTime
    out[1] = Int64(e.status)
    out[2] = Int64(e.data1)
    out[3] = Int64(e.data2)
}

/// How many parameters there are (addresses are 0 ..< count; not all are in use).
@_cdecl("olfh_param_count")
public func olfh_param_count() -> Int32 { Int32(LfoParamAddress.count) }
