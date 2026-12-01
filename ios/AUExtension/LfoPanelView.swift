import AudioToolbox
import SwiftUI

// The plug-in's own panel (plan phase 5). Everything it shows is read from the parameter values
// and the engine's display snapshot; everything it changes goes through the parameter tree, so
// the host sees each edit (automation in Touch/Latch, undo, the Controls view stays in step).
//
// Shared by the Audio Unit extensions (iOS and macOS) and the Mac app's preview window.

// MARK: - Source

/// Where the panel reads and writes: the Audio Unit in a host, or a stand-alone engine in the
/// Mac app's preview. Called on the main thread only.
protocol LfoPanelSource: AnyObject {
    func value(_ address: UInt64) -> Float
    /// `event` brackets a drag with `.touch` … `.release`, so a host can record it as automation.
    func set(_ address: UInt64, _ value: Float, _ event: AUParameterAutomationEventType)
    func snapshot() -> LfoDisplaySnapshot
    /// The footer: why nothing is moving (if it is not), then the host's tempo and MIDI out.
    var panelStatus: LfoPanelStatus { get }
}

struct LfoPanelStatus {
    /// Shown first and brighter, e.g. "stopped: press play in your host". nil while running.
    var alert: String?
    var detail: String

    /// Both, for a log line.
    var line: String { [alert, detail.isEmpty ? nil : detail].compactMap { $0 }.joined(separator: " · ") }
}

// MARK: - Model

/// The panel's copy of the parameter values, polled from the source (a host can change them
/// at any time: automation, presets, its own Controls view), published only when they change.
@MainActor
final class LfoPanelModel: ObservableObject {
    weak var source: LfoPanelSource? { didSet { refresh() } }
    @Published private(set) var values: [Float]
    @Published var selected = 0
    private var timer: Timer?

    typealias F = LfoParamAddress.Slot

    init() {
        values = (0..<LfoParamAddress.count).map { LfoParamDefaults.value(UInt64($0)) }
    }

    func start() {
        guard timer == nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        guard let source else { return }
        var next = values
        for a in next.indices { next[a] = source.value(UInt64(a)) }
        if next != values { values = next }
    }

    // MARK: Reading

    func index(_ address: UInt64) -> Int { Int(values[Int(address)].rounded()) }
    func flag(_ address: UInt64) -> Bool { values[Int(address)] >= 0.5 }

    var device: Int { min(max(index(LfoParamAddress.device), 0), LfoParamTable.devices.count - 1) }

    /// The default: rates are bars of the host's time signature, no ratio to think about.
    var followsProject: Bool {
        !flag(LfoParamAddress.clockMode) && index(LfoParamAddress.clockRatio) == LfoClockSettings.projectIndex
    }

    /// The lfo clock menu folds the clock-mode and clock-ratio parameters into one choice.
    static let clockChoices = ["follow project", "host tempo", "fixed bpm"]
    var clockChoice: Int { flag(LfoParamAddress.clockMode) ? 2 : (followsProject ? 0 : 1) }

    func chooseClock(_ choice: Int) {
        switch choice {
        case 0:
            choose(LfoParamAddress.clockMode, 0)
            choose(LfoParamAddress.clockRatio, LfoClockSettings.projectIndex)
        case 1:
            choose(LfoParamAddress.clockMode, 0)
            if followsProject { choose(LfoParamAddress.clockRatio, 3) }   // × 1
        default:
            choose(LfoParamAddress.clockMode, 1)
        }
    }

    /// The rate as the panel shows it. Following the project, the menu adds what each rate
    /// means, "2 (2 bars)" or "f3 (2.31 s)", and a chip reads "2bar". Otherwise the app's label
    /// ("2", "f3"), with the meaning beside the menu.
    func rateLabel(_ rateIndex: Int, wave: LfoWave, short: Bool) -> String {
        let app = rateChipLabel(for: rateIndex)
        guard followsProject else { return app }
        if let bars = Self.barsLabel(rateIndex, wave: wave, short: short) { return short ? bars : "\(app) (\(bars))" }
        if !short, let secs = Self.secondsLabel(rateIndex, wave: wave) { return "\(app) (\(secs))" }
        return app
    }

    /// A free rate's cycle length: "850 ms", "2.31 s".
    nonisolated static func secondsLabel(_ rateIndex: Int, wave: LfoWave) -> String? {
        guard let secs = FREE_RATE_SECONDS[rateIndex] else { return nil }
        let s = secs * wave.cycleMultiplier
        return s < 1 ? String(format: "%.0f ms", s * 1000) : String(format: "%.2f s", s)
    }

