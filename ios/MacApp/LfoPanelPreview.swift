import AppKit
import SwiftUI

/// The real engine (`LfoRenderCore`) clocked by a timer as if a host were playing at 130 bpm, for
/// the panel preview window. Nothing is sent anywhere: the preview has no MIDI output.
final class LfoPreviewSource: LfoPanelSource {
    private let core: UnsafeMutablePointer<LfoRenderCore>
    private var beat = 0.0
    private var sampleTime: Int64 = 0
    private var timer: Timer?
    private let tempo = 130.0
    private let sampleRate = 48_000.0
    private let frames = 480          // 10 ms buffers
    /// The pretend host's time signature, in quarter-note beats (4/4 unless `--meter` says).
    var beatsPerBar = 4.0
    var meterBeat = 1.0

    init(running: Bool) {
        core = .allocate(capacity: 1)
        core.initialize(to: LfoRenderCore())
        core.pointee.hostHasTransport = true
        guard running else { return }
        // The common run-loop modes, as a host's audio thread would: the engine keeps running
        // while a menu is open or a slider is dragged.
        let t = Timer(timeInterval: Double(frames) / sampleRate, repeats: true) { [weak self] _ in
            self?.renderBuffer()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    deinit {
        timer?.invalidate()
        core.deinitialize(count: 1)
        core.deallocate()
    }

    /// Play `beats` host beats at once (for a still snapshot with the playhead part-way along).
    func advance(hostBeats beats: Double) {
        let buffers = Int(beats * 60 / tempo * sampleRate / Double(frames))
        for _ in 0..<buffers { renderBuffer() }
    }

    private func renderBuffer() {
        let timing = LfoHostTiming(playing: true, beat: beat, tempo: tempo, sampleRate: sampleRate, frames: frames,
                                   beatsPerBar: beatsPerBar, meterBeat: meterBeat,
                                   barStart: (beat / beatsPerBar).rounded(.down) * beatsPerBar)
        core.pointee.render(sampleTime: sampleTime, timing: timing, events: nil)
        sampleTime += Int64(frames)
        beat += Double(frames) / sampleRate * tempo / 60
    }

    func value(_ address: UInt64) -> Float { core.pointee.value(address) }
    func set(_ address: UInt64, _ value: Float, _ gesture: LfoGesture) {
        core.pointee.set(address, value)
    }
    func snapshot() -> LfoDisplaySnapshot { core.pointee.displaySnapshot() }
    var hostHasTransport: Bool { true }
    /// As the Mac plug-in, so the preview shows its port menu; nothing is sent (`--set 9=<mask>` pretends devices
    /// are connected).
    var sendsMidiDirectly: Bool { true }
    /// For `--not-running` snapshots: the footer and "?" as when the host has stopped running the plug-in.
    var notRunning = false
    var hostRunsPlugin: Bool { !notRunning }
    var midiPortChoice = ""
    func midiPortNames() -> [String] { LfoMidiOut.portNames() }
    var midiProblem: String? { "preview (no midi out)" }
}

/// The preview window's content: the plug-in's panel on the stand-alone engine.
struct PanelPreviewView: View {
    @StateObject private var model = LfoPanelModel()
    @State private var source = LfoPreviewSource(running: true)

    var body: some View {
        LfoPanelView(model: model)
            .frame(minWidth: LfoPanelView.preferredSize.width * 0.75,
                   idealWidth: LfoPanelView.preferredSize.width,
                   minHeight: LfoPanelView.preferredSize.height * 0.75,
                   idealHeight: LfoPanelView.preferredSize.height)
            .onAppear { model.source = source }
    }
}

/// `--panel-snapshot <path.png> [--size 780x460] [--slot 1-8] [--stopped] [--meter 6/8] [--ratio "× 2/3"] [--set <address>=<value> …] [--setup] [--not-running]`: render the panel off screen, with the
/// engine 5⅓ LFO beats in, write a PNG and quit. For reviewing the layout without a host. The app
/// is sandboxed, so the PNG usually lands in its container's tmp folder; the path is printed.
enum PanelSnapshot {
    @MainActor
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--panel-snapshot"), i + 1 < args.count else { return }
        let path = args[i + 1]
        var size = LfoPanelView.preferredSize
        if let j = args.firstIndex(of: "--size"), j + 1 < args.count {
            let parts = args[j + 1].split(separator: "x").compactMap { Double($0) }
            if parts.count == 2 { size = CGSize(width: parts[0], height: parts[1]) }
        }

        let source = LfoPreviewSource(running: false)
        if let k = args.firstIndex(of: "--meter"), k + 1 < args.count {
            let nd = args[k + 1].split(separator: "/").compactMap { Double($0) }
            if nd.count == 2, nd[0] > 0, nd[1] > 0 {
                source.meterBeat = 4 / nd[1]
                source.beatsPerBar = nd[0] * source.meterBeat
            }
        }
        if let k = args.firstIndex(of: "--ratio"), k + 1 < args.count,
           let i = LfoClockSettings.ratios.firstIndex(where: { $0.label == args[k + 1] }) {
            source.set(LfoParamAddress.clockMode, Float(LfoClockSettings.Choice.multiplier.rawValue), .value)
            source.set(LfoParamAddress.clockRatio, Float(i), .value)
        }
        // `--set <address>=<value>`, repeatable: any parameter, e.g. the longest menu choices.
        for (k, arg) in args.enumerated() where arg == "--set" && k + 1 < args.count {
            let kv = args[k + 1].split(separator: "=")
            if kv.count == 2, let addr = UInt64(kv[0]), let v = Float(kv[1]) { source.set(addr, v, .value) }
        }
        // 8 host beats × 2/3 = 5⅓ LFO beats; `--stopped` leaves the host stopped instead.
        if !args.contains("--stopped") { source.advance(hostBeats: 8) }
        source.notRunning = args.contains("--not-running")   // the host has stopped running the plug-in
        let model = LfoPanelModel()
        model.source = source
        model.showSetup = args.contains("--setup")            // the "?" overlay
        if let k = args.firstIndex(of: "--slot"), k + 1 < args.count, let n = Int(args[k + 1]),
           (1...LfoKernel.capacity).contains(n) {
            model.selected = n - 1
        }
        let hosting = NSHostingView(rootView: LfoPanelView(model: model))
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()

        // Let SwiftUI lay out and draw (TimelineView, Canvas) before capturing.
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))
        hosting.layoutSubtreeIfNeeded()
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { exit(1) }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
        // The app is sandboxed: a path outside its container fails, so fall back to the
        // container's temporary folder and say where the file went.
        let wanted = URL(fileURLWithPath: path)
        let fallback = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(wanted.lastPathComponent)
        for url in [wanted, fallback] where (try? png.write(to: url)) != nil {
            print("wrote \(url.path) (\(Int(size.width))x\(Int(size.height)))")
            exit(0)
        }
        print("could not write \(path)")
        exit(1)
    }
}
