import AudioToolbox
import AVFoundation
import CoreAudioKit

// The Audio Unit itself: thin glue between the host and `LfoRenderCore` (Sources/Engine/
// LfoKernel.swift), where all of the logic lives and is unit-tested. Nothing here decides what an
// LFO does — it reads the host's clock, hands the event list to the core, and sends what comes
// back.

/// Host blocks, captured in `allocateRenderResources` and read by the render block every buffer.
final class LfoHostBlocks {
    var musicalContext: AUHostMusicalContextBlock?
    var transportState: AUHostTransportStateBlock?
    var midiOut: AUMIDIOutputEventBlock?
    var sampleRate: Double = 44_100
    /// Silence for hosts that pass output buffers with no memory. One region per channel.
    var silence: UnsafeMutablePointer<Float>?
    var silenceFrames = 0

    // Diagnostics, written by the render block and read by the plug-in window (racy reads of
    // plain values; at worst one buffer stale). They answer "is the host calling us, does it
    // say it is playing, is our midi output connected, did anything go out".
    var renders = 0
    var sent = 0
    var lastBeat = 0.0
    var lastBarStart = 0.0
    var meterNumerator = 0          // 0 until the host gives a time signature
    var meterDenominator = 0
    var lastTempo = 0.0
    var playing = false
    var hasTransport = false
    var hasMusicalContext = false
    var hasMidiOut = false
}

public final class OP1LFOHeroAudioUnit: AUAudioUnit {
    private let core: UnsafeMutablePointer<LfoRenderCore>
    private let host = LfoHostBlocks()
    private var busArray: AUAudioUnitBusArray!
    private var tree: AUParameterTree!
    private let presets: [AUAudioUnitPreset] = LfoFactoryPresets.all.enumerated().map { i, p in
        let preset = AUAudioUnitPreset()
        preset.number = i
        preset.name = p.name
        return preset
    }
    private var _currentPreset: AUAudioUnitPreset?
    /// The plug-in's own MIDI out (shared with the VST3): finds each device's port, tells the engine which devices
    /// are connected (for "auto"), sends to the port on the Mac, and tells the app a plug-in is sending.
    private var midiOut: LfoMidiOut!
    /// The render count the panel last saw change, and when (`hostRunsPlugin`).
    private var stall = (renders: 0, since: Date())

    public override init(componentDescription: AudioComponentDescription,
                         options: AudioComponentInstantiationOptions = []) throws {
        core = .allocate(capacity: 1)
        core.initialize(to: LfoRenderCore())
        try super.init(componentDescription: componentDescription, options: options)
        // One silent stereo output: Logic is reported to skip the render block of some MIDI FX
        // that have no output bus at all (Apple developer forums, thread 697640).
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        busArray = AUAudioUnitBusArray(audioUnit: self, busType: .output,
                                       busses: [try AUAudioUnitBus(format: format)])
        tree = LfoParameterTree.make(core: core)
        let core = self.core
        midiOut = LfoMidiOut { mask in core.pointee.set(LfoParamAddress.foundDevices, Float(mask)) }
        midiOut.start()
        maximumFramesToRender = 4096
        _currentPreset = presets.first   // the defaults are the first preset's ("pulse flute-peggios")
    }

    deinit {
        midiOut.stop()   // before the engine it reports to goes
        midiOut = nil
        host.silence?.deallocate()
        core.deinitialize(count: 1)
        core.deallocate()
    }

    /// Live diagnostics for the plug-in window.
    var status: LfoHostBlocks { host }

    public override var outputBusses: AUAudioUnitBusArray { busArray }
    public override var parameterTree: AUParameterTree? {
        get { tree }
        set { }
    }
    public override var midiOutputNames: [String] { ["op1 lfo hero"] }
    public override var supportsUserPresets: Bool { true }

