import AppKit
import AudioToolbox
import SwiftUI

// The plug-in's panel for the VST3 (notes/PLANS.md, step V4): the shipping SwiftUI panel
// (`LfoPanelView`, from ios/AUExtension, not copied) in an `NSHostingView` that the C++ shell adds to
// the host's window. The panel reads and writes parameters through callbacks into the VST3
// controller, so every edit reaches the host as begin / perform / end edit (which is what lets Live
// configure and automate a parameter); the live parts (waveform, tempo, status) come from the engine's
// display snapshot. The one thing only the VST3 has, the MIDI port to send to, is the panel's
// `footerMenu`.
//
// Main thread only, as the panel always is.

/// The callbacks into the controller. `ctx` is the controller, passed back unchanged.
public typealias OlfhGetValue = @convention(c) (UnsafeMutableRawPointer?, UInt64) -> Float
/// `event`: 0 value, 1 touch (a gesture begins), 2 release (it ends).
public typealias OlfhSetValue = @convention(c) (UnsafeMutableRawPointer?, UInt64, Float, Int32) -> Void
/// Writes the footer's detail line (UTF-8, NUL-terminated) into `buf`; returns its length.
public typealias OlfhDetailText = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<CChar>?, Int32) -> Int32
/// The MIDI destinations, one name per line.
public typealias OlfhPortList = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<CChar>?, Int32) -> Int32
/// The chosen port ("" = automatic).
public typealias OlfhPortGet = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<CChar>?, Int32) -> Int32
public typealias OlfhPortSet = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void
/// Device auto: bit 0 is whether auto is on; the rest is 0 if no device is seen, else 1 + the device seen.
public typealias OlfhAutoState = @convention(c) (UnsafeMutableRawPointer?) -> Int32
public typealias OlfhAutoSet = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Void
/// The port menu's "auto": 0 no port found, 1 + d device d's port found.
public typealias OlfhPortAuto = @convention(c) (UnsafeMutableRawPointer?) -> Int32

/// What the panel reads and writes.
private final class VstPanelSource: LfoPanelSource {
    private let engine: OlfhHandle?
    private let ctx: UnsafeMutableRawPointer?
    private let getValue: OlfhGetValue
    private let setValue: OlfhSetValue
    private let detailText: OlfhDetailText
    private let portList: OlfhPortList
    private let portGet: OlfhPortGet
    private let portSet: OlfhPortSet
    private let autoState: OlfhAutoState
    private let autoSet: OlfhAutoSet
    private let portAuto: OlfhPortAuto
    private var ports: [String] = []
    private var portsRead: Date = .distantPast

    init(engine: OlfhHandle?, ctx: UnsafeMutableRawPointer?, getValue: @escaping OlfhGetValue,
         setValue: @escaping OlfhSetValue, detailText: @escaping OlfhDetailText, portList: @escaping OlfhPortList,
         portGet: @escaping OlfhPortGet, portSet: @escaping OlfhPortSet, autoState: @escaping OlfhAutoState,
         autoSet: @escaping OlfhAutoSet, portAuto: @escaping OlfhPortAuto) {
        self.engine = engine
        self.ctx = ctx
        self.getValue = getValue
        self.setValue = setValue
        self.detailText = detailText
        self.portList = portList
        self.portGet = portGet
        self.portSet = portSet
        self.autoState = autoState
        self.autoSet = autoSet
        self.portAuto = portAuto
    }

    func value(_ address: UInt64) -> Float { getValue(ctx, address) }

    func set(_ address: UInt64, _ value: Float, _ event: AUParameterAutomationEventType) {
        let code: Int32
        switch event {
        case .touch: code = 1
        case .release: code = 2
        default: code = 0
        }
        setValue(ctx, address, value, code)
    }

    func snapshot() -> LfoDisplaySnapshot {
        if let engine { return instance(engine).pointee.core.pointee.displaySnapshot() }
        return LfoDisplaySnapshot(lfoBeat: 0, lfoBpm: 0, running: false,
                                  levels: [Double](repeating: -1, count: LfoKernel.capacity))
    }

