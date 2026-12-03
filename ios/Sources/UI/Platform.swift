import SwiftUI

// The few UIKit / AppKit types the app's views name directly, under one name for both platforms.
// The Mac app compiles the same `Sources/` as the iOS app (decision D7 in notes/PLANS.md); its
// window is laid out as an iPad's (`horizontalSizeClass` is set to `.regular` at its root).

#if os(iOS)
import UIKit
typealias PlatformView = UIView
typealias PlatformFont = UIFont
#else
import AppKit
typealias PlatformView = NSView
typealias PlatformFont = NSFont

extension NSFont {
    /// What `UIFont.lineHeight` reports: the distance between two baselines of this font.
    var lineHeight: CGFloat { ceil(ascender - descender + leading) }
}
#endif

extension View {
    /// The number pad on iOS. The Mac has a keyboard, so nothing changes there.
    func decimalPadKeyboard() -> some View {
        #if os(iOS)
        keyboardType(.decimalPad)
        #else
        self
        #endif
    }
}

/// The navigation container of a sheet: a `NavigationStack` on iOS (for its title bar). The Mac
/// draws its own title bar (`sheetTitleBar`), so nothing wraps the content there.
struct SheetNavigationStack<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        #if os(iOS)
        NavigationStack { content }
        #else
        content
        #endif
    }
}

extension View {
    /// A sheet's title bar: the title in the middle, an optional item at the top left (the version
    /// in help) and the close button at the top right.
    ///
    /// iOS: the navigation bar, small centred title, "done". Mac: a bar of its own with a round ✕,
    /// because a Mac sheet puts toolbar buttons in a grey bar along its bottom and shows no
    /// top-left items at all (measured). Escape closes it.
    func sheetTitleBar<Leading: View>(_ title: String,
                                      @ViewBuilder leading: () -> Leading = { EmptyView() }) -> some View {
        modifier(SheetTitleBar(title: title, leading: leading()))
    }
}

private struct SheetTitleBar<Leading: View>: ViewModifier {
    let title: String
    let leading: Leading
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if Leading.self != EmptyView.self {
                    ToolbarItem(placement: .topBarLeading) { leading }.withoutBubble()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("done") { dismiss() }
                }
            }
        #else
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                ZStack {
                    Text(title)
                        .font(.headline)
                        .foregroundColor(C.white)
                    HStack {
                        leading
                        Spacer()
                        Button { dismiss() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(C.text)
                                .frame(width: 26, height: 26)
                                .background(Circle().fill(C.bg3))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                        .help("close")
                        .accessibilityLabel("close")
                        .accessibilityIdentifier("sheetCloseButton")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(C.bg2)
                .overlay(alignment: .bottom) { Divider() }
            }
        #endif
    }
}

extension ToolbarContent {
    /// iOS 26 draws every toolbar item in a rounded glass bubble, which makes plain text look like
    /// a button. For information only (the version), drop the bubble where the system allows it.
    @ToolbarContentBuilder func withoutBubble() -> some ToolbarContent {
        if #available(iOS 26.0, macOS 26.0, *) {
            self.sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}

extension View {
    /// A full-screen cover on iOS (help and settings on the iPad); a sheet on the Mac, which has
    /// no full-screen covers.
    func fullScreenCoverOrSheet<Content: View>(isPresented: Binding<Bool>,
                                               @ViewBuilder content: @escaping () -> Content) -> some View {
        #if os(iOS)
        fullScreenCover(isPresented: isPresented, content: content)
        #else
        sheet(isPresented: isPresented, content: content)
        #endif
    }
}
