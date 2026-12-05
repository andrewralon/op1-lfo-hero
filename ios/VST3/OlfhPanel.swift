import AppKit
import SwiftUI

// The plug-in's panel for the VST3: the shipping SwiftUI panel (`LfoPanelView`, from ios/AUExtension, not copied) in
// an `NSHostingView` that the C++ shell adds to the host's window. The panel itself draws every menu and status the
// Logic plug-in shows; this source only answers its questions. Parameter reads and writes go through callbacks into
// the VST3 controller, so every edit reaches the host as begin / perform / end edit (which is what lets Live
// configure and automate a parameter). The live parts (waveform, tempo) and the MIDI out come from the engine.
//
// Main thread only, as the panel always is.

/// The callbacks into the controller. `ctx` is the controller, passed back unchanged.
public typealias OlfhGetEngine = @convention(c) (UnsafeMutableRawPointer?) -> OlfhHandle?
public typealias OlfhGetValue = @convention(c) (UnsafeMutableRawPointer?, UInt64) -> Float
/// `gesture`: 0 value, 1 touch (a gesture begins), 2 release (it ends).
public typealias OlfhSetValue = @convention(c) (UnsafeMutableRawPointer?, UInt64, Float, Int32) -> Void
/// Something saved but not a parameter changed (the MIDI port): the host should count the project as edited.
public typealias OlfhChanged = @convention(c) (UnsafeMutableRawPointer?) -> Void
/// Apply factory preset `index`, as the host's own program list does.
public typealias OlfhApplyPreset = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Void

/// What the panel reads and writes.
private final class VstPanelSource: LfoPanelSource {
    private let ctx: UnsafeMutableRawPointer?
    private let getEngine: OlfhGetEngine
    private let getValue: OlfhGetValue
    private let setValue: OlfhSetValue
    private let changed: OlfhChanged
    private let preset: OlfhApplyPreset

    init(ctx: UnsafeMutableRawPointer?, getEngine: @escaping OlfhGetEngine, getValue: @escaping OlfhGetValue,
         setValue: @escaping OlfhSetValue, changed: @escaping OlfhChanged, preset: @escaping OlfhApplyPreset) {
        self.ctx = ctx
        self.getEngine = getEngine
        self.getValue = getValue
        self.setValue = setValue
        self.changed = changed
        self.preset = preset
    }

    /// Asked for every time, never kept: the processor tells the controller which engine it runs, and that can
    /// arrive after the panel opens.
    private var engine: UnsafeMutablePointer<OlfhInstance>? { getEngine(ctx).map(instance) }

    func value(_ address: UInt64) -> Float { getValue(ctx, address) }

    func set(_ address: UInt64, _ value: Float, _ gesture: LfoGesture) {
        let code: Int32
        switch gesture {
        case .touch: code = 1
        case .release: code = 2
        case .value: code = 0
        }
        setValue(ctx, address, value, code)
    }

    func snapshot() -> LfoDisplaySnapshot {
        if let engine { return engine.pointee.core.pointee.displaySnapshot() }
        return LfoDisplaySnapshot(lfoBeat: 0, lfoBpm: 0, running: false,
                                  levels: [Double](repeating: -1, count: LfoKernel.capacity))
    }

    /// Live always gives a transport.
    var hostHasTransport: Bool { true }

    var sendsMidiDirectly: Bool { LfoMidiOut.sendsDirectly }

    var midiPortChoice: String {
        get { engine?.pointee.midiOut.takeUnretainedValue().portChoice ?? "" }
        set {
            guard let engine else { return }
            engine.pointee.midiOut.takeUnretainedValue().portChoice = newValue
            changed(ctx)
        }
    }

    func midiPortNames() -> [String] { LfoMidiOut.portNames() }

    var midiProblem: String? {
        guard let engine else { return nil }
        let device = Int(value(LfoParamAddress.activeDevice).rounded())
        let auto = Int(value(LfoParamAddress.device).rounded()) == LfoParamAddress.autoChoice
        return engine.pointee.midiOut.takeUnretainedValue().problem(device: device, auto: auto)
    }

    /// Through the factory program list: one edit, which Live shows and can undo in one step.
    func applyPreset(_ index: Int) { preset(ctx, Int32(index)) }