    /// Synced rates in bars, with four LFO beats to a bar (what "follow project" does).
    static func barsLabel(_ rateIndex: Int, wave: LfoWave, short: Bool) -> String? {
        guard let ticks = RATE_TICKS[rateIndex] else { return nil }
        let bars = Double(ticks) * wave.cycleMultiplier / Double(PPQN) / 4
        let unit = short ? "bar" : (bars > 1 ? " bars" : " bar")
        if bars >= 1 { return "\(Int(bars.rounded()))\(unit)" }
        let n = Int((1 / bars).rounded())
        let fraction = [2: "½", 4: "¼", 8: "⅛"][n] ?? "1/\(n)"
        return fraction + unit
    }
    var profile: DeviceProfile { LfoParamTable.devices[device] }

    func slot(_ s: Int) -> LfoSlotSummary {
        let a = { LfoParamAddress.slot(s, $0) }
        let waves = LfoWave.allCases
        return LfoSlotSummary(
            on: flag(a(F.on)),
            track: index(a(F.track)),
            param: index(a(F.param(forDevice: device))),
            wave: waves[min(max(index(a(F.wave)), 0), waves.count - 1)],
            rateIndex: min(max(index(a(F.rate)) + 1, 1), 25),
            center: index(a(F.center)),
            depth: index(a(F.depth)),
            inverted: flag(a(F.invert)),
            mode: index(a(F.mode)))
    }

    func paramShort(_ s: LfoSlotSummary) -> String {
        let params = profile.params
        return params.indices.contains(s.param) ? params[s.param].short : "?"
    }

    // MARK: Writing

    func set(_ address: UInt64, _ value: Float,
             _ event: AUParameterAutomationEventType = .value) {
        values[Int(address)] = value
        source?.set(address, value, event)
    }

    /// A discrete choice (menu, button): one touch-value-release, so Touch mode records it.
    func choose(_ address: UInt64, _ value: Int) {
        set(address, Float(value), .touch)
        set(address, Float(value), .value)
        set(address, Float(value), .release)
    }

    func slotAddress(_ field: UInt64) -> UInt64 { LfoParamAddress.slot(selected, field) }
}

/// One slot's settings, decoded from its parameters.
struct LfoSlotSummary {
    var on: Bool
    var track: Int          // 0 = master
    var param: Int          // index into the device profile's params
    var wave: LfoWave
    var rateIndex: Int      // the app's rate index, 1-25
    var center: Int         // 0-99
    var depth: Int          // 0-99
    var inverted: Bool
    var mode: Int           // LfoSlot.loop / .oneShotOnPlay / .oneShotOnNote

    var loop: Bool { mode == Int(LfoSlot.loop) }

    /// LFO-clock beats per cycle. Free rates are in seconds, so they need the LFO tempo.
    func cycleBeats(lfoBpm: Double) -> Double {
        let mult = wave.cycleMultiplier
        if let ticks = RATE_TICKS[rateIndex] { return Double(ticks) * mult / Double(PPQN) }
        if let secs = FREE_RATE_SECONDS[rateIndex] { return secs * mult * max(lfoBpm, 1) / 60 }
        return 8
    }

    /// "2 bars", "8 beats", "1/8 beat", "2.31 s": what the rate means, beside its menu. In whole
    /// bars when it is a whole number of the host's bars (`barBeats`: a bar in LFO beats, 0 = unknown).
    func rateMeaning(barBeats: Double) -> String {
        if let ticks = RATE_TICKS[rateIndex] {
            let beats = Double(ticks) * wave.cycleMultiplier / Double(PPQN)
            if barBeats > 0 {
                let bars = beats / barBeats
                if bars >= 1 && abs(bars - bars.rounded()) < 1e-6 {
                    return "\(Int(bars.rounded())) bar\(bars.rounded() == 1 ? "" : "s")"
                }
            }
            if beats >= 1 { return "\(Int(beats)) beat\(beats == 1 ? "" : "s")" }
            return "1/\(Int((1 / beats).rounded())) beat"
        }
        return LfoPanelModel.secondsLabel(rateIndex, wave: wave) ?? ""
    }
}

// MARK: - Metrics

/// Every dimension of the panel, as a fraction of the panel's own size (the CLAUDE.md
/// `LayoutMetrics` rules: no hard-coded points in leaf views except 1 pt strokes).
struct PanelMetrics {
    let size: CGSize
    var w: CGFloat { size.width }
    var h: CGFloat { size.height }

