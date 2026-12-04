import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#endif

// The plug-in's own panel (plan phase 5). Everything it shows is read from the parameter values
// and the engine's display snapshot; everything it changes goes through the parameter tree, so
// the host sees each edit (automation in Touch/Latch, undo, the Controls view stays in step).
//
// Shared by the Audio Unit extensions (iOS and macOS) and the Mac app's preview window.

// MARK: - Source

/// A control's gesture, so a host can record it as automation: a drag is `touch` … `value`s … `release`, and a
/// menu pick or a step is all three at once. The same in every host (each plug-in turns it into its own API's).
enum LfoGesture { case touch, value, release }

/// Where the panel reads and writes: the Audio Unit (Logic), the VST3 (Ableton Live), or a stand-alone engine in
/// the Mac app's preview. Everything the panel shows is drawn here from these, so the plug-ins look and behave the
/// same; a source only answers questions. Called on the main thread only.
protocol LfoPanelSource: AnyObject {
    func value(_ address: UInt64) -> Float
    func set(_ address: UInt64, _ value: Float, _ gesture: LfoGesture)
    func snapshot() -> LfoDisplaySnapshot
    /// False when the host gives no transport (it never "plays": only free-run moves the LFOs).
    var hostHasTransport: Bool { get }
    /// Whether the plug-in sends to the device's MIDI port itself (then the footer has a port menu), or its host
    /// routes the MIDI (the iPad plug-in).
    var sendsMidiDirectly: Bool { get }
    /// The MIDI port chosen in the panel: "" = each device's own port, found by its name ("auto").
    var midiPortChoice: String { get set }
    /// Every MIDI port there is right now (the panel asks at most once a second).
    func midiPortNames() -> [String]
    /// What is wrong with where the MIDI goes, for the footer; nil when nothing is.
    var midiProblem: String? { get }
    /// Applies factory preset `index` (`LfoFactoryPresets`).
    func applyPreset(_ index: Int)
    /// The steps the panel's "?" shows: how to set the plug-in up in its host.
    var setupGuide: LfoSetupGuide { get }
}

extension LfoPanelSource {
    /// Every value of the preset, as edits the host hears about (a host may also have its own preset menu).
    func applyPreset(_ index: Int) {
        for (address, value) in LfoFactoryPresets.values(index).sorted(by: { $0.key < $1.key }) {
            set(address, value, .value)
        }
    }

    var setupGuide: LfoSetupGuide { .logic }

    /// The footer's status: why nothing is moving (if it is not), and anything wrong with the MIDI out.
    var panelStatus: LfoPanelStatus {
        var alert: String?
        // No "stopped": the tempo readout already turns grey. Only a host with no transport gets a hint, since its LFOs
        // never move until "when stopped" free-runs them.
        if !hostHasTransport && !snapshot().running {
            alert = "no transport: set when stopped to free-run"
        }
        return LfoPanelStatus(alert: alert, detail: midiProblem ?? "")
    }
}

/// One of the panel's menus that the model builds (device, midi port): drawn like the panel's own menus.
struct LfoPanelMenu: Equatable {
    var options: [String]
    var selection: Int
    /// The field's width in characters. A longer option is cut in the field and whole in the menu.
    var width: Int
}

/// How to set the plug-in up in a host: the panel's "?" overlay, and (Logic) the Mac app's setup window.
/// Markdown: the bold is what to look for on screen. No full stops: each step is a short instruction.
struct LfoSetupGuide {
    let host: String
    let steps: [String]
    /// Under the steps: the one thing people miss.
    let note: String

    // Checked against Logic Pro 13 on 2026-11-27: Apple's guide ("Use MIDI plug-ins", "External Instrument") for the
    // slot names and menu paths, and a real session for the rest (the restart, the Stereo submenu, Controls in the View
    // menu). The traps: an external MIDI track has no MIDI FX slot, and the white box at the top of a strip is the
    // patch Setting menu, not the instrument slot. The instrument is needed even though it sends nothing: with the
    // slot empty, Logic does not run the plug-in at all (measured 2026-12-04).
    static let logic = LfoSetupGuide(host: "logic pro", steps: [
        "connect your device via **usb-c**: op-1 field, tx-6 or tp-7",
        "first time: **quit and reopen logic pro** to load the plug-in",
        "create a **software instrument** track",
        "show its channel strip: press **i** for the inspector or **x** for the mixer",
        "click the **instrument** slot and choose **utility → external instrument → stereo**",
        "in the external instrument window, set **midi destination** to **none**: the plug-in sends to your device itself (set **audio input** to hear the device in logic)",
        "on the channel strip, click the **midi fx** slot and choose **audio units → andrew\u{00A0}ralon → op1\u{00A0}lfo\u{00A0}hero**",   // names never split
        "the plug-in finds your device: **device** and **midi port** read **auto (op1)** (or tx6, tp7)",
        "edit lfos in the plug-in and press **play** to send to your device",
    ], note: "the **external instrument** must stay on the track even though it sends nothing: without an instrument, logic does not run the plug-in")
}

extension LfoSetupGuide {
    // Logic Pro for iPad, from Apple's guide ("Add, replace, reorder and remove plug-ins", "External Instrument"),
    // 2026-12-04; not yet checked on the iPad itself (B2 in notes/PLANS.md). The iPad plug-in sends through its host
    // (`LfoMidiOut.sendsDirectly` is false on iOS), so here the External Instrument is what reaches the device: its MIDI
    // destination is the device, not none as on the Mac.
    static let logicIPad = LfoSetupGuide(host: "logic pro for ipad", steps: [
        "connect your device via **usb-c**: op-1 field, tx-6 or tp-7",
        "add a **midi** track (a software instrument track), then tap the **plug-ins** button in the middle of the bar at the bottom",
        "touch and hold the instrument's name, tap **replace**, then choose **utility → external instrument** (no instrument yet: tap **add instrument**)",
        "tap **external instrument** to open it, and set **midi destination** to your device (**op-1**, **tx-6** or **tp-7**)",
        "tap **add midi fx** and choose **op1\u{00A0}lfo\u{00A0}hero** under **audio units**",   // the name never splits
        "tap **op1\u{00A0}lfo\u{00A0}hero** to open it; pick your device in its **device** menu (or leave it on **auto**)",
        "press **play** to send to your device (or set **when stopped** to **free-run**)",
    ], note: "the **external instrument** carries the plug-in's midi to your device: set its **midi destination** to the device, and keep it on the track")
}

