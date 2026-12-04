import SwiftUI

// Draws one waveform path per (color, inverted) pair, overlaid on a shared canvas.
// When multiple tracks share the same inversion state (identical shape), a single
// path is drawn with alternating solid color segments — no gaps, no transparency.
struct WaveformView: View {
    let wave: LfoWave
    let rateTicks: Int
    let depth: Double
    let tracks: [(color: Color, inverted: Bool)]

    var body: some View {
        Canvas { ctx, size in
            let w       = size.width
            let midY    = size.height / 2
            let waveStroke = StrokeStyle(lineWidth: size.height * 0.012, lineCap: .round, lineJoin: .round)

            var center = Path()
            center.move(to: CGPoint(x: 0, y: midY))
            center.addLine(to: CGPoint(x: w, y: midY))
            ctx.stroke(center, with: .color(C.groove), lineWidth: 1)

            // Process normal and inverted groups independently
            let normalGroup   = tracks.filter { !$0.inverted }
            let invertedGroup = tracks.filter {  $0.inverted }

            for (inverted, group) in [(false, normalGroup), (true, invertedGroup)] {
                guard !group.isEmpty else { continue }

                // Same shape for every track in this group, so one point array serves them all.
                let pts = lfoCurvePoints(wave: wave,
                                         cycleBeats: Double(rateTicks) * wave.cycleMultiplier / Double(PPQN),
                                         inverted: inverted, size: size)
                strokeStriped(&ctx, points: pts, colors: group.map(\.color), style: waveStroke)
            }
        }
        .background(C.bg2)
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}

// Editor-state preview (lfos empty) or active-LFO overlay.
struct MultiWaveformView: View {
    let lfos: [LfoClip]
    let wave: LfoWave
    let rateTicks: Int
    let depth: Double
    var tracks: [(Color, Bool)] = [(C.green, false)]
    var bpm: Double = 120.0  // used to display free-rate clip waveforms

    var body: some View {
        if lfos.isEmpty {
            WaveformView(wave: wave, rateTicks: rateTicks, depth: depth, tracks: tracks)
        } else {
            Canvas { ctx, size in
                let midY = size.height / 2
                let waveStroke = StrokeStyle(lineWidth: size.height * 0.012, lineCap: .round, lineJoin: .round)
                var center = Path()
                center.move(to: CGPoint(x: 0, y: midY))
                center.addLine(to: CGPoint(x: size.width, y: midY))
                ctx.stroke(center, with: .color(C.groove), lineWidth: 1)

                // LFOs that draw the same curve (same wave, speed and direction, whatever the
                // parameter or track) would paint over one another and leave only the last color
                // visible, so they share one path that alternates their colors, as the editor
                // curve does for several selected tracks.
                var order: [CurveKey] = []
                var colors: [CurveKey: [Color]] = [:]
                var sample: [CurveKey: LfoClip] = [:]
                for lfo in lfos {
                    let key = CurveKey(wave: lfo.wave, ticks: displayTicks(lfo), inverted: lfo.inverted)
                    if colors[key] == nil { order.append(key); sample[key] = lfo }
                    let c = lfo.track == 0 ? C.green : C.track(lfo.track)
                    if !(colors[key] ?? []).contains(c) { colors[key, default: []].append(c) }
                }
                for key in order {
                    guard let lfo = sample[key], let cs = colors[key] else { continue }
                    strokeStriped(&ctx, points: buildPoints(lfo: lfo, size: size), colors: cs,
                                  style: waveStroke)
                }
            }
            .background(C.bg2)
            .clipShape(RoundedRectangle(cornerRadius: 3))
        }
    }

    private struct CurveKey: Hashable {
        let wave: LfoWave
        let ticks: Int
        let inverted: Bool
    }

    private func displayTicks(_ lfo: LfoClip) -> Int {
        if let secs = lfo.freeRatePeriod {
            return max(1, Int(secs * max(TempoLimits.min, bpm) * Double(PPQN) / 60.0))
        }
        return lfo.rateTicks
    }