    // Tier 1: zones.
    var pad: CGFloat { w * 0.014 }
    var gap: CGFloat { w * 0.009 }
    var headerH: CGFloat { h * 0.075 }
    var waveH: CGFloat { h * 0.30 }
    var footerH: CGFloat { h * 0.06 }
    var listW: CGFloat { w * 0.43 }

    // Tier 2: content.
    var title: CGFloat { h * 0.038 }
    var font: CGFloat { h * 0.03 }
    var small: CGFloat { h * 0.025 }
    var corner: CGFloat { h * 0.008 }
    var dot: CGFloat { h * 0.022 }
    /// The height of every boxed control (menus, chips), and the side of a track button.
    var fieldH: CGFloat { font * 1.25 + innerPad * 2 }
    var meaningW: CGFloat { w * 0.085 }
    var valueW: CGFloat { w * 0.04 }
    var innerPad: CGFloat { w * 0.006 }
    var waveStroke: CGFloat { h * 0.006 }
    var waveStrokeSelected: CGFloat { h * 0.01 }
    var waveInset: CGFloat { 0.08 }          // fraction of the waveform height kept clear
}

private struct PanelMetricsKey: EnvironmentKey {
    static let defaultValue = PanelMetrics(size: CGSize(width: 780, height: 460))
}

extension EnvironmentValues {
    var panelMetrics: PanelMetrics {
        get { self[PanelMetricsKey.self] }
        set { self[PanelMetricsKey.self] = newValue }
    }
}

private func trackColor(_ track: Int) -> Color { track == 0 ? C.green : C.track(track) }

// MARK: - Panel

struct LfoPanelView: View {
    @ObservedObject var model: LfoPanelModel

    /// The size the panel asks hosts for.
    static let preferredSize = CGSize(width: 780, height: 460)

    var body: some View {
        GeometryReader { geo in
            let m = PanelMetrics(size: geo.size)
            VStack(spacing: m.gap) {
                PanelHeader(model: model)
                    .frame(height: m.headerH)
                LiveWaveform(model: model)
                    .frame(height: m.waveH)
                HStack(alignment: .top, spacing: m.gap) {
                    SlotList(model: model)
                        .frame(width: m.listW)
                    SlotEditor(model: model)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .frame(maxHeight: .infinity, alignment: .top)
                PanelFooter(model: model)
                    .frame(height: m.footerH)
            }
            .padding(m.pad)
            .frame(width: geo.size.width, height: geo.size.height)
            .background(C.bg)
            .foregroundStyle(C.text)
            .environment(\.panelMetrics, m)
        }
        .environment(\.colorScheme, .dark)
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }
}

// MARK: Header: device and clock

private struct PanelHeader: View {
    @ObservedObject var model: LfoPanelModel
    @Environment(\.panelMetrics) private var m

    var body: some View {
        // No title: the host names the plug-in on its own window (Logic: at the bottom).
        HStack(spacing: m.gap * 1.5) {
            Labeled("device") {
                MenuField(options: LfoParamNames.devices, selection: model.index(LfoParamAddress.device)) {
                    model.choose(LfoParamAddress.device, $0)
                }
            }
            Labeled("lfo clock") {
                MenuField(options: LfoPanelModel.clockChoices, selection: model.clockChoice) {
                    model.chooseClock($0)
                }
            }
            switch model.clockChoice {
            case 1:
                // The ratios without "follow project", which is the first choice above.
                MenuField(options: LfoClockSettings.ratios.prefix(LfoClockSettings.projectIndex).map(\.label),
                          selection: model.index(LfoParamAddress.clockRatio)) {
                    model.choose(LfoParamAddress.clockRatio, $0)
                }
            case 2:
                FixedBpmField(model: model)
            default:
                EmptyView()
            }
            Spacer(minLength: m.gap)
            LiveBpm(model: model)
        }
    }
}

/// The fixed tempo, as a number box between − and + buttons. A slider made a whole bpm hard to
/// hit (20-440 in under 100 pt is over 4 bpm a point) and took no keys. Here:
/// - drag the box up or right to raise it, about 1 bpm for every 3 pt;
/// - click it to type a tempo (return, tab or clicking away sets it, escape cancels); while typing,
///   up and down arrows step by 1, or by 10 with shift;
/// - − and + step by 1 and repeat while held.
/// A drag is one touch…release, and every other change is a discrete touch-value-release, so a
/// host in Touch or Latch mode records each of them.
private struct FixedBpmField: View {
    @ObservedObject var model: LfoPanelModel
    @Environment(\.panelMetrics) private var m
    @State private var dragStart: Float?
    @State private var editing = false
    @State private var text = ""
    @FocusState private var focused: Bool