struct LfoPanelStatus: Equatable {
    /// Shown first and brighter (a host with no transport). nil otherwise.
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
    /// The setup steps over the panel ("?").
    @Published var showSetup = false
    /// The MIDI ports, read from the source at most once a second, and the chosen one.
    @Published private(set) var ports: [String] = []
    @Published private(set) var portChoice = ""
    private var portsRead = Date.distantPast
    /// Redraws the live parts (waveform, tempo, status) 30 times a second.
    let ticker = PanelTicker()
    private var timer: Timer?

    typealias F = LfoParamAddress.Slot

    init() {
        values = (0..<LfoParamAddress.count).map { LfoParamDefaults.value(UInt64($0)) }
    }

    func start() {
        guard timer == nil else { return }
        refresh()
        // In the common run-loop modes, so it keeps polling while a menu is open or a slider is
        // dragged (the run loop is then in its tracking mode, where a default timer waits).
        let t = Timer(timeInterval: 1.0 / 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        ticker.start()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        ticker.stop()
    }

    func refresh() {
        guard let source else { return }
        var next = values
        for a in next.indices { next[a] = source.value(UInt64(a)) }
        if next != values { values = next }
        guard source.sendsMidiDirectly else { return }
        if Date().timeIntervalSince(portsRead) >= 1 {
            portsRead = Date()
            let names = source.midiPortNames()
            if names != ports { ports = names }
        }
        let chosen = source.midiPortChoice
        if chosen != portChoice { portChoice = chosen }
    }

    // MARK: Reading

    func index(_ address: UInt64) -> Int { Int(values[Int(address)].rounded()) }
    func flag(_ address: UInt64) -> Bool { values[Int(address)] >= 0.5 }

    /// The device in use: the device menu's choice, or under "auto" the connected one. Its LFOs are the ones shown.
    var device: Int { min(max(index(LfoParamAddress.activeDevice), 0), LfoParamAddress.deviceCount - 1) }
    /// Bit d: device d is connected (its MIDI port is there).
    var foundDevices: UInt32 { UInt32(max(0, values[Int(LfoParamAddress.foundDevices)])) }
    var deviceIsAuto: Bool { index(LfoParamAddress.device) == LfoParamAddress.autoChoice }

    /// "auto (tp7)" once a device is seen (the one auto drives, or would drive), else "auto".
    private var autoLabel: String {
        let found = foundDevices
        guard found != 0 else { return "auto" }
        let d = deviceIsAuto ? device
            : LfoParamAddress.resolveDevice(choice: LfoParamAddress.autoChoice, found: found, current: device)
        return "auto (\(LfoParamNames.devices[d]))"
    }

    /// The header's device menu: "auto" first, then the devices. The parameter keeps "auto" last
    /// (`LfoParamAddress.autoChoice`), so each device's value keeps its meaning.
    var deviceMenu: LfoPanelMenu {
        let choice = index(LfoParamAddress.device)
        return LfoPanelMenu(options: [autoLabel] + LfoParamNames.devices,
                            selection: choice == LfoParamAddress.autoChoice ? 0 : choice + 1, width: 10)
    }

    func chooseDevice(_ menuIndex: Int) {
        choose(LfoParamAddress.device, menuIndex == 0 ? LfoParamAddress.autoChoice : menuIndex - 1)
    }

    /// The footer's port menu: "auto" (each device's own port, by name), then every port. A chosen port that is
    /// not there right now stays listed, so the menu still says what was chosen.
    var portMenu: LfoPanelMenu {
        let found = foundDevices & (UInt32(1) << UInt32(device)) != 0
        var options = [found && portChoice.isEmpty ? "auto (\(LfoParamNames.devices[device]))" : "auto"] + ports
        var selection = 0
        if !portChoice.isEmpty {
            if let i = ports.firstIndex(of: portChoice) { selection = i + 1 }
            else { options.append(portChoice); selection = options.count - 1 }
        }
        return LfoPanelMenu(options: options, selection: selection, width: 16)
    }

    func choosePort(_ menuIndex: Int) {
        let menu = portMenu
        guard menu.options.indices.contains(menuIndex) else { return }
        let name = menuIndex == 0 ? "" : menu.options[menuIndex]
        source?.midiPortChoice = name
        portChoice = name
    }

    func applyPreset(_ index: Int) { source?.applyPreset(index) }

    /// The lfo clock parameter (`LfoClockSettings.Choice`): project, fixed or multiplier.
    static let project = LfoClockSettings.Choice.project.rawValue
    static let fixed = LfoClockSettings.Choice.fixed.rawValue
    static let multiplier = LfoClockSettings.Choice.multiplier.rawValue
    var clockChoice: Int { min(max(index(LfoParamAddress.clockMode), 0), LfoParamNames.clockModes.count - 1) }

    /// The default: rates are bars of the host's time signature, no ratio to think about.
    var followsProject: Bool { clockChoice == Self.project }

    /// A free rate's cycle length: "850 ms", "2.31 s".
    nonisolated static func secondsLabel(_ rateIndex: Int, wave: LfoWave) -> String? {
        guard let secs = FREE_RATE_SECONDS[rateIndex] else { return nil }
        let s = secs * wave.cycleMultiplier
        return s < 1 ? String(format: "%.0f ms", s * 1000) : String(format: "%.2f s", s)
    }

    var profile: DeviceProfile { LfoParamTable.devices[device] }

    func slot(_ s: Int) -> LfoSlotSummary {
        let a = { LfoParamAddress.slot(s, $0, device: self.device) }   // the selected device's own LFOs
        let waves = LfoWave.allCases
        let param = index(a(F.param))
        // A master-only parameter drives the master whatever the track says (`LfoOutput.compile`): show that.
        let masterOnly = LfoParamTable.params[device].indices.contains(param) && LfoParamTable.params[device][param].isMasterOnly
        return LfoSlotSummary(
            on: flag(a(F.on)),
            track: masterOnly ? 0 : index(a(F.track)),
            param: param,
            wave: waves[min(max(index(a(F.wave)), 0), waves.count - 1)],
            rateIndex: min(max(index(a(F.rate)) + 1, 1), 25),
            center: index(a(F.center)),
            depth: index(a(F.depth)),
            inverted: flag(a(F.invert)),
            mode: index(a(F.mode)))
    }

    func paramShort(_ s: LfoSlotSummary) -> String {
        let params = LfoParamTable.params[device]
        return params.indices.contains(s.param) ? params[s.param].short : "?"
    }

    // MARK: Writing

    func set(_ address: UInt64, _ value: Float, _ gesture: LfoGesture = .value) {
        values[Int(address)] = value
        source?.set(address, value, gesture)
    }

    /// A discrete choice (menu, button): one touch-value-release, so Touch mode records it.
    func choose(_ address: UInt64, _ value: Int) {
        set(address, Float(value), .touch)
        set(address, Float(value), .value)
        set(address, Float(value), .release)
    }

    func slotAddress(_ field: UInt64) -> UInt64 { LfoParamAddress.slot(selected, field, device: device) }
    /// A slot's address in the selected device's own LFOs.
    func address(slot: Int, _ field: UInt64) -> UInt64 { LfoParamAddress.slot(slot, field, device: device) }

    /// Whether the slot's parameter exists on track `t` (0 = master): a master-only one only on the master, a
    /// track-only one on no master, the TP-7's inputs on 1-3. As the app's track buttons.
    func trackEnabled(_ t: Int, for s: LfoSlotSummary) -> Bool {
        let list = LfoParamTable.params[device]
        return list.indices.contains(s.param) ? list[s.param].isAvailable(onTrack: t) : true
    }

    /// Picks a parameter for the selected slot, and moves the slot to a track it exists on if it is not on one.
    func chooseParam(_ index: Int) {
        let before = slot(selected)
        choose(slotAddress(F.param), index)
        let list = LfoParamTable.params[device]
        guard list.indices.contains(index), !list[index].isAvailable(onTrack: before.track) else { return }
        let spec = list[index]
        let order = spec.isMasterOnly ? [0] : Array(1...max(1, profile.trackCount)) + [0]
        if let t = order.first(where: { spec.isAvailable(onTrack: $0) }) {
            choose(slotAddress(F.track), t)
        }
    }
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

    /// The short, wide layout: the waveform beside the slots instead of above them. For an area much wider than
    /// 780×460, such as Logic Pro for iPad's plug-in area at its default height (about 1194×270), where the stacked
    /// layout's text would shrink to a few points and still not fit.
    let wide: Bool

    /// The scale of text and controls: the panel's height, as if it kept the 780×460 proportions. Stacked, the
    /// tighter of the two dimensions decides, so a window taller than those proportions cannot grow the text past
    /// the columns. Wide, the height decides, as far as the width leaves room for the waveform.
    let u: CGFloat

    init(size: CGSize) {
        self.size = size
        let design = LfoPanelView.preferredSize
        let stacked = min(size.width / design.width, size.height / design.height) * design.height
        let beside = min(size.height * 1.38, size.width * 0.42)
        wide = beside > stacked * 1.15
        u = wide ? beside : stacked
    }

    /// The 780×460 width at this scale: padding, gaps and inner spacing scale with it, so a panel wider than those
    /// proportions keeps the design's vertical proportions too (and fits its height). Wide, the list and the editor
    /// take their widths from it as well, and the waveform takes what is left.
    private var cw: CGFloat { u * LfoPanelView.preferredSize.width / LfoPanelView.preferredSize.height }

    // Tier 1: zones.
    var pad: CGFloat { cw * 0.014 }
    var gap: CGFloat { cw * 0.009 }
    var headerH: CGFloat { wide ? fieldH : h * 0.075 }
    var waveH: CGFloat { h * 0.30 }
    var footerH: CGFloat { wide ? fieldH : h * 0.06 }
    var listW: CGFloat { (wide ? cw : w) * 0.43 }
    /// The slot editor's width in the wide layout (stacked, it takes the rest of the row).
    var editorW: CGFloat { cw * 0.53 }

    // Tier 2: content.
    var title: CGFloat { u * 0.038 }
    var font: CGFloat { u * 0.03 }
    var small: CGFloat { u * 0.025 }
    var corner: CGFloat { u * 0.008 }
    var dot: CGFloat { u * 0.022 }
    /// The height of every boxed control (menus, chips), and the side of a track button.
    var fieldH: CGFloat { font * 1.25 + innerPad * 2 }
    var meaningW: CGFloat { cw * 0.085 }
    /// A number box (fixed bpm, center, depth): three digits.
    var valueBoxW: CGFloat { font * 2.6 }
    var innerPad: CGFloat { cw * 0.006 }
    var waveStroke: CGFloat { u * 0.006 }
    var waveStrokeSelected: CGFloat { u * 0.01 }
    var waveInset: CGFloat { 0.08 }          // fraction of the waveform height kept clear
}

private struct PanelMetricsKey: EnvironmentKey {
    static let defaultValue = PanelMetrics(size: LfoPanelView.preferredSize)
}

extension EnvironmentValues {
    var panelMetrics: PanelMetrics {
        get { self[PanelMetricsKey.self] }
        set { self[PanelMetricsKey.self] = newValue }
    }
}

private func trackColor(_ track: Int) -> Color { track == 0 ? C.green : C.track(track) }

/// Labels ("device", "track"…) and secondary text: lighter than the theme's `dim`, which is hard
/// to read at the panel's small size, and still well below the values' `C.text`.
private let labelColor = Color(hex: "#9a9a9a")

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
                if m.wide {
                    HStack(alignment: .top, spacing: m.gap) {
                        SlotList(model: model)
                            .frame(width: m.listW)
                        SlotEditor(model: model)
                            .frame(width: m.editorW, alignment: .topLeading)
                        LiveWaveform(model: model)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
                } else {
                    LiveWaveform(model: model)
                        .frame(height: m.waveH)
                    HStack(alignment: .top, spacing: m.gap) {
                        SlotList(model: model)
                            .frame(width: m.listW)
                        SlotEditor(model: model)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
                }
                PanelFooter(model: model)
                    .frame(height: m.footerH)
            }
            .padding(m.pad)
            .frame(width: geo.size.width, height: geo.size.height)
            .background(C.bg)
            .overlay { if model.showSetup { SetupOverlay(model: model) } }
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
        // Left to right: device and presets, the lfo clock between two equal spacers (centred while it fits, and
        // pushed aside rather than overlapping when "fixed" widens it), the tempo at the right. When that is too wide
        // (the clock on "fixed", whose own fields already say the tempo), the tempo readout gives way.
        ViewThatFits(in: .horizontal) {
            row(readout: true)
            row(readout: false)
        }
    }

