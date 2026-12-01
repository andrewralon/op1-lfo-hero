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

extension View {
    /// The small centred title of an iOS sheet. Mac sheets have no navigation bar to shrink.
    func inlineNavigationTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}

extension ToolbarItemPlacement {
    /// The top left of a sheet on iOS. A Mac sheet shows no `.navigation` items (measured), so
    /// there it goes in the sheet's bottom bar, left of "done". Text only: a button here would
    /// take Escape.
    static var sheetLeading: ToolbarItemPlacement {
        #if os(iOS)
        .topBarLeading
        #else
        .cancellationAction
        #endif
    }

    /// Where "done" goes: the top right of a sheet on iOS; the confirming button on the Mac
    /// (Return presses it).
    static var sheetDone: ToolbarItemPlacement {
        #if os(iOS)
        .topBarTrailing
        #else
        .confirmationAction
        #endif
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