    private func text(_ f: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<CChar>?, Int32) -> Int32) -> String {
        var buf = [CChar](repeating: 0, count: 4096)
        return f(ctx, &buf, Int32(buf.count)) > 0 ? String(cString: buf) : ""
    }

    /// "stopped" while nothing moves; the detail is only for a problem (no port found): when the port is
    /// found, the footer's port menu already says which one it is.
    var panelStatus: LfoPanelStatus {
        LfoPanelStatus(alert: snapshot().running ? nil : "stopped", detail: text(detailText))
    }

    /// "device": auto (read as "auto (tp7)" once a device is seen, whether or not auto is chosen) or one of the three.
    var deviceMenu: LfoPanelMenu? {
        let state = Int(autoState(ctx))
        let autoOn = state & 1 != 0
        let seen = state >> 1
        let names = LfoParamNames.devices
        let label = seen > 0 && seen - 1 < names.count ? "auto (\(names[seen - 1]))" : "auto"
        let manual = min(max(Int(getValue(ctx, LfoParamAddress.device).rounded()), 0), names.count - 1)
        return LfoPanelMenu(label: "device", options: [label] + names, selection: autoOn ? 0 : 1 + manual, width: 10) { [weak self] i in
            guard let self else { return }
            if i == 0 {
                self.autoSet(self.ctx, 1)
            } else {
                self.autoSet(self.ctx, 0)
                // A gesture the host can record, as every control in the panel.
                self.setValue(self.ctx, LfoParamAddress.device, Float(i - 1), 1)
                self.setValue(self.ctx, LfoParamAddress.device, Float(i - 1), 0)
                self.setValue(self.ctx, LfoParamAddress.device, Float(i - 1), 2)
            }
        }
    }

    /// "midi port": automatic, or one of the online destinations (listed at most once a second).
    var footerMenu: LfoPanelMenu? {
        if Date().timeIntervalSince(portsRead) > 1 {
            ports = text(portList).split(separator: "\n").map(String.init)
            portsRead = Date()
        }
        let chosen = text(portGet)
        // The first entry reads like the device menu's: "auto" when no port is found, "auto (tp7)" when one is.
        let found = Int(portAuto(ctx))
        let names = LfoParamNames.devices
        let autoLabel = found > 0 && found - 1 < names.count ? "auto (\(names[found - 1]))" : "auto"
        var options = [autoLabel] + ports
        var selection = 0
        if !chosen.isEmpty {
            if let i = ports.firstIndex(of: chosen) { selection = i + 1 }
            else { options.append(chosen); selection = options.count - 1 }   // chosen but not there now
        }
        let optionNames = options
        return LfoPanelMenu(label: "midi port", options: options, selection: selection, width: 16) { [weak self] i in
            guard let self, optionNames.indices.contains(i) else { return }
            (i == 0 ? "" : optionNames[i]).withCString { self.portSet(self.ctx, $0) }
        }
    }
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

/// A panel for the engine `engine` (may be NULL: then it shows nothing live). Returns an opaque handle.
@_cdecl("olfh_panel_create")
public func olfh_panel_create(_ engine: OlfhHandle?, _ ctx: UnsafeMutableRawPointer?, _ getValue: OlfhGetValue,
                              _ setValue: OlfhSetValue, _ detailText: OlfhDetailText, _ ports: OlfhPortList,
                              _ port: OlfhPortGet, _ setPort: OlfhPortSet, _ autoState: OlfhAutoState,
                              _ autoSet: OlfhAutoSet, _ portAuto: OlfhPortAuto) -> UnsafeMutableRawPointer {
    MainActor.assumeIsolated {
        let source = VstPanelSource(engine: engine, ctx: ctx, getValue: getValue, setValue: setValue,
                                    detailText: detailText, portList: ports, portGet: port, portSet: setPort,
                                    autoState: autoState, autoSet: autoSet, portAuto: portAuto)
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
