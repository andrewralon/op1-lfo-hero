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
/// The view is `LfoPanelView`; hosts can also show their own controls for the parameter tree
/// (Logic: View → Controls).
public final class AudioUnitViewController: AUViewController, AUAudioUnitFactory {
    nonisolated(unsafe) private var audioUnit: OP1LFOHeroAudioUnit?
    nonisolated(unsafe) private let source = StatusSource()
    private let model = LfoPanelModel()
    private var logTimer: Timer?
    private static let log = Logger(subsystem: "com.andrewralon.op1-lfo-hero", category: "au")

    /// Called by the host on a background thread.
    nonisolated public func createAudioUnit(with componentDescription: AudioComponentDescription) throws -> AUAudioUnit {
        let au = try OP1LFOHeroAudioUnit(componentDescription: componentDescription, options: [])
        audioUnit = au
        source.au = au
        let model = self.model
        DispatchQueue.main.async { model.source = au }
        return au
    }

    #if os(macOS)
    /// An NSViewController with no nib has no view until it is given one.
    public override func loadView() {
        let size = LfoPanelView.preferredSize   // wide enough for logic's plug-in header (it hides its view menu in narrow windows)
        view = NSView(frame: NSRect(x: 0, y: 0, width: size.width, height: size.height))
    }
    #endif

    public override func viewDidLoad() {
        super.viewDidLoad()
        let hosting = Hosting(rootView: LfoPanelView(model: model))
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
        preferredContentSize = LfoPanelView.preferredSize
        #endif
        view.addSubview(hosting.view)
        #if !os(macOS)
        hosting.didMove(toParent: self)
        #endif
    }
}

/// The host status for the unified log (the panel shows the same line in its footer).
final class StatusSource {
    weak var au: OP1LFOHeroAudioUnit?

    var line: String { au?.statusLine ?? "no audio unit yet" }
}