    var setupGuide: LfoSetupGuide { .live }
}

extension LfoSetupGuide {
    /// Live's steps, for the panel's "?" (the same as docs/live.html, shorter). `hostRunsPlugin` keeps its default:
    /// Live runs a MIDI effect on a MIDI track with or without an instrument after it.
    static let live = LfoSetupGuide(host: "ableton live", steps: [
        "connect your device via **usb-c**: op-1 field, tx-6 or tp-7",
        "first time: in **settings → plug-ins**, turn on **use vst3 plug-in system folders**, then **rescan**",
        "drag **op1 lfo hero** from the plug-ins browser onto a **midi track**",
        "in **settings → link, tempo & midi**, turn the device's output **track** switch **off**: the plug-in sends to your device itself",
        "click the **wrench** on the device's title bar to open this panel",
        "the plug-in finds your device: **device** and **midi port** read **auto (op1)** (or tx6, tp7)",
        "edit lfos in the plug-in and press **play** to send to your device",
    ], note: "if the device jumps or hears everything twice, its output **track** switch is still on in live's midi settings")
}

@MainActor
private final class OlfhPanelHost {
    let model = LfoPanelModel()
    let source: VstPanelSource
    var hosting: NSHostingView<LfoPanelView>?

    init(source: VstPanelSource) {
        self.source = source
        model.source = source   // weak in the model: this object keeps it alive
    }

    func attach(to parent: NSView) {
        detach()
        let view = NSHostingView(rootView: LfoPanelView(model: model))
        view.frame = parent.bounds
        view.autoresizingMask = [.width, .height]
        parent.addSubview(view)
        hosting = view
    }

    func detach() {
        hosting?.removeFromSuperview()
        hosting = nil
    }
}

@_cdecl("olfh_panel_width")
public func olfh_panel_width() -> Int32 { Int32(LfoPanelView.preferredSize.width) }

@_cdecl("olfh_panel_height")
public func olfh_panel_height() -> Int32 { Int32(LfoPanelView.preferredSize.height) }

/// A panel reading and writing through the controller `ctx`. Returns an opaque handle.
@_cdecl("olfh_panel_create")
public func olfh_panel_create(_ ctx: UnsafeMutableRawPointer?, _ getEngine: OlfhGetEngine, _ getValue: OlfhGetValue,
                              _ setValue: OlfhSetValue, _ changed: OlfhChanged,
                              _ preset: OlfhApplyPreset) -> UnsafeMutableRawPointer {
    MainActor.assumeIsolated {
        let source = VstPanelSource(ctx: ctx, getEngine: getEngine, getValue: getValue, setValue: setValue,
                                    changed: changed, preset: preset)
        return Unmanaged.passRetained(OlfhPanelHost(source: source)).toOpaque()
    }
}

/// Puts the panel in `parent` (an NSView) and fills it.
@_cdecl("olfh_panel_attach")
public func olfh_panel_attach(_ panel: UnsafeMutableRawPointer, _ parent: UnsafeMutableRawPointer) {
    MainActor.assumeIsolated {
        let host = Unmanaged<OlfhPanelHost>.fromOpaque(panel).takeUnretainedValue()
        host.attach(to: Unmanaged<NSView>.fromOpaque(parent).takeUnretainedValue())
    }
}

@_cdecl("olfh_panel_show_setup")
public func olfh_panel_show_setup(_ panel: UnsafeMutableRawPointer) {
    MainActor.assumeIsolated { Unmanaged<OlfhPanelHost>.fromOpaque(panel).takeUnretainedValue().model.showSetup = true }
}

@_cdecl("olfh_panel_detach")
public func olfh_panel_detach(_ panel: UnsafeMutableRawPointer) {
    MainActor.assumeIsolated {
        Unmanaged<OlfhPanelHost>.fromOpaque(panel).takeUnretainedValue().detach()
    }
}

@_cdecl("olfh_panel_destroy")
public func olfh_panel_destroy(_ panel: UnsafeMutableRawPointer) {
    MainActor.assumeIsolated {
        let host = Unmanaged<OlfhPanelHost>.fromOpaque(panel).takeRetainedValue()
        host.detach()
    }
}
