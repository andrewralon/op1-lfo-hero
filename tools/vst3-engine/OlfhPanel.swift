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
    private var ports: [String] = []
    private var portsRead: Date = .distantPast

    init(engine: OlfhHandle?, ctx: UnsafeMutableRawPointer?, getValue: @escaping OlfhGetValue,
         setValue: @escaping OlfhSetValue, detailText: @escaping OlfhDetailText, portList: @escaping OlfhPortList,
         portGet: @escaping OlfhPortGet, portSet: @escaping OlfhPortSet) {
        self.engine = engine
        self.ctx = ctx
        self.getValue = getValue
        self.setValue = setValue
        self.detailText = detailText
        self.portList = portList
        self.portGet = portGet
        self.portSet = portSet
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

    /// "midi port": automatic, or one of the online destinations (listed at most once a second).
    var footerMenu: LfoPanelMenu? {
        if Date().timeIntervalSince(portsRead) > 1 {
            ports = text(portList).split(separator: "\n").map(String.init)
            portsRead = Date()
        }
        let chosen = text(portGet)
        var options = ["auto"] + ports
        var selection = 0
        if !chosen.isEmpty {
            if let i = ports.firstIndex(of: chosen) { selection = i + 1 }
            else { options.append(chosen); selection = options.count - 1 }   // chosen but not there now
        }
        let names = options
        return LfoPanelMenu(label: "midi port", options: options, selection: selection, width: 16) { [weak self] i in
            guard let self, names.indices.contains(i) else { return }
            (i == 0 ? "" : names[i]).withCString { self.portSet(self.ctx, $0) }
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
                              _ port: OlfhPortGet, _ setPort: OlfhPortSet) -> UnsafeMutableRawPointer {
    MainActor.assumeIsolated {
        let source = VstPanelSource(engine: engine, ctx: ctx, getValue: getValue, setValue: setValue,
                                    detailText: detailText, portList: ports, portGet: port, portSet: setPort)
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
