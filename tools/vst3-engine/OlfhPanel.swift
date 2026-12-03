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

public typealias OlfhPortList = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<CChar>?, Int32) -> Int32
public typealias OlfhPortGet = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<CChar>?, Int32) -> Int32
public typealias OlfhPortSet = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void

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

/// Which MIDI port this instance sends to: "auto" (found by the device's name) or one the user picked.
/// Not part of the shared panel: only the VST3 has a port of its own to choose (in an Audio Unit the
/// host routes the MIDI).
@MainActor
private final class PortChoice: ObservableObject {
    @Published var chosen: String = ""
    @Published var ports: [String] = []
    private let ctx: UnsafeMutableRawPointer?
    private let list: OlfhPortList
    private let get: OlfhPortGet
    private let set: OlfhPortSet

    init(ctx: UnsafeMutableRawPointer?, list: @escaping OlfhPortList, get: @escaping OlfhPortGet, set: @escaping OlfhPortSet) {
        self.ctx = ctx; self.list = list; self.get = get; self.set = set
        refresh()
    }

    private func text(_ f: OlfhPortList) -> String {
        var buf = [CChar](repeating: 0, count: 4096)
        return f(ctx, &buf, Int32(buf.count)) > 0 ? String(cString: buf) : ""
    }

    func refresh() {
        ports = text(list).split(separator: "\n").map(String.init)
        chosen = text(get)
    }

    func choose(_ name: String) {
        name.withCString { set(ctx, $0) }
        chosen = name
    }
}

private struct PortBar: View {
    @ObservedObject var port: PortChoice
    private let mono = Font.system(size: 13, design: .monospaced)

    var body: some View {
        HStack(spacing: 8) {
            Text("midi port").font(mono).foregroundColor(C.text.opacity(0.7))
            Menu {
                Button("auto (by the device's name)") { port.choose("") }
                if !port.ports.isEmpty { Divider() }
                ForEach(port.ports, id: \.self) { name in
                    Button(name) { port.choose(name) }
                }
            } label: {
                Text(port.chosen.isEmpty ? "auto" : port.chosen).font(mono).foregroundColor(C.white)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 4).fill(C.bg3))
            if !port.chosen.isEmpty && !port.ports.contains(port.chosen) {
                Text("not found").font(mono).foregroundColor(C.orange)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: OlfhPanelLayout.barHeight)
        .frame(maxWidth: .infinity)
        .background(C.bg)
        .onAppear { port.refresh() }
    }
}

enum OlfhPanelLayout {
    /// The VST3-only bar under the shared panel.
    static let barHeight: CGFloat = 34
}

private struct OlfhPanelRoot: View {
    @ObservedObject var model: LfoPanelModel
    @ObservedObject var port: PortChoice

    var body: some View {
        VStack(spacing: 0) {
            LfoPanelView(model: model)
            PortBar(port: port)
        }
        .background(C.bg)
    }
}

@MainActor
private final class OlfhPanelHost {
    let model = LfoPanelModel()
    let source: VstPanelSource
    let port: PortChoice
    var hosting: NSHostingView<OlfhPanelRoot>?

    init(source: VstPanelSource, port: PortChoice) {
        self.source = source
        self.port = port
        model.source = source   // weak in the model: this object keeps it alive
    }

    func attach(to parent: NSView) {
        detach()
        let view = NSHostingView(rootView: OlfhPanelRoot(model: model, port: port))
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
public func olfh_panel_height() -> Int32 { Int32(LfoPanelView.preferredSize.height + OlfhPanelLayout.barHeight) }

/// A panel for the engine `engine` (may be NULL: then it shows nothing live). Returns an opaque handle.
@_cdecl("olfh_panel_create")
public func olfh_panel_create(_ engine: OlfhHandle?, _ ctx: UnsafeMutableRawPointer?, _ getValue: OlfhGetValue,
                              _ setValue: OlfhSetValue, _ detailText: OlfhDetailText, _ ports: OlfhPortList,
                              _ port: OlfhPortGet, _ setPort: OlfhPortSet) -> UnsafeMutableRawPointer {
    MainActor.assumeIsolated {
        let source = VstPanelSource(engine: engine, ctx: ctx, getValue: getValue, setValue: setValue, detailText: detailText)
        let choice = PortChoice(ctx: ctx, list: ports, get: port, set: setPort)
        return Unmanaged.passRetained(OlfhPanelHost(source: source, port: choice)).toOpaque()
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