    private func row(readout: Bool) -> some View {
        HStack(spacing: m.gap) {
            Labeled("device") {
                let menu = model.deviceMenu
                MenuField(options: menu.options, selection: menu.selection, width: menu.width) { model.chooseDevice($0) }
            }
            MenuField(options: LfoFactoryPresets.all.map(\.name), selection: -1, title: "presets") {
                model.applyPreset($0)
            }
            Spacer(minLength: m.gap)
            LfoClockGroup(model: model)
            Spacer(minLength: m.gap)
            if readout { LiveBpm(model: model) }
        }
    }
}

/// "?": the setup steps.
private struct SetupButton: View {
    @ObservedObject var model: LfoPanelModel
    @Environment(\.panelMetrics) private var m

    var body: some View {
        Button { model.showSetup.toggle() } label: {
            Text("?")
                .font(.system(size: m.font, weight: .bold, design: .monospaced))
                .foregroundStyle(C.text)
                .frame(width: m.fieldH, height: m.fieldH)
                .background(C.bg3)
                .clipShape(RoundedRectangle(cornerRadius: m.corner))
                .contentShape(Rectangle())
        }
        .buttonStyle(ImmediateButtonStyle())
        .help("how to set up the plug-in")
        .accessibilityLabel("setup help")
    }
}