    private let a = LfoParamAddress.fixedBpm
    private static let pointsPerBpm: CGFloat = 3
    private var bpm: Float { model.values[Int(a)].rounded() }

    var body: some View {
        HStack(spacing: m.gap * 0.5) {
            stepButton("minus", by: -1)
            box
            stepButton("plus", by: 1)
        }
    }

    @ViewBuilder private var box: some View {
        Group {
            if editing {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.center)
                    .focused($focused)
                    .onSubmit(commit)
                    .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                        let step: Float = press.modifiers.contains(.shift) ? 10 : 1
                        let base = Float(text.trimmingCharacters(in: .whitespaces)) ?? bpm
                        let v = Self.clamp(base.rounded() + (press.key == .upArrow ? step : -step))
                        text = String(Int(v))
                        model.choose(a, Int(v))
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        editing = false
                        return .handled
                    }
                    // Tab and shift-tab set the typed value and leave the box, as in any Mac
                    // form. Without this, focus had nowhere to go and stayed in the field.
                    // ("\u{19}" is the back-tab character shift-tab can arrive as.)
                    .onKeyPress(keys: [.tab, KeyEquivalent("\u{19}")]) { _ in
                        commit()
                        return .handled
                    }
                    .onChange(of: focused) { _, isFocused in
                        if !isFocused { commit() }
                    }
                    .onAppear { Task { focused = true } }
            } else {
                Text(String(Int(bpm)))
                    .contentShape(Rectangle())
                    .gesture(drag)
                    .onTapGesture {
                        text = String(Int(bpm))
                        editing = true
                    }
            }
        }
        .font(.system(size: m.font, design: .monospaced))
        .foregroundStyle(dragStart != nil || editing ? C.green : C.text)
        .frame(width: m.font * 2.6, height: m.fieldH)
        .background(C.bg3)
        .clipShape(RoundedRectangle(cornerRadius: m.corner))
        .overlay(RoundedRectangle(cornerRadius: m.corner)
            .stroke(dragStart != nil || editing ? C.green.opacity(0.6) : C.dim, lineWidth: 1))
        .help("drag up or down, or click to type")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("fixed bpm")
        .accessibilityValue("\(Int(bpm)) bpm")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: nudge(1)
            case .decrement: nudge(-1)
            @unknown default: break
            }
        }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { g in
                let start = dragStart ?? bpm
                if dragStart == nil {
                    dragStart = start
                    model.set(a, start, .touch)
                }
                let steps = ((g.translation.width - g.translation.height) / Self.pointsPerBpm).rounded()
                let v = Self.clamp(start + Float(steps))
                if v != bpm { model.set(a, v) }
            }
            .onEnded { _ in
                model.set(a, bpm, .release)
                dragStart = nil
            }
    }

    private func stepButton(_ symbol: String, by delta: Float) -> some View {
        Button { nudge(delta) } label: {
            Image(systemName: symbol)
                .font(.system(size: m.small * 0.8, weight: .semibold))
                .foregroundStyle(C.text)
                .frame(width: m.fieldH, height: m.fieldH)
                .background(C.bg3)
                .clipShape(RoundedRectangle(cornerRadius: m.corner))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(delta > 0 ? "faster" : "slower")
    }

    private func nudge(_ delta: Float) {
        // While the box is being typed in, it shows `text`, not the model, and the buttons do
        // not take focus from it: step from what is typed and show the result there too.
        let base = editing ? (Float(text.trimmingCharacters(in: .whitespaces)) ?? bpm) : bpm
        let v = Self.clamp(base.rounded() + delta)
        if editing { text = String(Int(v)) }
        model.choose(a, Int(v))
    }

    private func commit() {
        guard editing else { return }
        editing = false
        if let typed = Float(text.trimmingCharacters(in: .whitespaces)) {
            model.choose(a, Int(Self.clamp(typed.rounded())))
        }
    }

    private static func clamp(_ v: Float) -> Float {
        Float(min(max(Double(v), TempoLimits.min), TempoLimits.max))
    }
}

/// The LFO clock's tempo as the engine last computed it: host tempo × ratio, or the fixed bpm.
private struct LiveBpm: View {
    @ObservedObject var model: LfoPanelModel
    @Environment(\.panelMetrics) private var m

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let snap = model.source?.snapshot()
            // Following the project: its own tempo and time signature, as Logic shows them.
            // Otherwise the LFO clock's tempo, which is what the ratio or fixed bpm sets.
            let text: String = {
                guard let snap else { return "— bpm" }
                if model.followsProject {
                    return snap.hostTempo > 0 ? String(format: "%.2f bpm  %@", snap.hostTempo, snap.meter) : "— bpm"
                }
                return String(format: "%.2f bpm", snap.lfoBpm)
            }()
            Text(text)
                .font(.system(size: m.font, design: .monospaced))
                .foregroundStyle(snap?.running == true ? C.green : C.dim)
                .fixedSize()
        }
    }
}

