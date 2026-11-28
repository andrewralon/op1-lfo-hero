import SwiftUI

enum C {
    static let bg      = Color(hex: "#111111")
    static let bg2     = Color(hex: "#1a1a1a")
    static let bg3     = Color(hex: "#2a2a2a")
    static let border  = Color(hex: "#454545")
    static let text    = Color(hex: "#d8d8d8")
    static let white   = Color(hex: "#FFFFFF")
    static let dim     = Color(hex: "#666666")
    static let green   = Color(hex: "#4ec94e")
    static let purple  = Color(hex: "#aa66cc")
    static let red     = Color(hex: "#c04040")
    static let orange  = Color(hex: "#e09030")
    static let yellow  = Color(hex: "#FFE500")
    static let groove  = Color(hex: "#333333")

    /// Tracks 1-4 are the fixed OP-1 palette, shared with the Python app — do not change them.
    /// 5-6 exist only for the 6-channel devices (TX-6, TP-7) and are picked to stay clear of
    /// green (active/centered), purple (preview) and red (fader fill).
    static let track: [Int: Color] = [
        1: Color(hex: "#4477bb"),
        2: Color(hex: "#bb9933"),
        3: Color(hex: "#848c94"),
        4: Color(hex: "#ff6a00"),
        5: Color(hex: "#c25fa0"),
        6: Color(hex: "#3fb0a8"),
    ]

    static func track(_ n: Int) -> Color { track[n] ?? .gray }

    // Transport button base size
    static let transportW: CGFloat = 48
    static let transportH: CGFloat = 32

    // Shared font sizes — keep these in sync across views
    static let trackLabelSize: CGFloat = 20   // mute buttons + LFO track/master buttons
}

extension Color {
    init(hex: String) {
        let s = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        self.init(
            red:   Double((v >> 16) & 0xFF) / 255,
            green: Double((v >>  8) & 0xFF) / 255,
            blue:  Double( v        & 0xFF) / 255
        )
    }
}

/// No press feedback, no transition animations — for toggle buttons that supply their own visual state.
struct ImmediateButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .transaction { $0.animation = nil }
    }
}

// A simple dark rounded button style used throughout the app
struct DarkButton: ButtonStyle {
    var color: Color = C.bg3
    var pressed: Color = Color(hex: "#3a3a3a")

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(configuration.isPressed ? pressed : color)
            .cornerRadius(4)
    }
}

#if os(iOS)   // size classes are iOS-only; the macOS plug-in (which shares this file) has no use for it
/// Light capsule used for the settings / help action buttons ("start tutorial", "reset to
/// defaults"). One style so the same button looks the same wherever it appears.
struct CapsuleButtonStyle: ButtonStyle {
    /// Capsule color. The label stays the dark background color either way.
    var fill: Color = C.text
    @Environment(\.horizontalSizeClass) private var hSize

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: hSize == .regular ? 15 : 13, weight: .semibold))
            .foregroundColor(C.bg)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 20)
            .padding(.vertical, 5)
            .background(fill.opacity(configuration.isPressed ? 0.7 : 1))
            .clipShape(Capsule())
    }
}
#endif

// Section divider with uppercase label (matches desktop panel separators)
struct SectionDivider: View {
    let label: String
    var body: some View {
        HStack(spacing: 6) {
            Rectangle().frame(height: 1).foregroundColor(C.bg3)
            Text(label.uppercased())
                .font(.system(size: 8, weight: .medium, design: .monospaced))
                .foregroundColor(C.dim)
                .fixedSize()
            Rectangle().frame(height: 1).foregroundColor(C.bg3)
        }
        .padding(.horizontal, 4)
    }
}