/// The setup steps over the whole panel; a click (tap) anywhere closes it (nothing in it is interactive).
private struct SetupOverlay: View {
    @ObservedObject var model: LfoPanelModel
    @Environment(\.panelMetrics) private var m

    var body: some View {
        let guide = model.source?.setupGuide ?? .logic
        VStack(alignment: .leading, spacing: m.gap * 0.9) {
            HStack {
                Text("in \(guide.host):").font(.system(size: m.title, weight: .semibold))
                Spacer()
                Text("\(GestureWord.tap) anywhere to close").font(.system(size: m.small)).foregroundStyle(labelColor)
            }
            ForEach(Array(guide.steps.enumerated()), id: \.offset) { i, step in
                // The number hangs in its own column so wrapped lines line up with the text.
                HStack(alignment: .firstTextBaseline, spacing: m.gap * 0.6) {
                    Text("\(i + 1).").monospacedDigit().foregroundStyle(labelColor)
                        .frame(width: m.font * 1.4, alignment: .trailing)
                    Text(LocalizedStringKey(step)).fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(LocalizedStringKey(guide.note))
                .foregroundStyle(C.yellow)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, m.gap * 0.5)
        }
        .font(.system(size: m.font * 0.92))
        .padding(m.pad * 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(C.bg.opacity(0.97))
        .contentShape(Rectangle())
        .onTapGesture { model.showSetup = false }
    }
}

/// The lfo clock menu and what goes with its choice: nothing (project), bpm and signature
/// (fixed), or a ratio (multiplier). Centred on what is shown, so it re-centres as the choice
/// changes.
private struct LfoClockGroup: View {
    @ObservedObject var model: LfoPanelModel
    @Environment(\.panelMetrics) private var m

    var body: some View { group(model.clockChoice) }

    private func group(_ choice: Int) -> some View {
        HStack(spacing: m.gap) {
            Labeled("lfo clock") {
                MenuField(options: LfoParamNames.clockModes, selection: model.clockChoice) {
                    model.choose(LfoParamAddress.clockMode, $0)
                }
            }
            switch choice {
            case LfoPanelModel.fixed:
                Labeled("bpm") { ValueControl(model: model, spec: .fixedBpm, style: .steppers) }
                Labeled("signature") {
                    HStack(spacing: m.gap * 0.4) {
                        ValueControl(model: model, spec: .fixedBeats, style: .box)
                        Text("/").font(.system(size: m.font, design: .monospaced)).foregroundStyle(labelColor)
                        ValueControl(model: model, spec: .fixedUnit, style: .box)
                    }
                }
            case LfoPanelModel.multiplier:
                MenuField(options: LfoClockSettings.ratios.map(\.label),
                          selection: model.index(LfoParamAddress.clockRatio)) {
                    model.choose(LfoParamAddress.clockRatio, $0)
                }
            default:
                EmptyView()
            }
        }
        .fixedSize()
    }
}

/// The LFO clock's tempo and time signature, as it is set: the project's own (as Logic shows
/// them), the fixed ones, or the host's tempo × the ratio with the host's time signature.
/// "120 bpm·4/4", "86.67 bpm·6/8".
private struct LiveBpm: View {
    @ObservedObject var model: LfoPanelModel
    @Environment(\.panelMetrics) private var m

    var body: some View {
        Ticked(ticker: model.ticker) {
            let snap = model.source?.snapshot()
            let text: String = {
                guard let snap else { return "— bpm" }
                let bpm: Double, meter: String
                switch model.clockChoice {
                case LfoPanelModel.project:
                    (bpm, meter) = (snap.hostTempo, snap.meter)
                case LfoPanelModel.fixed:
                    let unit = LfoParamNames.fixedUnits
                    let u = min(max(model.index(LfoParamAddress.fixedUnit), 0), unit.count - 1)
                    (bpm, meter) = (Double(model.values[Int(LfoParamAddress.fixedBpm)]),
                                    "\(model.index(LfoParamAddress.fixedBeats))/\(unit[u])")
                default:
                    (bpm, meter) = (snap.lfoBpm, snap.meter)
                }
                let tempo = bpm > 0 ? "\(Self.format(bpm)) bpm" : "— bpm"
                return meter.isEmpty ? tempo : "\(tempo)·\(meter)"
            }()
            Text(text)
                .font(.system(size: m.font, design: .monospaced))
                .foregroundStyle(snap?.running == true ? C.green : C.dim)
                .fixedSize()
        }
    }

    /// Whole tempos without decimals ("120"), others to two places ("86.67").
    static func format(_ bpm: Double) -> String {
        abs(bpm - bpm.rounded()) < 0.005 ? String(Int(bpm.rounded())) : String(format: "%.2f", bpm)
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

    /// Numbers on patches of background, so the lines they sit on do not hide them: each centred on its `y`, in a
    /// column starting at `x`, pushed apart so no number covers another and kept inside the canvas.
    private func column(_ ctx: inout GraphicsContext, _ tags: [(text: Text, y: CGFloat)], x: CGFloat, size: CGSize) {
        let resolved = tags.map { (y: $0.y, text: ctx.resolve($0.text)) }.sorted { $0.y < $1.y }
        guard let lineH = resolved.first?.text.measure(in: size).height else { return }
        var ys = resolved.map { max($0.y, lineH / 2) }
        for k in ys.indices.dropFirst() { ys[k] = max(ys[k], ys[k - 1] + lineH) }
        let overflow = (ys.last ?? 0) + lineH / 2 - size.height
        if overflow > 0 { ys = ys.map { $0 - overflow } }
        for (k, t) in resolved.enumerated() {
            let sz = t.text.measure(in: size)
            let origin = CGPoint(x: x, y: ys[k] - sz.height / 2)
            let box = CGRect(origin: origin, size: sz).insetBy(dx: -m.innerPad * 0.6, dy: 0)
            ctx.fill(Path(roundedRect: box, cornerRadius: m.corner), with: .color(C.bg2.opacity(0.85)))
            ctx.draw(t.text, in: CGRect(origin: origin, size: sz))
        }
    }

    private func label(_ i: Int, _ s: LfoSlotSummary) -> Text {
        Text("\(i + 1)")
            .font(.system(size: m.small, weight: .semibold, design: .monospaced))
            .foregroundColor(trackColor(s.track))
    }

    var body: some View {
        Ticked(ticker: model.ticker) {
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
                var curves: [(slots: [Int], pts: [CGPoint])] = []
                for i in order where slots[i].on {
                    let s = slots[i]
                    let pts = lfoCurvePoints(
                        wave: s.wave, cycleBeats: s.cycleBeats(lfoBpm: snap.lfoBpm), inverted: s.inverted,
                        size: size, startBeat: start, windowBeats: window,
                        map: { v in Double(y((Double(s.center) + v * Double(s.depth)) / 99)) / Double(size.height) })
                    // LFOs on the very same curve share one line, striped in their colours as in the app, so none is
                    // hidden under another. Loop and one-shot are kept apart: one is dashed, the other not.
                    if let k = curves.firstIndex(where: { $0.pts == pts && slots[$0.slots[0]].loop == s.loop }) {
                        curves[k].slots.append(i)
                    } else {
                        curves.append(([i], pts))
                    }
                }
                // A line with the selected slot on it last, so it is on top.
                curves.sort { !$0.slots.contains(selected) && $1.slots.contains(selected) }
                var starts: [(text: Text, y: CGFloat)] = []
                for curve in curves {
                    let members = curve.slots.sorted()
                    // The selected LFO is thicker: on a shared line, only its own colour's segments.
                    let mine = members.firstIndex(of: selected)
                    let width = mine != nil && members.count == 1 ? m.waveStrokeSelected : m.waveStroke
                    // One-shots are dashed: they run once when triggered, not continuously.
                    let dash: [CGFloat] = slots[members[0]].loop ? [] : [width * 3, width * 2]
                    strokeStriped(&ctx, points: curve.pts, colors: members.map { trackColor(slots[$0].track) },
                                  style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: dash),
                                  emphasis: mine.map { ($0, m.waveStrokeSelected) })
                    // Stopped: number each line at its start, every LFO on it (running, the numbers go by the dots).
                    if !snap.running, let first = curve.pts.first {
                        let text = members.dropFirst().reduce(label(members[0], slots[members[0]])) {
                            $0 + Text(" ") + label($1, slots[$1])
                        }
                        starts.append((text, first.y))
                    }
                }
                column(&ctx, starts, x: m.innerPad * 1.5, size: size)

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
                column(&ctx, tags.map { (label($0.i, slots[$0.i]), $0.y) }, x: x + r * 1.8, size: size)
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
                model.choose(model.address(slot: index, LfoPanelModel.F.on), s.on ? 0 : 1)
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
                             rate: rateChipLabel(for: s.rateIndex),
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
            // The title centred on the editor; the on/off chip at the left.
            ZStack {
                Text("lfo \(model.selected + 1)")
                    .font(.system(size: m.title, weight: .semibold))
                    .foregroundStyle(trackColor(s.track))
                HStack {
                    ToggleChip(title: s.on ? "on" : "off", isOn: s.on, template: "off") {
                        model.choose(model.slotAddress(F.on), s.on ? 0 : 1)
                    }
                    Spacer()
                }
            }
            // Two columns of label + control, then spare width; sliders and the track buttons span all.
            Grid(alignment: .leading, horizontalSpacing: m.gap, verticalSpacing: m.gap * 0.8) {
                GridRow {
                    label("track")
                    HStack(spacing: m.gap * 0.5) {
                        ForEach(0...model.profile.trackCount, id: \.self) { t in
                            // As in the app: click the track again to invert, once more to undo.
                            TrackButton(track: t, selected: s.track == t, inverted: s.track == t && s.inverted,
                                        enabled: model.trackEnabled(t, for: s)) {
                                if s.track == t {
                                    model.choose(model.slotAddress(F.invert), s.inverted ? 0 : 1)
                                } else {
                                    model.choose(model.slotAddress(F.track), t)
                                    if s.inverted { model.choose(model.slotAddress(F.invert), 0) }
                                }
                            }
                        }
                    }
                    .gridCellColumns(3)
                }
                GridRow {
                    label("param")
                    MenuField(options: LfoParamNames.params(device: model.device), selection: s.param) {
                        model.chooseParam($0)
                    }
                    label("wave")
                    MenuField(options: LfoParamNames.waves, selection: LfoWave.allCases.firstIndex(of: s.wave) ?? 0) {
                        model.choose(model.slotAddress(F.wave), $0)
                    }
                }
                GridRow {
                    label("rate")
                    // The app's rate label ("2", "f3") in every clock mode, and beside it what the
                    // rate means there: "2 bars", "1/8 beat", "2.31 s".
                    HStack(spacing: m.gap) {
                        MenuField(options: LfoParamNames.rates, selection: s.rateIndex - 1) {
                            model.choose(model.slotAddress(F.rate), $0)
                        }
                        // A fixed width, so the mode column does not move as the rate changes.
                        // Polled: the host's bar length can change without any parameter moving.
                        Ticked(ticker: model.ticker) {
                            Text(s.rateMeaning(barBeats: model.source?.snapshot().barBeats ?? 0))
                                .font(.system(size: m.small, design: .monospaced))
                                .foregroundStyle(labelColor)
                                .lineLimit(1)
                        }
                        .frame(width: m.meaningW, alignment: .leading)
                    }
                    label("mode")
                    MenuField(options: LfoParamNames.modes, selection: s.mode) {
                        model.choose(model.slotAddress(F.mode), $0)
                    }
                }
                GridRow {
                    label("center")
                    // One view per slot, so a half-typed value never carries over to another slot.
                    ValueControl(model: model, spec: .percent(model.slotAddress(F.center), name: "center"), style: .slider)
                        .id(model.slotAddress(F.center))
                        .gridCellColumns(3)
                }
                GridRow {
                    label("depth")
                    // One view per slot, so a half-typed value never carries over to another slot.
                    ValueControl(model: model, spec: .percent(model.slotAddress(F.depth), name: "depth"), style: .slider)
                        .id(model.slotAddress(F.depth))
                        .gridCellColumns(3)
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
            .foregroundStyle(labelColor)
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
            if model.source?.sendsMidiDirectly == true {
                Labeled("midi port") {
                    let menu = model.portMenu
                    MenuField(options: menu.options, selection: menu.selection, width: menu.width) { model.choosePort($0) }
                }
            }
            Spacer(minLength: m.gap)
            Ticked(ticker: model.ticker) {
                // The alert used to sit on the waveform, where the curves hid it.
                let st = model.source?.panelStatus ?? LfoPanelStatus(alert: nil, detail: "starting…")
                let alert = st.alert.map { Text($0).foregroundColor(C.yellow) } ?? Text("")
                let joiner = Text(st.alert != nil && !st.detail.isEmpty ? " · " : "")
                (alert + joiner.foregroundColor(labelColor) + Text(st.detail).foregroundColor(labelColor))
                    .font(.system(size: m.small, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            SetupButton(model: model)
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
                .foregroundStyle(labelColor)
                .fixedSize()
            content
        }
    }
}

/// A pop-up menu that looks like the rest of the panel, with a check on the current choice.
/// Always as wide as its longest option (the font is monospaced), so picking another option
/// never moves its neighbours or pushes the panel wider than its window.
private struct MenuField: View {
    let options: [String]
    let selection: Int
    /// A fixed width in characters, for a menu whose options are not known up front.
    var width: Int? = nil
    /// Shown in the field instead of the selection, for a menu of actions (presets): no choice is current.
    var title: String? = nil
    let onPick: (Int) -> Void
    private var template: String? {
        if let width { return String(repeating: "0", count: width) }
        if let title { return title }
        return options.max { $0.count < $1.count }
    }
    private var shown: String { title ?? (options.indices.contains(selection) ? options[selection] : "—") }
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
                if width != nil, let template {
                    // A fixed-width field: the template alone sets the width, and a longer name is cut
                    // in the middle, so "…DAW Control" and "…MIDI" stay apart.
                    Text(template).lineLimit(1).hidden().overlay(alignment: .leading) {
                        Text(shown)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                } else {
                    ZStack(alignment: .leading) {
                        if let template { Text(template).lineLimit(1).hidden() }
                        Text(shown)
                            .lineLimit(1)
                    }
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
    /// False when the slot's parameter does not exist on this track: dimmed and inert, as in the app.
    var enabled: Bool = true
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
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.3)
        .accessibilityLabel(track == 0 ? "master" : "track \(track)")
        .accessibilityValue(selected ? (inverted ? "inverted" : "on") : "off")
    }
}

// MARK: - Value controls

/// The clock for everything on the panel that moves on its own. SwiftUI's `TimelineView` and a
/// default-mode `Timer` both stop while a menu is open or a slider is dragged (the run loop is
/// in its tracking mode), and the waveform froze; a timer in the common modes keeps firing.
@MainActor
final class PanelTicker: ObservableObject {
    @Published private(set) var frame = 0
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.frame &+= 1 }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }
}

/// Redraws `content` on every tick, and only `content`: the rest of the panel is not touched.
private struct Ticked<Content: View>: View {
    @ObservedObject var ticker: PanelTicker
    @ViewBuilder let content: () -> Content

    var body: some View {
        let _ = ticker.frame
        content()
    }
}

/// One numeric parameter as the panel edits it.
private struct ValueSpec {
    let address: UInt64
    let range: ClosedRange<Float>
    /// Drag or scroll travel for one step. Shift makes it `fine` times longer.
    let pointsPerStep: CGFloat
    /// VoiceOver: the label, and what follows the number ("" for none).
    let name: String
    let unit: String
    /// How the stored value reads: as itself, or (`beatUnit`) an index into 2, 4, 8, 16.
    var display: Display = .number

    enum Display { case number, beatUnit }

    static let fine: CGFloat = 4

    static let fixedBpm = ValueSpec(address: LfoParamAddress.fixedBpm,
                                    range: Float(TempoLimits.min)...Float(TempoLimits.max),
                                    pointsPerStep: 3, name: "fixed bpm", unit: " bpm")

    static let fixedBeats = ValueSpec(address: LfoParamAddress.fixedBeats, range: 1...16,
                                      pointsPerStep: 6, name: "beats per bar", unit: "")

    /// A time signature's lower number: only 2, 4, 8 or 16, so dragging and scrolling step
    /// through those (stored as 0-3, `LfoParamNames.fixedUnits`), and typing takes only them.
    static let fixedUnit = ValueSpec(address: LfoParamAddress.fixedUnit, range: 0...3,
                                     pointsPerStep: 8, name: "beat unit", unit: "", display: .beatUnit)

    static func percent(_ address: UInt64, name: String) -> ValueSpec {
        ValueSpec(address: address, range: 0...99, pointsPerStep: 2, name: name, unit: "")
    }

    var defaultValue: Float { LfoParamDefaults.value(address) }
    func clamp(_ v: Float) -> Float { min(max(v.rounded(), range.lowerBound), range.upperBound) }

    /// The stored value as the box shows it.
    func text(_ v: Float) -> String {
        switch display {
        case .number: return String(Int(v.rounded()))
        case .beatUnit: return String(2 << Int(clamp(v)))
        }
    }

    /// Typed text → the stored value, or nil if it is not one this parameter takes.
    func parse(_ s: String) -> Float? {
        let t = s.trimmingCharacters(in: .whitespaces)
        switch display {
        case .number: return Float(t)?.rounded()
        case .beatUnit: return LfoParamNames.fixedUnits.firstIndex(of: t).map(Float.init)
        }
    }
}

/// The modifier keys held right now. The host owns the keyboard, so the panel never follows key
/// presses; it asks at the moment a click, drag or scroll needs to know. iOS: none.
private enum HeldKeys {
    static var option: Bool {
        #if os(macOS)
        NSEvent.modifierFlags.contains(.option)
        #else
        false
        #endif
    }

    static var shift: Bool {
        #if os(macOS)
        NSEvent.modifierFlags.contains(.shift)
        #else
        false
        #endif
    }
}

/// A number box for one parameter, alone (fixed bpm) or beside a slider (center, depth), with
/// the conventions of Logic's own plug-ins on the Mac:
/// - drag the box up or right to raise it (shift: 4× finer, picked up mid-drag without a jump);
/// - scroll over the control, a step per wheel notch (shift: finer);
/// - option-click the box or the slider to reset it to its default;
/// - double-click the box to type (return, tab or clicking away sets it, escape cancels); while
///   typing, up and down arrows step by 1, or 10 with shift. Tab does not move on to another
///   control: the host owns the keyboard, so leaving the box hands it back (space plays again).
/// On iOS, as in Logic for iPad: tap to type and double-tap to reset; touch has no scroll or
/// modifier keys, so fixed bpm keeps − and + buttons (step by 1, repeat while held).
/// A drag or a scroll is one touch…release, and every other change a discrete
/// touch-value-release, so a host in Touch or Latch mode records each of them.
private struct ValueControl: View {
    /// `box`: the number alone. `steppers`: with − and + on iOS (the Mac has scroll and
    /// modifier keys instead). `slider`: after a slider.
    enum Style { case box, steppers, slider }


    @ObservedObject var model: LfoPanelModel
    let spec: ValueSpec
    let style: Style
    @Environment(\.panelMetrics) private var m
    @State private var anchor: DragAnchor?
    @State private var editing = false
    @State private var text = ""
    @State private var scroll = ScrollSession()
    @State private var sliderResets = false
    @FocusState private var focused: Bool

    /// Where a drag measures from. Pressing or releasing shift starts a new one at the current
    /// value, so changing speed never makes the value jump.
    private struct DragAnchor {
        var value: Float
        var origin: CGSize
        var fine: Bool
    }

    static let tip = "drag, scroll or double-click to type · option-click to reset · shift for fine"

    private var a: UInt64 { spec.address }
    private var value: Float { model.values[Int(a)].rounded() }
    private var active: Bool { anchor != nil || editing }

    var body: some View {
        HStack(spacing: style == .steppers ? m.gap * 0.5 : m.gap) {
            switch style {
            case .box:
                box
            case .steppers:
                #if os(macOS)
                box
                #else
                stepButton("minus", by: -1)
                box
                stepButton("plus", by: 1)
                #endif
            case .slider:
                slider
                box
            }
        }
        #if os(macOS)
        .background(ScrollCatcher { scrolled($0) })
        #endif
        .onDisappear { scroll.finish() }
    }

    // MARK: Box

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
                        let v = spec.clamp(typed + (press.key == .upArrow ? step : -step))
                        text = spec.text(v)
                        model.choose(a, Int(v))
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        editing = false
                        return .handled
                    }
                    // Tab and shift-tab set the typed value and leave the box, handing the
                    // keyboard back to the host. ("\u{19}" is the back-tab shift-tab can arrive as.)
                    .onKeyPress(keys: [.tab, KeyEquivalent("\u{19}")]) { _ in
                        commit()
                        return .handled
                    }
                    .onChange(of: focused) { _, isFocused in
                        if !isFocused { commit() }
                    }
                    .onAppear { Task { focused = true } }
                    .onDisappear(perform: commit)
            } else {
                Text(spec.text(value))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(drag)
                    #if os(macOS)
                    // Simultaneous, so an option-click resets at once instead of waiting to see
                    // whether a second click makes it a double-click.
                    .simultaneousGesture(TapGesture(count: 2).onEnded(startEditing))
                    .simultaneousGesture(TapGesture().onEnded { if HeldKeys.option { reset() } })
                    #else
                    .onTapGesture(count: 2, perform: reset)
                    .onTapGesture(perform: startEditing)
                    #endif
            }
        }
        .font(.system(size: m.font, design: .monospaced))
        .foregroundStyle(active ? C.green : C.text)
        .frame(width: m.valueBoxW, height: m.fieldH)
        .background(C.bg3)
        .clipShape(RoundedRectangle(cornerRadius: m.corner))
        .overlay(RoundedRectangle(cornerRadius: m.corner)
            .stroke(active ? C.green.opacity(0.6) : C.dim, lineWidth: 1))
        .help(Self.tip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spec.name)
        .accessibilityValue("\(spec.text(value))\(spec.unit)")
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
                let fine = HeldKeys.shift
                if anchor == nil { model.set(a, value, .touch) }
                if anchor == nil || anchor?.fine != fine {
                    anchor = DragAnchor(value: value, origin: g.translation, fine: fine)
                }
                guard let anchor else { return }
                let moved = (g.translation.width - anchor.origin.width) - (g.translation.height - anchor.origin.height)
                let per = spec.pointsPerStep * (anchor.fine ? ValueSpec.fine : 1)
                let v = spec.clamp(anchor.value + Float((moved / per).rounded()))
                if v != value { model.set(a, v) }
            }
            .onEnded { _ in
                model.set(a, value, .release)
                anchor = nil
            }
    }