    public override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        host.musicalContext = musicalContextBlock
        host.transportState = transportStateBlock
        host.midiOut = midiOutputEventBlock
        host.sampleRate = busArray[0].format.sampleRate
        host.silence?.deallocate()
        let frames = Int(maximumFramesToRender)
        let channels = Int(busArray[0].format.channelCount)
        host.silence = .allocate(capacity: frames * channels)
        host.silence!.initialize(repeating: 0, count: frames * channels)
        host.silenceFrames = frames
    }

    public override func deallocateRenderResources() {
        super.deallocateRenderResources()
        host.musicalContext = nil
        host.transportState = nil
        host.midiOut = nil
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        let core = self.core
        let host = self.host
        let sender = midiOut.sender
        let direct = LfoMidiOut.sendsDirectly
        return { _, timestamp, frameCount, _, outputData, eventList, _ in
            // Silence on the audio output.
            let abl = UnsafeMutableAudioBufferListPointer(outputData)
            var b = 0
            while b < abl.count {
                let bytes = Int(frameCount) * MemoryLayout<Float>.size
                if abl[b].mData == nil, let s = host.silence, b * host.silenceFrames + Int(frameCount) <= host.silenceFrames * abl.count {
                    abl[b].mData = UnsafeMutableRawPointer(s + b * host.silenceFrames)
                    abl[b].mDataByteSize = UInt32(bytes)
                }
                if let d = abl[b].mData { memset(d, 0, Int(abl[b].mDataByteSize)) }
                b += 1
            }

            // The host's clock.
            var timing = LfoHostTiming(playing: false, beat: 0, tempo: 120,
                                       sampleRate: host.sampleRate, frames: Int(frameCount))
            if let ctx = host.musicalContext {
                var tempo = 0.0, beat = 0.0, numerator = 0.0, denominator = 0, downbeat = 0.0
                if ctx(&tempo, &numerator, &denominator, &beat, nil, &downbeat), tempo > 0 {
                    timing.tempo = tempo
                    timing.beat = beat
                    if numerator > 0 && denominator > 0 {
                        // Beats are quarter notes whatever the meter: 6/8 is 3 per bar.
                        timing.meterBeat = 4 / Double(denominator)
                        timing.beatsPerBar = numerator * timing.meterBeat
                        timing.barStart = downbeat
                        host.meterNumerator = Int(numerator)
                        host.meterDenominator = denominator
                    }
                }
            }
            var hasTransport = false
            if let ts = host.transportState {
                var flags = AUHostTransportStateFlags()
                if ts(&flags, nil, nil, nil) {
                    hasTransport = true
                    timing.playing = flags.contains(.moving)
                }
            }
            core.pointee.hostHasTransport = hasTransport
            core.pointee.render(sampleTime: Int64(timestamp.pointee.mSampleTime), timing: timing,
                                events: eventList)

            host.renders &+= 1
            host.sent &+= core.pointee.outCount
            host.lastBeat = timing.beat
            host.lastBarStart = timing.barStart
            host.lastTempo = timing.tempo
            host.playing = timing.playing
            host.hasTransport = hasTransport
            host.hasMusicalContext = host.musicalContext != nil
            host.hasMidiOut = host.midiOut != nil

            // Out: passed-through MIDI and the LFOs, already merged in time order. On the Mac straight to the device's
            // port, each message at its own moment (so the External Instrument's destination stays none, and it follows
            // "auto"); on the iPad through the host. The strip still needs an instrument: with the slot empty, Logic
            // stops calling this block at all (measured 2026-12-04).
            let stamp = timestamp.pointee
            let hostTime = sender.hostTime(stamp.mHostTime, valid: stamp.mFlags.contains(.hostTimeValid),
                                           now: mach_absolute_time())
            if direct {
                sender.send(UnsafePointer(core.pointee.out), count: core.pointee.outCount,
                            device: core.pointee.activeDeviceIndex, bufferStart: Int64(stamp.mSampleTime),
                            sampleRate: host.sampleRate, hostTime: hostTime, playing: timing.playing)
            } else if let send = host.midiOut {
                sender.noteHostSend(count: core.pointee.outCount, device: core.pointee.activeDeviceIndex,
                                    hostTime: hostTime, playing: timing.playing)
                var i = 0
                while i < core.pointee.outCount {
                    let e = core.pointee.out[i]
                    var msg = (e.status, e.data1, e.data2)
                    _ = withUnsafePointer(to: &msg) {
                        $0.withMemoryRebound(to: UInt8.self, capacity: 3) {
                            send(AUEventSampleTime(e.sampleTime), 0, Int(e.length), $0)
                        }
                    }
                    i += 1
                }
            }
            return noErr
        }
    }

    // MARK: Presets

    public override var factoryPresets: [AUAudioUnitPreset]? { presets }

    /// Factory presets (number ≥ 0) are applied parameter by parameter; user presets (< 0) are
    /// saved full states, which the base class stores and `presetState(for:)` returns.
    public override var currentPreset: AUAudioUnitPreset? {
        get { _currentPreset }
        set {
            guard let preset = newValue else { _currentPreset = nil; return }
            if preset.number >= 0 {
                // The factory presets are the OP-1's: they set the device to the OP-1 ("auto" off).
                for (address, value) in LfoFactoryPresets.values(preset.number) {
                    tree.parameter(withAddress: address)?.value = value
                }
                _currentPreset = preset
            } else if let state = try? presetState(for: preset) {
                fullState = state
                _currentPreset = preset
            }
        }
    }

    // MARK: State

    /// The parameters by address, plus a schema version. Addresses are frozen (LfoParamAddress).
    ///
    /// Without the base class's own copy of the parameters (`data`): it is serialised by the
    /// parameter tree's *layout*, and restoring it into a tree laid out differently (a parameter
    /// moved into a group) throws inside `AUAudioUnit.setFullState`, which crashed the plug-in on
    /// opening a saved Logic project. The values are all in `op1lfohero.params`, by address.
    private static let baseParameterData = "data"

    public override var fullState: [String: Any]? {
        get {
            var state = super.fullState ?? [:]
            state[Self.baseParameterData] = nil
            var params: [String: NSNumber] = [:]
            for p in tree.allParameters { params[String(p.address)] = NSNumber(value: p.value) }
            state["op1lfohero.version"] = LfoStateMigration.currentVersion
            state["op1lfohero.params"] = params
            state[LfoStateMigration.portKey] = midiOut.portChoice
            return state
        }
        set {
            // Strip `data` (above): states saved before this fix still carry it.
            var base = newValue
            base?[Self.baseParameterData] = nil
            super.fullState = base
            guard let state = newValue, let params = state["op1lfohero.params"] as? [String: Any] else { return }
            midiOut.portChoice = LfoStateMigration.port(state)
            var values: [UInt64: Float] = [:]
            for (key, value) in params {
                guard let address = UInt64(key), let n = value as? NSNumber else { continue }
                values[address] = n.floatValue
            }
            let version = (newValue?["op1lfohero.version"] as? NSNumber)?.intValue ?? 1
            LfoStateMigration.migrate(&values, fromVersion: version,
                                      deviceAuto: LfoStateMigration.legacyDeviceAuto(state))
            for (address, value) in values { tree.parameter(withAddress: address)?.value = value }
        }
    }
}

