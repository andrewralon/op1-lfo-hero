import SwiftUI

/// The macOS container for the Audio Unit. Launching it once registers the plug-in with the
/// system; after that it is only a page of instructions. All of the work happens in Logic.
@main
struct OP1LFOHeroMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        // Always open on the instructions. With window restoration on, quitting with only the
        // preview open brought back only the preview, and the instructions could not be found.
        UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": false])
    }

    var body: some Scene {
        // A single window (not a group), so it is listed in the Window menu and ⌘N can't make
        // copies of it. As the first scene it is the one that opens at launch.
        Window("op1 lfo hero - setup", id: "instructions") {
            InstructionsView()
        }
        .windowResizability(.contentSize)

        Window("op1 lfo hero - preview", id: "panel") {
            PanelPreviewView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { PanelSnapshot.runIfRequested() }
    }
}

private struct InstructionsView: View {
    @Environment(\.openWindow) private var openWindow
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
        "in the external instrument window, set **midi destination** to your device and **midi channel** to **all**",
        "on the channel strip, click the **midi fx** slot and choose **audio units → andrew\u{00A0}ralon → op1\u{00A0}lfo\u{00A0}hero**",   // names never split
        "edit lfos in the plug-in and press **play** to send to your device",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("op1 lfo hero").font(.title2.bold())
            Text("the plug-in is installed. you may close this window.")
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
                Button("preview the plug-in") { openWindow(id: "panel") }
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