    /// What the box holds: the typed number while typing, otherwise the parameter.
    private var typed: Float {
        editing ? (spec.parse(text) ?? value) : value
    }

    private func startEditing() {
        text = spec.text(value)
        editing = true
    }

    private func reset() {
        model.choose(a, Int(spec.defaultValue))
    }

    private func commit() {
        guard editing else { return }
        editing = false
        if let v = spec.parse(text) {
            model.choose(a, Int(spec.clamp(v)))
        }
    }

    // MARK: Steppers and slider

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
        .help(Self.tip)
        .accessibilityLabel("\(delta > 0 ? "raise" : "lower") \(spec.name)")
    }

    /// The buttons do not take focus from the box: while typing, step from what is typed and
    /// show the result there too.
    private func nudge(_ delta: Float) {
        let v = spec.clamp(typed + delta)
        if editing { text = spec.text(v) }
        model.choose(a, Int(v))
    }

    private var slider: some View {
        Slider(value: Binding(get: { Double(model.values[Int(a)]) },
                              set: { model.set(a, spec.clamp(Float($0))) }),
               in: Double(spec.range.lowerBound)...Double(spec.range.upperBound),
               onEditingChanged: { began in
                   if began {
                       // An option-click still moves the slider while the button is down; the
                       // reset lands as it is released, inside the same touch…release.
                       sliderResets = HeldKeys.option
                       model.set(a, value, .touch)
                   } else {
                       if sliderResets { model.set(a, spec.defaultValue) }
                       sliderResets = false
                       model.set(a, value, .release)
                   }
               })
            .controlSize(.small)
            .tint(C.green)
            .help(Self.tip)
            .accessibilityLabel(spec.name)
    }

    // MARK: Scrolling

    #if os(macOS)
    private func scrolled(_ e: NSEvent) {
        // The glide after a trackpad flick would carry the value far past where it was aimed.
        guard e.momentumPhase.isEmpty else { return }
        var d = e.scrollingDeltaY
        // Shift turns a mouse wheel's turns into horizontal scrolling.
        if d == 0 && !e.hasPreciseScrollingDeltas { d = e.scrollingDeltaX }
        // Physical up (away) raises the value, whatever natural scrolling says.
        if e.isDirectionInvertedFromDevice { d = -d }
        guard d != 0 else { return }
        // Copies for the closures, declared before either uses them (Xcode 26's Swift rejects a later declaration of
        // the same names in this scope: "closure captures 'model' before it is declared").
        let model = self.model, a = self.a
        scroll.touch { model.set(a, value, .touch) }
        // A wheel notch is one step's travel, however fast the wheel turns.
        scroll.travel += e.hasPreciseScrollingDeltas ? d : (d > 0 ? spec.pointsPerStep : -spec.pointsPerStep)
        let per = spec.pointsPerStep * (e.modifierFlags.contains(.shift) ? ValueSpec.fine : 1)
        let steps = (scroll.travel / per).rounded(.towardZero)
        if steps != 0 {
            scroll.travel -= steps * per
            let v = spec.clamp(typed + Float(steps))
            if editing { text = spec.text(v) }
            if v != value { model.set(a, v) }
        }
        scroll.releaseLater { model.set(a, model.values[Int(a)].rounded(), .release) }
    }
    #endif
}

