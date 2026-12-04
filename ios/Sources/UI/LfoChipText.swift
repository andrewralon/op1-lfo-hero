import SwiftUI

/// The text of an LFO chip, `1⇅·p1·sin·2·85±15·↻`: track (m = master), invert arrows, parameter,
/// wave, rate, centre±depth on the 0-99 display scale, then loop (↻) or one-shot (→|).
/// Shared by the app's chips (`LFOPanelView`) and the plug-in panel, so the two read the same.
enum LfoChipText {
    static func make(track: Int, inverted: Bool, param: String, wave: LfoWave, rate: String,
                     center: Int, depth: Int, loop: Bool) -> Text {
        var result = Text(track == 0 ? "m" : "\(track)")
        if inverted { result = result + Text(Image(systemName: "arrow.up.arrow.down")) }
        result = result + Text("·\(param)·\(wave.shortName)")
        result = result + Text("·\(rate)·\(center)±\(depth)·")
        result = result + Text(Image(systemName: loop ? "repeat" : "arrow.right.to.line"))
        return result
    }
}