// MARK: Waveform

/// Every enabled LFO over about 8 LFO-clock beats, in whole host bars, drawn as the values it
/// sends (0-99 bottom to top), with the playhead and each LFO's last sent value. The grid is the
/// host's time signature: a line per beat of the meter, stronger at each bar. The window steps
/// a whole window at a time.
private struct LiveWaveform: View {
    @ObservedObject var model: LfoPanelModel
    @Environment(\.panelMetrics) private var m

    /// A curve's number on a patch of background, so the line it sits on does not hide it.
    /// `p` is its bottom-left corner; with no room above, it drops `clearance` below instead.
    private func tag(_ ctx: inout GraphicsContext, _ text: Text, at point: CGPoint, clearance: CGFloat) {
        let t = ctx.resolve(text)
        let sz = t.measure(in: CGSize(width: 1_000, height: 1_000))
        var p = point
        if p.y - sz.height < 0 { p.y += clearance + sz.height }
        let box = CGRect(x: p.x, y: p.y - sz.height, width: sz.width, height: sz.height)
            .insetBy(dx: -m.innerPad * 0.6, dy: 0)
        ctx.fill(Path(roundedRect: box, cornerRadius: m.corner), with: .color(C.bg2.opacity(0.85)))
        ctx.draw(t, in: CGRect(origin: CGPoint(x: p.x, y: p.y - sz.height), size: sz))
    }

    private func label(_ i: Int, _ s: LfoSlotSummary) -> Text {
        Text("\(i + 1)")
            .font(.system(size: m.small, weight: .semibold, design: .monospaced))
            .foregroundColor(trackColor(s.track))
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
            let snap = model.source?.snapshot()
                ?? LfoDisplaySnapshot(lfoBeat: 0, lfoBpm: 0, running: false, levels: [])
            let slots = (0..<LfoKernel.capacity).map { model.slot($0) }
            let selected = model.selected
            // Not following the host (fixed bpm): plain 4-beat groups.
            let bar = snap.barBeats > 0 ? snap.barBeats : 4
            let step = snap.meterBeat > 0 ? snap.meterBeat : 1
            let window = max(1, (8 / bar).rounded()) * bar
            Canvas { ctx, size in
                let inset = m.waveInset
                func y(_ fraction: Double) -> CGFloat {   // 0…1 of the range → canvas y
                    CGFloat(inset + (1 - min(max(fraction, 0), 1)) * (1 - 2 * inset)) * size.height
                }
                // Grid: each beat of the meter faint, each bar whiter (still dimmer than the playhead).
                let perBar = max(1, Int((bar / step).rounded()))
                let lines = Int((window / step).rounded())
                for k in 0...lines where lines <= 64 || k % perBar == 0 {
                    let x = size.width * CGFloat(Double(k) * step / window)
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height))
                    ctx.stroke(p, with: .color(k % perBar == 0 ? C.white.opacity(0.4) : C.groove), lineWidth: 1)
                }
                var mid = Path()
                mid.move(to: CGPoint(x: 0, y: y(0.5))); mid.addLine(to: CGPoint(x: size.width, y: y(0.5)))
                ctx.stroke(mid, with: .color(C.groove), lineWidth: 1)