/// One scroll gesture: a touch on its first event, and a release once events stop for a moment.
@MainActor
private final class ScrollSession {
    var travel: CGFloat = 0
    private var touching = false
    private var pending: Task<Void, Never>?
    private var release: (() -> Void)?

    func touch(_ begin: () -> Void) {
        guard !touching else { return }
        touching = true
        begin()
    }

    func releaseLater(_ release: @escaping () -> Void) {
        self.release = release
        pending?.cancel()
        pending = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.finish()
        }
    }

    func finish() {
        pending?.cancel()
        pending = nil
        travel = 0
        guard touching else { return }
        touching = false
        release?()
        release = nil
    }
}

#if os(macOS)
/// Hands the panel the scroll events over a control. SwiftUI on macOS 14 has no scroll-wheel
/// modifier for a plain view, and a view that overrode `scrollWheel` would have to be hit-tested,
/// taking clicks from the SwiftUI controls above it. So this view is never hit: it watches the
/// process's scroll events and takes the ones over its own bounds.
private struct ScrollCatcher: NSViewRepresentable {
    let onScroll: (NSEvent) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let v = CatcherView()
        v.onScroll = onScroll
        return v
    }

    func updateNSView(_ v: CatcherView, context: Context) { v.onScroll = onScroll }

    static func dismantleNSView(_ v: CatcherView, coordinator: ()) { v.stop() }

    final class CatcherView: NSView {
        var onScroll: ((NSEvent) -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
                MainActor.assumeIsolated {
                    guard let self, let w = self.window, e.window === w, !self.isHiddenOrHasHiddenAncestor,
                          self.bounds.contains(self.convert(e.locationInWindow, from: nil))
                    else { return e }
                    self.onScroll?(e)
                    return nil
                }
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
#endif
