import SwiftUI

/// The Mac app: the same app as on iOS (its `Sources/` compiled for the Mac, decision D7 in
/// notes/PLANS.md), plus the Audio Unit it carries. Launching it registers the plug-in with the
/// system; the Logic setup steps and a preview of the plug-in's panel have their own windows.
@main
struct OP1LFOHeroMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var appState = AppState()
    @StateObject private var tour = TourController()

    init() {
        // No AppKit window restoration. SwiftUI still reopens whichever of its windows was open
        // at the last quit (measured 2026-12-01: quitting with only the preview open brought back
        // only the preview), so `bringsBackMainWindowAtLaunch` makes sure the app comes too.
        UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": false])
    }

    var body: some Scene {
        // Single windows (not groups), so each is listed in the Window menu and ⌘N can't make
        // copies. The first scene is the one that opens at launch.
        Window("op1 lfo hero", id: "main") {
            AppRootView()
                .environmentObject(appState)
                .environmentObject(tour)
                // Laid out as an iPad's: every view that picks iPad sizes reads this.
                .environment(\.horizontalSizeClass, .regular)
                // Landscape-shaped, never smaller than the layout can fit (tuned in A2).
                .frame(minWidth: 1000, idealWidth: 1280, minHeight: 640, idealHeight: 800)
                .onAppear { LaunchWindows.mainAppeared = true }
        }
        .commands { AppCommands(app: appState) }

        Window("op1 lfo hero - logic pro plug-in setup", id: "instructions") {
            InstructionsView()
                .bringsBackMainWindowAtLaunch()
        }
        .windowResizability(.contentSize)

        Window("op1 lfo hero - logic pro plug-in preview", id: "panel") {
            PanelPreviewView()
                .bringsBackMainWindowAtLaunch()
        }
    }
}

/// The Mac menus: settings where every Mac app has them (⌘,), and the help sheet, the Logic
/// setup steps and the plug-in preview under Help. On iOS the same sheets open from the panel's
/// buttons.
private struct AppCommands: Commands {
    @ObservedObject var app: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("settings…") { show { app.showSettings = true } }
                .keyboardShortcut(",")
        }
        CommandGroup(replacing: .help) {
            Button("op1 lfo hero help") { show { app.showHelp = true } }
                .keyboardShortcut("?")
            Divider()
            Button("logic pro plug-in setup") { openWindow(id: "instructions") }
            Button("logic pro plug-in preview") { openWindow(id: "panel") }
        }
    }

    /// Bring the main window back (it may have been closed), then open the sheet in it. One
    /// sheet at a time: the other closes first.
    private func show(_ open: () -> Void) {
        openWindow(id: "main")
        app.showHelp = false
        app.showSettings = false
        open()
    }
}

/// SwiftUI reopens the windows that were open at the last quit, and only those. Quitting with only
/// the plug-in preview (or the Logic steps) open would bring back only that window, with the app
/// itself nowhere. So a secondary window that opens at launch, without the main window, brings
/// the main window too. Later (opening the preview from the Help menu with the main window
/// closed) it leaves things alone.
enum LaunchWindows {
    static var mainAppeared = false
    static let launchedAt = Date()
}

private struct BringsBackMainWindowAtLaunch: ViewModifier {
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear {
            // Restored windows appear together; give the main one a moment before deciding.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                guard !LaunchWindows.mainAppeared,
                      Date().timeIntervalSince(LaunchWindows.launchedAt) < 5 else { return }
                openWindow(id: "main")
            }
        }
    }
}

private extension View {
    func bringsBackMainWindowAtLaunch() -> some View { modifier(BringsBackMainWindowAtLaunch()) }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { PanelSnapshot.runIfRequested() }
    }
}

private struct InstructionsView: View {
    @Environment(\.openWindow) private var openWindow
    // The plug-in sends to the device's port itself (1.2.0, `LfoMidiOut`), so the External Instrument only brings the
    // device's audio back; it is kept because a MIDI FX slot needs an instrument on the strip.
    // Checked against Logic Pro 13 on 2026-11-27: Apple's guide ("Use MIDI plug-ins", "External
    // Instrument") for the slot names and menu paths, and a real session for the rest (the
    // restart, the Stereo submenu, the "OP-1" port name, Controls in the View menu). The traps:
    // an external MIDI track has no MIDI FX slot, and the white box at the top of a strip is
    // the patch Setting menu, not the instrument slot. The window keeps the steps short; those
    // traps are explained on the support page (docs/support.html).
    // Markdown: the bold is what to look for on screen. No full stops: each step is a short
    // instruction, not a sentence.
    private let steps = [
        "connect your device via **usb-c**: op-1 field, tx-6 or tp-7",
        "first time: **quit and reopen logic pro** to load the plug-in",
        "create a **software instrument** track",
        "show its channel strip: press **i** for the inspector or **x** for the mixer",
        "click the **instrument** slot and choose **utility → external instrument → stereo**",
        "in the external instrument window, set **midi destination** to **none**: the plug-in sends to your device itself (set **audio input** to hear the device in logic)",
        "on the channel strip, click the **midi fx** slot and choose **audio units → andrew\u{00A0}ralon → op1\u{00A0}lfo\u{00A0}hero**",   // names never split
        "the plug-in finds your device: **device** and **midi port** read **auto (op1)** (or tx6, tp7)",
        "edit lfos in the plug-in and press **play** to send to your device",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("op1 lfo hero").font(.title2.bold())
            Text("the plug-in is installed.")
                .foregroundStyle(.secondary)
                .wraps()
            Divider()
            Text("in logic pro:").font(.headline)
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                // The number hangs in its own column so wrapped lines line up with the text.
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(i + 1).").monospacedDigit().frame(width: 18, alignment: .trailing)
                    Text(LocalizedStringKey(step)).wraps()
                }
            }
            Divider()
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Button("logic pro plug-in preview") { openWindow(id: "panel") }
                Text("(does not send any midi)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(24)
        .frame(width: 540, alignment: .leading)
    }
}

private extension View {
    /// Wrap onto as many lines as the text needs. Without this, a window sized to its content
    /// gives each line one line's height and truncates it with "…".
    func wraps() -> some View { fixedSize(horizontal: false, vertical: true) }
}