                let start = snap.running ? (snap.lfoBeat / window).rounded(.down) * window : 0
                // The selected slot last, so it is on top.
                let order = (0..<slots.count).filter { $0 != selected } + [selected]
                for i in order where slots[i].on {
                    let s = slots[i]
                    let pts = lfoCurvePoints(
                        wave: s.wave, cycleBeats: s.cycleBeats(lfoBpm: snap.lfoBpm), inverted: s.inverted,
                        size: size, startBeat: start, windowBeats: window,
                        map: { v in Double(y((Double(s.center) + v * Double(s.depth)) / 99)) / Double(size.height) })
                    var path = Path()
                    path.addLines(pts)
                    let width = i == selected ? m.waveStrokeSelected : m.waveStroke
                    // One-shots are dashed: they run once when triggered, not continuously.
                    let dash: [CGFloat] = s.loop ? [] : [width * 3, width * 2]
                    ctx.stroke(path, with: .color(trackColor(s.track)),
                               style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: dash))
                    // Stopped: number each curve at its start (running, the numbers go by the dots).
                    if !snap.running, let first = pts.first {
                        tag(&ctx, label(i, s), at: CGPoint(x: m.innerPad, y: first.y - m.innerPad), clearance: m.innerPad * 2)
                    }
                }

                guard snap.running else { return }
                let x = size.width * CGFloat((snap.lfoBeat - start) / window)
                var head = Path()
                head.move(to: CGPoint(x: x, y: 0)); head.addLine(to: CGPoint(x: x, y: size.height))
                ctx.stroke(head, with: .color(C.white.opacity(0.8)), lineWidth: 1)
                let r = m.dot / 2
                var tags: [(i: Int, y: CGFloat)] = []
                for i in order where slots[i].on && i < snap.levels.count && snap.levels[i] >= 0 {
                    let c = CGPoint(x: x, y: y(snap.levels[i]))
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                             with: .color(trackColor(slots[i].track)))
                    tags.append((i, c.y))
                }
                // Several LFOs often share a track (and so a colour): number them beside their dots,
                // in a column pushed apart so no number covers another.
                let resolved = tags.map { (y: $0.y, text: ctx.resolve(label($0.i, slots[$0.i]))) }
                    .sorted { $0.y < $1.y }
                guard let lineH = resolved.first?.text.measure(in: size).height else { return }
                var ys = resolved.map { $0.y }
                for k in ys.indices.dropFirst() { ys[k] = max(ys[k], ys[k - 1] + lineH) }
                let overflow = (ys.last ?? 0) + lineH / 2 - size.height
                if overflow > 0 { ys = ys.map { $0 - overflow } }
                for (k, t) in resolved.enumerated() {
                    let sz = t.text.measure(in: size)
                    let origin = CGPoint(x: x + r * 1.8, y: ys[k] - sz.height / 2)
                    let box = CGRect(origin: origin, size: sz).insetBy(dx: -m.innerPad * 0.6, dy: 0)
                    ctx.fill(Path(roundedRect: box, cornerRadius: m.corner), with: .color(C.bg2.opacity(0.85)))
                    ctx.draw(t.text, in: CGRect(origin: origin, size: sz))
                }
            }
        }
        .background(C.bg2)
        .clipShape(RoundedRectangle(cornerRadius: m.corner))
    }
}

// MARK: Slot list

private struct SlotList: View {
    @ObservedObject var model: LfoPanelModel
    @Environment(\.panelMetrics) private var m

    var body: some View {
        VStack(spacing: m.gap * 0.5) {
            ForEach(0..<LfoKernel.capacity, id: \.self) { i in
                SlotRow(model: model, index: i)
                    .frame(maxHeight: .infinity)
            }
        }
    }
}

private struct SlotRow: View {
    @ObservedObject var model: LfoPanelModel
    let index: Int
    @Environment(\.panelMetrics) private var m

    var body: some View {
        let s = model.slot(index)
        let selected = model.selected == index
        HStack(spacing: m.gap) {
            // The dot is the on/off switch, in the track's colour.
            Button {
                model.choose(LfoParamAddress.slot(index, LfoPanelModel.F.on), s.on ? 0 : 1)
            } label: {
                Circle()
                    .strokeBorder(trackColor(s.track), lineWidth: 1)
                    .background(Circle().fill(s.on ? trackColor(s.track) : Color.clear))
                    .frame(width: m.dot, height: m.dot)
                    .padding(m.innerPad)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("lfo \(index + 1) \(s.on ? "on" : "off")")
            Text("\(index + 1)")
                .font(.system(size: m.small, design: .monospaced))
                .foregroundStyle(C.dim)
            LfoChipText.make(track: s.track, inverted: s.inverted, param: model.paramShort(s), wave: s.wave,
                             rate: model.rateLabel(s.rateIndex, wave: s.wave, short: true),
                             center: s.center, depth: s.depth, loop: s.loop)
                .font(.system(size: m.font, design: .monospaced))
                .foregroundStyle(s.on ? C.white : C.dim)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, m.innerPad)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(selected ? C.bg3 : C.bg2)
        .overlay(RoundedRectangle(cornerRadius: m.corner)
            .stroke(selected ? C.green.opacity(0.7) : Color.clear, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: m.corner))
        .contentShape(Rectangle())
        .onTapGesture { model.selected = index }
    }
}

// MARK: Slot editor

private struct SlotEditor: View {
    @ObservedObject var model: LfoPanelModel
    @Environment(\.panelMetrics) private var m
    typealias F = LfoPanelModel.F