    private func buildPoints(lfo: LfoClip, size: CGSize) -> [CGPoint] {
        lfoCurvePoints(wave: lfo.wave,
                       cycleBeats: Double(displayTicks(lfo)) * lfo.wave.cycleMultiplier / Double(PPQN),
                       inverted: lfo.inverted, size: size)
    }
}

// MARK: - Shared with the plug-in panel (AUExtension/LfoPanelView.swift)

/// One LFO curve as points across `size`: `windowBeats` LFO-clock beats starting at `startBeat`,
/// one cycle every `cycleBeats`. y is the wave (−1…1) mapped onto `range`, a band of the view's
/// height in 0…1 from the top; the default is the app's ±88 % around the middle.
///
/// Random has no closed form, so it is drawn as a stable pseudo-random step per half cycle; the
/// real values come from the engine's generator.
func lfoCurvePoints(wave: LfoWave, cycleBeats: Double, inverted: Bool, size: CGSize,
                    startBeat: Double = 0, windowBeats: Double = 8,
                    map: ((Double) -> Double)? = nil) -> [CGPoint] {
    let steps = max(1, Int(size.width * 1.5))
    let cycle = max(cycleBeats, 1e-6)
    let midY = size.height / 2
    let amplitude = midY * 0.88
    var pts = [CGPoint]()
    pts.reserveCapacity(steps + 1)
    var prevStep = Int.min; var stepY = 0.0
    for i in 0...steps {
        let t = Double(i) / Double(steps)
        let cycles = (startBeat + t * windowBeats) / cycle
        var y: Double
        if wave == .random {
            let globalStep = Int((cycles * 2).rounded(.down))
            if globalStep != prevStep {
                let h = UInt32(bitPattern: Int32(truncatingIfNeeded: (globalStep + 1) &* 2654435761))
                stepY = Double(h) / Double(UInt32.max) * 2.0 - 1.0
                prevStep = globalStep
            }
            y = stepY
        } else {
            y = wave.value(at: cycles - cycles.rounded(.down))
        }
        if inverted { y = -y }
        let py: CGFloat
        if let map { py = CGFloat(map(y)) * size.height } else { py = midY - CGFloat(y) * amplitude }
        pts.append(CGPoint(x: CGFloat(t) * size.width, y: py))
    }
    return pts
}

/// Strokes `points` in one color, or in solid alternating segments when several tracks share the
/// curve. Each segment starts at the last point of the previous one so there is never a break.
/// `emphasis` draws every segment in the color at that index at another width (the plug-in's selected LFO; the
/// color, not the index, so a line shared by several LFOs on one track is thick all along).
func strokeStriped(_ ctx: inout GraphicsContext, points pts: [CGPoint], colors: [Color],
                           style: StrokeStyle, emphasis: (color: Int, lineWidth: CGFloat)? = nil) {
    guard pts.count > 1, let first = colors.first else { return }
    if colors.count == 1 {
        var path = Path()
        for (i, pt) in pts.enumerated() {
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        ctx.stroke(path, with: .color(first), style: style)
        return
    }
    // Target ~50 pt per color segment; points are ~1.5 per pt.
    let segLen = max(1, Int(waveformSegmentPt * 1.5))
    var start = 0; var ci = 0
    while start < pts.count - 1 {
        let end = min(start + segLen, pts.count - 1)
        var path = Path()
        for i in start...end {
            if i == start { path.move(to: pts[i]) } else { path.addLine(to: pts[i]) }
        }
        var segment = style
        if let emphasis, colors[ci % colors.count] == colors[emphasis.color] { segment.lineWidth = emphasis.lineWidth }
        ctx.stroke(path, with: .color(colors[ci % colors.count]), style: segment)
        ci += 1
        start = end   // overlap by 1 pt — prevents pixel-level gaps
    }
}

private let waveformSegmentPt: Double = 50  // pt per color segment when multiple same-state tracks are shown