// MARK: - Parameter tree
/// Identifiers are saved by some hosts alongside addresses: treat both as frozen. What the tree
/// holds is `LfoParamDescriptors.all`, shared with the VST3, so this only turns it into AU objects.
enum LfoParameterTree {
    static func make(core: UnsafeMutablePointer<LfoRenderCore>) -> AUParameterTree {
        let rw: AudioUnitParameterOptions = [.flag_IsReadable, .flag_IsWritable]

        func parameter(_ d: LfoParamDescriptor) -> AUParameter {
            if d.isMenu {
                return AUParameterTree.createParameter(withIdentifier: d.identifier, name: d.name, address: d.address,
                                                       min: 0, max: AUValue(d.strings.count - 1), unit: .indexed,
                                                       unitName: nil, flags: rw, valueStrings: d.strings,
                                                       dependentParameters: nil)
            }
            let unit: AudioUnitParameterUnit
            switch d.unit {
            case .indexed: unit = .indexed
            case .bpm: unit = .BPM
            case .generic: unit = .generic
            }
            return AUParameterTree.createParameter(withIdentifier: d.identifier, name: d.name, address: d.address,
                                                   min: d.min, max: d.max, unit: unit, unitName: nil, flags: rw,
                                                   valueStrings: nil, dependentParameters: nil)
        }

        // Loose parameters first, then each group in the order it first appears: hosts list a
        // tree's loose parameters before its groups.
        var nodes: [AUParameterNode] = []
        var groupOrder: [String] = []
        var groupNames: [String: String] = [:]
        var groupChildren: [String: [AUParameter]] = [:]
        for d in LfoParamDescriptors.all {
            if let g = d.groupId {
                if groupChildren[g] == nil { groupOrder.append(g); groupNames[g] = d.groupName ?? g }
                groupChildren[g, default: []].append(parameter(d))
            } else {
                nodes.append(parameter(d))
            }
        }
        for g in groupOrder {
            nodes.append(AUParameterTree.createGroup(withIdentifier: g, name: groupNames[g] ?? g,
                                                     children: groupChildren[g] ?? []))
        }

        let tree = AUParameterTree.createTree(withChildren: nodes)
        // Defaults first, before any observer is attached (the core already holds them).
        for p in tree.allParameters { p.value = LfoParamDefaults.value(p.address) }

        tree.implementorValueObserver = { p, v in core.pointee.set(p.address, v) }
        tree.implementorValueProvider = { p in core.pointee.value(p.address) }
        tree.implementorStringFromValueCallback = { p, valuePtr in
            let v = valuePtr?.pointee ?? p.value
            let i = Int(v.rounded())
            if let strings = p.valueStrings, i >= 0, i < strings.count { return strings[i] }
            return p.unit == .BPM ? String(format: "%.2f", v) : String(i)
        }
        return tree
    }
}