    var body: some View {
        let s = model.slot(model.selected)
        VStack(alignment: .leading, spacing: m.gap * 0.8) {
            HStack(spacing: m.gap) {
                // As wide as "off" either way, so the title does not move when it toggles.
                ToggleChip(title: s.on ? "on" : "off", isOn: s.on, template: "off") {
                    model.choose(model.slotAddress(F.on), s.on ? 0 : 1)
                }
                Text("lfo \(model.selected + 1)")
                    .font(.system(size: m.title, weight: .semibold))
                    .foregroundStyle(trackColor(s.track))
                Spacer()
            }
            // Two columns of label + control, then spare width; sliders and the track buttons span all.
            Grid(alignment: .leading, horizontalSpacing: m.gap, verticalSpacing: m.gap * 0.8) {
                GridRow {
                    label("track")
                    HStack(spacing: m.gap * 0.5) {
                        ForEach(0...model.profile.trackCount, id: \.self) { t in
                            // As in the app: click the track again to invert, once more to undo.
                            TrackButton(track: t, selected: s.track == t, inverted: s.track == t && s.inverted) {
                                if s.track == t {
                                    model.choose(model.slotAddress(F.invert), s.inverted ? 0 : 1)
                                } else {
                                    model.choose(model.slotAddress(F.track), t)
                                    if s.inverted { model.choose(model.slotAddress(F.invert), 0) }
                                }
                            }
                        }
                    }
                    .gridCellColumns(4)
                }
                GridRow {
                    label("param")
                    MenuField(options: LfoParamNames.params(device: model.device), selection: s.param) {
                        model.choose(model.slotAddress(F.param(forDevice: model.device)), $0)
                    }
                    label("wave")
                    MenuField(options: LfoParamNames.waves, selection: LfoWave.allCases.firstIndex(of: s.wave) ?? 0) {
                        model.choose(model.slotAddress(F.wave), $0)
                    }
                }
                GridRow {
                    label("rate")
                    let rates = (1...25).map { model.rateLabel($0, wave: s.wave, short: false) }
                    HStack(spacing: m.gap) {
                        // Following the project each option says what it means, and the menu
                        // keeps the width of its widest option, so the mode column stays put.
                        MenuField(options: rates, selection: s.rateIndex - 1,
                                  template: model.followsProject ? rates.max { $0.count < $1.count } : nil) {
                            model.choose(model.slotAddress(F.rate), $0)
                        }
                        if !model.followsProject {
                            // A fixed width, so the mode column does not move as the rate changes.
                            // Polled: the host's bar length can change without any parameter moving.
                            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                                Text(s.rateMeaning(barBeats: model.source?.snapshot().barBeats ?? 0))
                                    .font(.system(size: m.small, design: .monospaced))
                                    .foregroundStyle(C.dim)
                                    .lineLimit(1)
                            }
                            .frame(width: m.meaningW, alignment: .leading)
                        }
                    }
                    label("mode")
                    MenuField(options: LfoParamNames.modes, selection: s.mode) {
                        model.choose(model.slotAddress(F.mode), $0)
                    }
                    // Takes the spare width, so wave and mode sit just right of their neighbours.
                    Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                }
                GridRow {
                    label("center")
                    ValueSlider(model: model, address: model.slotAddress(F.center)).gridCellColumns(4)
                }
                GridRow {
                    label("depth")
                    ValueSlider(model: model, address: model.slotAddress(F.depth)).gridCellColumns(4)
                }
            }
        }
        .padding(m.innerPad * 2)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(C.bg2)
        .clipShape(RoundedRectangle(cornerRadius: m.corner))
    }

    private func label(_ title: String) -> some View {
        Text(title)
            .font(.system(size: m.small))
            .foregroundStyle(C.dim)
            .gridColumnAlignment(.trailing)
    }
}

// MARK: Footer: what happens when the host stops, and the host status

private struct PanelFooter: View {
    @ObservedObject var model: LfoPanelModel
    @Environment(\.panelMetrics) private var m

