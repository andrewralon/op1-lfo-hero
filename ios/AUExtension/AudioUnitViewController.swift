import CoreAudioKit
import SwiftUI
import os
#if os(macOS)
import AppKit
private typealias Hosting = NSHostingController
#else
import UIKit
private typealias Hosting = UIHostingController
#endif

/// The extension's principal class: creates the Audio Unit for the host, and shows its view.
///
/// Phase 2 placeholder: hosts show their own controls for the parameter tree (Logic: View →
/// Controls). The real panel is phase 5 of the plan in notes/PLANS.md.
public final class AudioUnitViewController: AUViewController, AUAudioUnitFactory {
    nonisolated(unsafe) private var audioUnit: OP1LFOHeroAudioUnit?
    nonisolated(unsafe) private let source = StatusSource()
    private var logTimer: Timer?
    private static let log = Logger(subsystem: "com.andrewralon.op1-lfo-hero", category: "au")

    /// Called by the host on a background thread.
    nonisolated public func createAudioUnit(with componentDescription: AudioComponentDescription) throws -> AUAudioUnit {
        let au = try OP1LFOHeroAudioUnit(componentDescription: componentDescription, options: [])
        audioUnit = au
        source.au = au
        return au
    }

    #if os(macOS)
    /// An NSViewController with no nib has no view until it is given one.
    public override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))   // wide enough for the host's plug-in header (logic hides its view menu in narrow windows)
    }
    #endif

    public override func viewDidLoad() {
        super.viewDidLoad()
        let hosting = Hosting(rootView: PlaceholderView(source: source))
        // Also to the unified log, so it can be read from a terminal while the host plays:
        // log stream --predicate 'subsystem == "com.andrewralon.op1-lfo-hero"'
        let source = self.source
        logTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            Self.log.info("\(source.line, privacy: .public)")
        }
        addChild(hosting)
        hosting.view.frame = view.bounds
        #if os(macOS)
        hosting.view.autoresizingMask = [.width, .height]
        preferredContentSize = view.bounds.size
        #else
        hosting.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        #endif
        view.addSubview(hosting.view)
        #if !os(macOS)
        hosting.didMove(toParent: self)
        #endif
    }
}

final class StatusSource {
    weak var au: OP1LFOHeroAudioUnit?

    var line: String {
        guard let h = au?.status else { return "no audio unit yet" }
        return "renders \(h.renders) · playing \(h.playing ? "yes" : "no") · transport \(h.hasTransport ? "yes" : "no")"
            + " · beat \(String(format: "%.2f", h.lastBeat)) · tempo \(String(format: "%.2f", h.lastTempo))"
            + " · context \(h.hasMusicalContext ? "yes" : "no") · midi out \(h.hasMidiOut ? "connected" : "none")"
            + " · sent \(h.sent)"
    }
}

private struct PlaceholderView: View {
    let source: StatusSource

    var body: some View {
        VStack(spacing: 8) {
            Text("op1 lfo hero").font(.headline)
            Text("edit the lfos in your host's controls view (logic: view → controls). the full panel is coming.")
                .font(.caption)
                .multilineTextAlignment(.center)
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                Text(source.line)
                    .font(.system(.caption, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.green)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0x11 / 255.0, green: 0x11 / 255.0, blue: 0x11 / 255.0))
        .foregroundStyle(.white)
    }
}
