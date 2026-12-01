import SwiftUI

/// The macOS container for the Audio Unit. Launching it once registers the plug-in with the
/// system; after that it is only a page of instructions. All of the work happens in Logic.
@main
struct OP1LFOHeroMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("op1 lfo hero") {
            InstructionsView()
        }
        .windowResizability(.contentSize)

        Window("op1 lfo hero panel preview", id: "panel") {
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
    // the patch Setting menu, not the instrument slot.
    private let steps = [
        "connect your op-1 field, tx-6 or tp-7 by usb.",
        "first time only: quit and reopen logic pro, so it finds the new plug-in.",
        "create a software instrument track. (not an external midi track — those have no midi fx slot.)",
        "show its channel strip: press i for the inspector (the strip is below the track settings) or x for the mixer.",
        "click the instrument slot — the coloured box named after the instrument, such as \"e-piano\"; the mixer labels that row input. not the white setting box at the top. choose utility → external instrument → stereo.",
        "in the external instrument window, set midi destination to your device (the op-1 is listed as \"op-1\") and midi channel to all.",
        "on the same channel strip, click the midi fx slot — the space between the eq and the instrument slot — and choose audio units → andrew ralon → op1 lfo hero.",
        "press play. the plug-in window shows the lfos: click a row to edit it, click its dot to turn it on or off. logic's own list of every setting is in the view menu of the plug-in window's header (it shows the zoom, such as 138%) → controls.",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("op1 lfo hero").font(.title2.bold())
            Text("the plug-in is installed. you can close this window.")
                .foregroundStyle(.secondary)
                .wraps()
            Divider()
            Text("in logic pro:").font(.headline)
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                // The number hangs in its own column so wrapped lines line up with the text.
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(i + 1).").monospacedDigit().frame(width: 18, alignment: .trailing)
                    Text(step).wraps()
                }
            }
            Text("if it is not listed: logic pro → settings → plug-in manager → reset & rescan selection.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .wraps()
            Divider()
            Button("preview the plug-in's panel") { openWindow(id: "panel") }
            Text("the preview runs the real lfo engine at 130 bpm, but sends no midi.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .wraps()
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
