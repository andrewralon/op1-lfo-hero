import AppKit
import AudioToolbox
import SwiftUI

// The plug-in's panel for the VST3 (notes/PLANS.md, step V4): the shipping SwiftUI panel
// (`LfoPanelView`, from ios/AUExtension, not copied) in an `NSHostingView` that the C++ shell adds to
// the host's window. The panel reads and writes parameters through three callbacks into the VST3
// controller, so every edit reaches the host as begin / perform / end edit (which is what lets Live
// configure and automate a parameter); the live parts (waveform, tempo, status) come from the engine's
// display snapshot.
//
// Main thread only, as the panel always is.

/// The three callbacks into the controller. `ctx` is the controller, passed back unchanged.
public typealias OlfhGetValue = @convention(c) (UnsafeMutableRawPointer?, UInt64) -> Float
/// `event`: 0 value, 1 touch (a gesture begins), 2 release (it ends).
public typealias OlfhSetValue = @convention(c) (UnsafeMutableRawPointer?, UInt64, Float, Int32) -> Void
/// Writes the footer's detail line (UTF-8, NUL-terminated) into `buf`; returns its length.
public typealias OlfhDetailText = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<CChar>?, Int32) -> Int32

/// What the panel reads and writes.
private final class VstPanelSource: LfoPanelSource {
    private let engine: OlfhHandle?
    private let ctx: UnsafeMutableRawPointer?
    private let getValue: OlfhGetValue
    private let setValue: OlfhSetValue
    private let detailText: OlfhDetailText

    init(engine: OlfhHandle?, ctx: UnsafeMutableRawPointer?, getValue: @escaping OlfhGetValue,
         setValue: @escaping OlfhSetValue, detailText: @escaping OlfhDetailText) {
        self.engine = engine
        self.ctx = ctx
        self.getValue = getValue
        self.setValue = setValue
        self.detailText = detailText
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

    var panelStatus: LfoPanelStatus {
        var buf = [CChar](repeating: 0, count: 256)
        let n = Int(detailText(ctx, &buf, Int32(buf.count)))
        let detail = n > 0 ? String(cString: buf) : ""
        let running = snapshot().running
        return LfoPanelStatus(alert: running ? nil : "stopped: press play in your host", detail: detail)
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
                              _ setValue: OlfhSetValue, _ detailText: OlfhDetailText) -> UnsafeMutableRawPointer {
    MainActor.assumeIsolated {
        let source = VstPanelSource(engine: engine, ctx: ctx, getValue: getValue, setValue: setValue, detailText: detailText)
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
