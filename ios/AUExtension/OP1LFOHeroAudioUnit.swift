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
    /// Tells the app (if it runs beside the host) that this plug-in is sending, so it can warn
    /// about two senders on one device. Main thread only; see `PluginPresence`.
    private var presenceTimer: Timer?

    // Device "auto": follow whichever device is connected (`LfoDeviceAuto`). The engine always holds the device in
    // use; the parameter tree (what the host saves and automates) holds the one chosen by hand.
    private let deviceLock = NSLock()
    private var autoDevice = true       // a state from before the setting keeps its device (see fullState)
    private var manualDevice = 0
    private var foundMask: UInt32 = 0
    private var deviceTimer: Timer?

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
        let baseObserver = tree.implementorValueObserver
        let baseProvider = tree.implementorValueProvider
        tree.implementorValueObserver = { [weak self] p, v in
            if p.address == LfoParamAddress.device, let self {
                self.deviceLock.lock(); self.manualDevice = Int(v.rounded()); self.deviceLock.unlock()
                self.applyDevice()
            } else {
                baseObserver(p, v)
            }
        }
        tree.implementorValueProvider = { [weak self] p in
            if p.address == LfoParamAddress.device, let self { return Float(self.deviceState().manual) }
            return baseProvider(p)
        }
        foundMask = LfoDeviceAuto.scan()
        applyDevice()
        DispatchQueue.main.async { [weak self] in self?.startDeviceScan() }
        maximumFramesToRender = 4096
        _currentPreset = presets.first   // the defaults are the "screenshot" preset
    }

    deinit {
        // A timer is invalidated on the thread it runs on; deinit may come from anywhere.
        if let t = presenceTimer { DispatchQueue.main.async { t.invalidate() } }
        if let t = deviceTimer { DispatchQueue.main.async { t.invalidate() } }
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

    // MARK: Device auto

    private func deviceState() -> (auto: Bool, manual: Int, mask: UInt32) {
        deviceLock.lock(); defer { deviceLock.unlock() }
        return (autoDevice, manualDevice, foundMask)
    }

    /// Puts the engine on the device in use. Only a change is sent: a device change rebuilds every slot.
    private func applyDevice() {
        let s = deviceState()
        let device = LfoDeviceAuto.resolve(auto: s.auto, foundMask: s.mask, manual: s.manual)
        if Int(core.pointee.value(LfoParamAddress.device).rounded()) != device {
            core.pointee.set(LfoParamAddress.device, Float(device))
        }
    }

    fileprivate func setAutoDevice(_ on: Bool) {
        deviceLock.lock(); autoDevice = on; deviceLock.unlock()
        applyDevice()
    }

    /// Once a second, on the main thread: which devices are connected.
    private func startDeviceScan() {
        deviceTimer?.invalidate()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            let mask = LfoDeviceAuto.scan()
            self.deviceLock.lock()
            let changed = mask != self.foundMask
            self.foundMask = mask
            self.deviceLock.unlock()
            if changed { self.applyDevice() }
        }
        RunLoop.main.add(t, forMode: .common)
        deviceTimer = t
    }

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
        startPresence()
    }

    public override func deallocateRenderResources() {
        super.deallocateRenderResources()
        host.musicalContext = nil
        host.transportState = nil
        host.midiOut = nil
        presenceTimer?.invalidate()
        presenceTimer = nil
    }

    /// Once a second, while the host plays and a slot has sent something, post the device this
    /// instance drives. Reads the same snapshot the panel draws from, never the render path.
    private func startPresence() {
        presenceTimer?.invalidate()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            let snap = self.snapshot()
            guard snap.running, snap.levels.contains(where: { $0 >= 0 }) else { return }
            let devices = LfoParamTable.devices
            let d = min(max(Int(self.value(LfoParamAddress.device)), 0), devices.count - 1)
            PluginPresence.post(device: devices[d].id)
        }
        RunLoop.main.add(t, forMode: .common)
        presenceTimer = t
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        let core = self.core
        let host = self.host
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

            // Out: passed-through MIDI and the LFOs, already merged in time order.
            if let send = host.midiOut {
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
                setAutoDevice(false)   // the factory presets are the OP-1's: they pick the OP-1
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
            state["op1lfohero.deviceAuto"] = deviceState().auto
            return state
        }
        set {
            // Strip `data` (above): states saved before this fix still carry it.
            var base = newValue
            base?[Self.baseParameterData] = nil
            super.fullState = base
            guard let params = newValue?["op1lfohero.params"] as? [String: Any] else { return }
            // A state saved before the setting existed keeps the device it saved.
            deviceLock.lock(); autoDevice = (newValue?["op1lfohero.deviceAuto"] as? Bool) ?? false; deviceLock.unlock()
            var values: [UInt64: Float] = [:]
            for (key, value) in params {
                guard let address = UInt64(key), let n = value as? NSNumber else { continue }
                values[address] = n.floatValue
            }
            let version = (newValue?["op1lfohero.version"] as? NSNumber)?.intValue ?? 1
            LfoStateMigration.migrate(&values, fromVersion: version)
            for (address, value) in values { tree.parameter(withAddress: address)?.value = value }
            applyDevice()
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
    func set(_ address: UInt64, _ value: Float, _ event: AUParameterAutomationEventType) {
        tree.parameter(withAddress: address)?.setValue(value, originator: nil, atHostTime: 0, eventType: event)
    }

    func snapshot() -> LfoDisplaySnapshot { core.pointee.displaySnapshot() }

    /// "device": auto (shown as "auto (tp7)" once a device is seen) or one of the three by hand.
    var deviceMenu: LfoPanelMenu? {
        let s = deviceState()
        let names = LfoParamNames.devices
        let seen = LfoDeviceAuto.resolve(auto: true, foundMask: s.mask, manual: s.manual)
        let label = s.mask != 0 && seen < names.count ? "auto (\(names[seen]))" : "auto"
        return LfoPanelMenu(label: "device", options: [label] + names, selection: s.auto ? 0 : 1 + s.manual, width: 10) { [weak self] i in
            guard let self else { return }
            if i == 0 {
                self.setAutoDevice(true)
            } else {
                self.setAutoDevice(false)
                let v = Float(i - 1)
                self.set(LfoParamAddress.device, v, .touch)
                self.set(LfoParamAddress.device, v, .value)
                self.set(LfoParamAddress.device, v, .release)
            }
        }
    }

    var panelStatus: LfoPanelStatus {
        let h = host
        var alert: String?
        if !core.pointee.displaySnapshot().running {
            // A host with no transport never "plays": only free-run moves the LFOs there.
            alert = h.renders > 0 && !h.hasTransport
                ? "no transport: set when stopped to free-run"
                : "stopped"
        }
        // The host has not called render yet, so there is no MIDI out to report. The tempo and
        // time signature are in the header; only whether anything can reach the device is here
        // (no MIDI out usually means the plug-in is not on an External Instrument's strip).
        if h.renders == 0 { return LfoPanelStatus(alert: alert, detail: "") }
        return LfoPanelStatus(alert: alert, detail: h.hasMidiOut ? "midi out connected" : "no midi out")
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