// MARK: - The panel's source

extension OP1LFOHeroAudioUnit: LfoPanelSource {
    func value(_ address: UInt64) -> Float { core.pointee.value(address) }

    /// Through the parameter tree, so the host hears about it (automation, undo, its own views).
    func set(_ address: UInt64, _ value: Float, _ gesture: LfoGesture) {
        let event: AUParameterAutomationEventType
        switch gesture {
        case .touch: event = .touch
        case .value: event = .value
        case .release: event = .release
        }
        tree.parameter(withAddress: address)?.setValue(value, originator: nil, atHostTime: 0, eventType: event)
    }

    func snapshot() -> LfoDisplaySnapshot { core.pointee.displaySnapshot() }

    /// Until the host renders it cannot be told; then whether it gave a transport state.
    var hostHasTransport: Bool { host.renders == 0 || host.hasTransport }

    var sendsMidiDirectly: Bool { LfoMidiOut.sendsDirectly }

    var midiPortChoice: String {
        get { midiOut.portChoice }
        set { midiOut.portChoice = newValue }
    }

    func midiPortNames() -> [String] { LfoMidiOut.portNames() }

    var midiProblem: String? {
        if LfoMidiOut.sendsDirectly {
            let device = Int(core.pointee.value(LfoParamAddress.activeDevice).rounded())
            let auto = Int(core.pointee.value(LfoParamAddress.device).rounded()) == LfoParamAddress.autoChoice
            return midiOut.problem(device: device, auto: auto)
        }
        // Through the host: no MIDI out usually means the plug-in is not on an External Instrument's strip.
        return host.renders > 0 && !host.hasMidiOut ? "no midi out" : nil
    }

    /// Logic calls the render block a few hundred times a second, playing or not, while the plug-in is on a strip
    /// with an instrument; with the instrument slot empty it stops calling it at all (measured 2026-12-04). So no
    /// render for 3 s means the host is not running the plug-in. Read by the panel only (main thread).
    var hostRunsPlugin: Bool {
        let now = Date()
        if host.renders != stall.renders { stall = (host.renders, now) }
        return now.timeIntervalSince(stall.since) < 3
    }

    /// As the host's own preset menu does, so the host shows the preset's name too.
    func applyPreset(_ index: Int) {
        guard presets.indices.contains(index) else { return }
        currentPreset = presets[index]
    }

    /// For the 1 s log line: the footer plus the host's tempo, what was sent, and the raw beat
    /// and downbeat (to check a host's beat units).
    var statusLine: String {
        let h = host
        let meter = h.meterNumerator > 0 ? " \(h.meterNumerator)/\(h.meterDenominator)" : ""
        return panelStatus.line + String(format: " · host %.2f bpm", h.lastTempo) + meter
            + " · sent \(h.sent)" + String(format: " · beat %.3f · bar from %.3f", h.lastBeat, h.lastBarStart)
    }
}