    var body: some View {
        HStack(spacing: m.gap * 1.5) {
            Labeled("when stopped") {
                MenuField(options: LfoParamNames.whenStopped, selection: model.index(LfoParamAddress.whenStopped)) {
                    model.choose(LfoParamAddress.whenStopped, $0)
                }
            }
            Labeled("on stop") {
                MenuField(options: LfoParamNames.onStop, selection: model.index(LfoParamAddress.onStop)) {
                    model.choose(LfoParamAddress.onStop, $0)
                }
            }
            Spacer(minLength: m.gap)
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                // The alert used to sit on the waveform, where the curves hid it.
                let st = model.source?.panelStatus ?? LfoPanelStatus(alert: nil, detail: "starting…")
                let alert = st.alert.map { Text($0).foregroundColor(C.yellow) } ?? Text("")
                let joiner = Text(st.alert != nil && !st.detail.isEmpty ? " · " : "")
                (alert + joiner.foregroundColor(C.dim) + Text(st.detail).foregroundColor(C.dim))
                    .font(.system(size: m.small, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }
}

// MARK: - Controls

private struct Labeled<Content: View>: View {
    let title: String
    let content: Content
    @Environment(\.panelMetrics) private var m

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        HStack(spacing: m.gap * 0.5) {
            Text(title)
                .font(.system(size: m.small))
                .foregroundStyle(C.dim)
                .fixedSize()
            content
        }
    }
}

/// A pop-up menu that looks like the rest of the panel, with a check on the current choice.
private struct MenuField: View {
    let options: [String]
    let selection: Int
    /// When set, the field is as wide as this text, whatever is selected (monospaced).
    var template: String? = nil
    let onPick: (Int) -> Void
    @Environment(\.panelMetrics) private var m

    var body: some View {
        Menu {
            ForEach(options.indices, id: \.self) { i in
                Button {
                    onPick(i)
                } label: {
                    if i == selection { Label(options[i], systemImage: "checkmark") } else { Text(options[i]) }
                }
            }
        } label: {
            HStack(spacing: m.gap * 0.6) {
                ZStack(alignment: .leading) {
                    if let template { Text(template).lineLimit(1).hidden() }
                    Text(options.indices.contains(selection) ? options[selection] : "—")
                        .lineLimit(1)
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: m.small * 0.7))
                    .foregroundStyle(C.dim)
            }
            .font(.system(size: m.font, design: .monospaced))
            .foregroundStyle(C.text)
            .padding(.horizontal, m.gap)
            .frame(height: m.fieldH)
            .background(C.bg3)
            .clipShape(RoundedRectangle(cornerRadius: m.corner))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

private struct ToggleChip: View {
    let title: String
    let isOn: Bool
    /// When set, the chip is as wide as this text, whatever its title.
    var template: String? = nil
    let action: () -> Void
    @Environment(\.panelMetrics) private var m

    var body: some View {
        Button(action: action) {
            ZStack {
                if let template { Text(template).hidden() }
                Text(title)
            }
                .font(.system(size: m.font, design: .monospaced))
                .foregroundStyle(isOn ? C.bg : C.text)
                .padding(.horizontal, m.gap * 1.2)
                .frame(height: m.fieldH)
                .background(isOn ? C.green : C.bg3)
                .clipShape(RoundedRectangle(cornerRadius: m.corner))
                .contentShape(Rectangle())
        }
        .buttonStyle(ImmediateButtonStyle())
    }
}

/// Square, as tall as the menus. Inverted, its label turns upside down (as in the app).
private struct TrackButton: View {
    let track: Int
    let selected: Bool
    let inverted: Bool
    let action: () -> Void
    @Environment(\.panelMetrics) private var m

    var body: some View {
        Button(action: action) {
            Text(track == 0 ? "m" : "\(track)")
                .font(.system(size: m.font * 1.1, weight: .bold, design: .monospaced))
                .rotationEffect(inverted ? .degrees(180) : .zero)
                .foregroundStyle(selected ? C.bg : trackColor(track))
                .frame(width: m.fieldH, height: m.fieldH)
                .background(selected ? trackColor(track) : C.bg3)
                .clipShape(RoundedRectangle(cornerRadius: m.corner))
                .contentShape(Rectangle())
        }
        .buttonStyle(ImmediateButtonStyle())
        .accessibilityLabel(track == 0 ? "master" : "track \(track)")
        .accessibilityValue(selected ? (inverted ? "inverted" : "on") : "off")
    }
}

/// 0-99, with touch and release around a drag so a host can record it as automation.
private struct ValueSlider: View {
    @ObservedObject var model: LfoPanelModel
    let address: UInt64
    @Environment(\.panelMetrics) private var m

    var body: some View {
        let i = Int(address)
        HStack(spacing: m.gap) {
            Slider(value: Binding(get: { Double(model.values[i]) },
                                  set: { model.set(address, Float($0.rounded())) }),
                   in: 0...99,
                   onEditingChanged: { model.set(address, model.values[i], $0 ? .touch : .release) })
                .controlSize(.small)
                .tint(C.green)
            Text("\(Int(model.values[i].rounded()))")
                .font(.system(size: m.font, design: .monospaced))
                .frame(width: m.valueW, alignment: .trailing)
        }
    }
}
