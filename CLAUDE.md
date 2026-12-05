# CLAUDE.md

Custom MIDI LFOs (low-frequency oscillators) for Teenage Engineering field-system devices. Generates beat-synced automation curves for per-track volume/pan/mute/FX and master FX, plus MIDI clock master/slave sync.

**Supported devices** (iOS app; one at a time). Each is a data-only `DeviceProfile` — adding a device means adding a profile literal, not new branches:

| Device | tracks | channels | notes |
|---|---|---|---|
| OP-1 Field | 4 | tracks 0-3, master ch 0 | clock master/slave, tape SPP transport |
| TX-6 | 6 | tracks 0-5, master ch 6, FX I/II ch 7/8 | ~17 params per channel; FX buses fold into the master (m) target |
| TP-7 | 6 | tracks 0-5, global ch 0 | field recorder: no pan; input gain on channels 1-3 only |

Auto-detected from the MIDI endpoint name, with a manual override in settings. See `notes/RESEARCH.md` for the full CC tables and the list of hardware questions still open.

## Three implementations in this repo

| Path | What it is | Status |
|---|---|---|
| `ios/` | SwiftUI iOS app | **Main deliverable** — active development |
| `ios/AUExtension/`, `ios/MacApp/` | The same LFOs as an Audio Unit MIDI effect for Logic Pro (macOS, plus iOS) | Shipped inside the iOS app's App Store record; see "Audio Unit plug-in" below |
| `ios/VST3/` | The same LFOs as a **VST3 for Ableton Live** (macOS): the shipping Swift engine and panel behind a C interface in a C++ shell | Built, validated, tried in Live 12.2.7 on an OP-1, signed and notarized as a disk image; **not released**. See "Ableton Live plug-in" below |
| `src/` | PyQt6 desktop app (macOS/Windows/Linux) | Reference — original implementation, not actively extended |
| `src/web/` | Mobile remote-control web UI, served by `src/server.py` over local WiFi | Companion to the Python app, not standalone |

Build new features in `ios/` first. Treat `src/` as a reference for protocol/algorithm details (MIDI CC mapping, LFO curve math, clock smoothing) — only modify it if explicitly asked to.

## iOS app structure (`ios/Sources/`)

- `Engine/` — no UI dependencies; MIDI transport + automation logic
  - `AppState.swift` — `@MainActor` ObservableObject root; owns all engine objects, wires their callbacks into `@Published` UI state
  - `MidiRouter.swift` — routes to USB when connected, falls back to BLE; aggregates callbacks from both transports
  - `USBMidi.swift` / `BLEMidi.swift` — CoreMIDI / CoreBluetooth transports; each auto-detects and auto-connects to an OP-1
  - `ClockEngine.swift` — MIDI clock master (generates 24 PPQN via `DispatchSourceTimer`) or slave (smooths incoming clock ticks into a BPM reading)
  - `AutomationEngine.swift` — evaluates LFO waveforms per clock tick, dispatches CC messages via `Controller`
  - `Controller.swift` — turns UI actions into MIDI CC messages
  - `Models.swift` — `LfoWave`, `LfoClip`, PPQN/rate constants, MIDI↔UI value conversion (see scale note below)
  - `DeviceProfile.swift` — the device abstraction: `ParamSpec`, `ChannelRule`, `ValueEncoding`, `TransportMap`, `DeviceCapabilities`, `DeviceRegistry`
  - `DeviceProfiles.swift` — the OP-1 / TX-6 / TP-7 profile literals (all CC numbers live here and nowhere else)
  - `LfoKernel.swift` — the real-time LFO kernel and render core used by the Audio Unit (and its parity tests); the app itself still runs `AutomationEngine`
    - `LfoRenderCore.render` has two entry points over one body: `events:` takes the Audio Unit's `AURenderEvent` list (converted into a fixed buffer of `LfoInEvent`s), `inEvents:count:` takes `LfoInEvent`s directly, for a host that is not an Audio Unit (the planned Ableton VST3, `notes/PLANS.md`). `LfoRenderCoreNeutralEventsTests` pins the two to identical output.
  - `LfoParamNames.swift` — the plug-in's parameter names, value strings and factory presets; `LfoParamDescriptors.all` is the **one list of the 224 published parameters** (identifier, name, address, range, strings, group), which the Audio Unit's tree is built from and the VST3 shell reads; `LfoStateMigration.migrate` is the one state upgrade path
- `UI/` — SwiftUI views, one file per major control: `TrackStripView`, `PanKnobView`, `VolumeFaderView`, `TransportView`, `LFOPanelView`, `WaveformView`, `SplashScreenView`, plus `Theme.swift` for shared colors/styles, `AppRootView` (the window's root, shared by the iOS and Mac apps) and `Platform.swift` (the few UIKit/AppKit names, under one name for both; put new iOS-only calls behind it or `#if os(iOS)`, since the Mac app compiles these files too)
- `ios/UITests/` — XCUITest target

Build/run: open `ios/op1-lfo-hero.xcodeproj` in Xcode, select a simulator or device, Cmd+R.

## Audio Unit plug-in (`ios/AUExtension/`, `ios/MacApp/`)

op1 lfo hero also runs as an **AUv3 MIDI effect** (`aumi`): the host's transport and tempo drive
the LFOs. **On the Mac the plug-in sends to the device's MIDI port itself** (`LfoMidiOut`, shared with the
Ableton Live VST3): it finds the OP-1 / TX-6 / TP-7 by name, follows whichever is plugged in ("auto"), and needs no
External Instrument routing, which no plug-in can change. **The iPad plug-in does the same** (measured in Logic Pro
for iPad, 2026-12-04: an iOS extension may send CoreMIDI to a USB device); Logic's MIDI-out light stays dark, because
nothing goes through Logic. The history, decisions and test results are in
`notes/PLANS.md` ("op1 lfo hero as an Audio Unit").

| Target | Bundle ID | What it is |
|---|---|---|
| `OP1LFOHeroMac` | `com.andrewralon.op1-lfo-hero` | the Mac app: the iOS app's `Sources/` compiled for the Mac (1.2.0, in progress; `notes/PLANS.md` phase 8), plus the Logic steps and a panel preview in their own windows (Help menu); launching it registers the plug-in. **Same bundle ID as the iOS app on purpose** (universal purchase: one App Store record) |
| `OP1LFOHeroMacAU` | `com.andrewralon.op1-lfo-hero.macau` | the macOS plug-in, embedded in `OP1LFOHeroMac` |
| `OP1LFOHeroAU` | `com.andrewralon.op1-lfo-hero.au` | the iOS plug-in, embedded in the iOS app (not yet tested on the iPad) |

An extension's bundle ID must be its app's plus **exactly one** part (App Store Connect rejected `….mac.au`,
error 90347). Scheme for the Mac: `op1-lfo-hero-mac`. Both plug-ins compile the same sources (`AUExtension/` plus
the shared engine and UI files listed in the target) and share `AUExtension/Info.plist`.

### Frozen at the first public release

Changing any of these after a release breaks every saved host project:

- **Component codes:** type `aumi`, subtype `olfh`, manufacturer `Arln`, name `andrew ralon: op1 lfo hero`
  (`AUExtension/Info.plist`). The Mac and iOS plug-ins use the same codes, so a Logic for iPad
  project opens on the Mac.
- **The device parameter** (address 0): `op1`, `tx6`, `tp7`, then **`auto`** (`LfoParamAddress.autoChoice` = 3,
  the default; state version 6). The engine itself resolves the device in use (`LfoParamAddress.resolveDevice`, the
  one rule for every host) into `activeDevice` (address 8) from the choice and `foundDevices` (address 9, the
  connected devices, reported by `LfoMidiOut`). Addresses 8 and 9 are the engine's own: never published, saved or
  restored (`migrate` strips them). The panel shows `activeDevice`'s LFOs. `LfoParamAddress.deviceCount` is the
  device count as a literal for the render path; a test keeps it equal to `LfoParamTable.devices.count`.
- **Each device has its own set of LFOs** (state version 5): the OP-1's block of 8 slots is the original one
  (addresses 100-259), the TX-6's starts at 300 and the TP-7's at 500, with the same 20-address stride and the same
  offsets (`on`, `track`, `param`, ...). The engine builds only the active device's block; the others wait in the
  parameter store. The TX-6 and TP-7 blocks start with every LFO **off**; the OP-1's keeps its three (the first factory
  preset). Offsets 10 and 11 of the OP-1's block were the old per-device `param` (TX-6, TP-7): **no longer published**
  (they would alias the new ones, and `auval` fails a plug-in whose published parameters share storage), kept only so
  `LfoStateMigration` can read a state saved before. A state before version 5 had one shared set: migration copies it
  into every device's block. Factory presets are the OP-1's and touch only its block.
- **Parameter addresses and identifiers** (`LfoParamAddress`). Logic stores values by address, and
  through the AUv2 bridge `auval` reports IDs hashed from the identifier. Never renumber, and never
  change what a value at an address *means*: add a new address, or bump `op1lfohero.version` in
  `fullState` and migrate in its setter. (A test project saved before the rate index became
  0-based came back one rate off: that is what this rule prevents.)
- **Factory preset order.**
- **The "plug-in is sending" notification name** (`PluginPresence.name`): the app and the plug-in
  are separate binaries and a user may run any version of each, so the app's warning (two senders
  on one device) depends on the name never changing.
- New options go at the **end** of a value list, so saved indices keep their meaning.

- **What a value list means**, too: the clock menu (`LfoClockSettings.Choice`: project / fixed /
  multiplier), the multiplier ratios (sorted by value), the fixed signature's beat unit, and each
  device's param list. Slot param indices point into `LfoParamTable.params`, the profile's list
  **minus everything the plug-in cannot drive** (`LfoParamTable.leftOut`: the OP-1's tempo and
  seven TP-7 transport/record/loop entries, left out on purpose; see "MIDI clock from the
  plug-in" in `notes/RESEARCH.md`). Adding one back shifts indices: migrate.

**Saved state.** `fullState` holds every value by address under `op1lfohero.params`, plus
`op1lfohero.version` (now 6) and the MIDI port choice `op1lfohero.port` ("" = auto); its setter migrates older
versions (`LfoStateMigration`; version 5's `op1lfohero.deviceAuto` / the VST3's `olfh.deviceAuto` become the
device parameter's `auto`). The VST3 saves the same keys, so a state means the same in either. It
deliberately **drops the base class's `data` key**: `AUAudioUnit` serialises that by the parameter
tree's *layout*, and restoring it into a tree laid out differently (a parameter moved into a
group) throws inside `setFullState`, which showed in Logic as a blank plug-in window. So the
tree's grouping and order are free to change; addresses, identifiers and value meanings are not.

The `version` integer in the `AudioComponents` entry is `major << 16 | minor << 8 | patch`
(`66048` = 1.2.0). Bump it with every release: hosts cache a plug-in's description and use the
version to notice an update.

**iOS and Mac always carry the same version number** (`MARKETING_VERSION` in every target, Debug
and Release, and this integer). Decided 2026-12-01, starting at 1.2.0; see `notes/SHIPPING.md`.

### The render path is real-time

`render` and `evaluate` in `LfoKernel.swift` are `@_noLocks`, so the compiler rejects any lock,
allocation or reference-counting on that path. Keep to the rules the kernel already follows:
raw-pointer storage instead of `Array`, `while` loops instead of `for … in` (Debug heap-allocates
per step), everything the render path calls defined in `LfoKernel.swift` itself (copies such as
`LfoShape` are pinned by `LfoKernelRestatementTests`), and `_unsafePerformance` only around libm
calls. The `AUAudioUnit` subclass is thin glue; logic belongs in `LfoRenderCore`, which the unit
tests drive directly. The extension targets use `SWIFT_DEFAULT_ACTOR_ISOLATION = nonisolated`; the
apps use `MainActor`.

### Panel controls

Every number in the panel (fixed bpm, signature, center, depth) is one `ValueControl` in
`LfoPanelView.swift`, so they all behave alike, as Logic's own plug-ins do:

- drag to change it (shift for fine steps, re-anchored mid-drag so it never jumps); scroll over
  it (Mac); option-click resets it to its `LfoParamDefaults` value (Mac);
- **double-click to type** on the Mac (single tap on iOS). While typing, up/down step by 1 (shift:
  10); Return, Tab or clicking away sets the value; Escape cancels;
- every gesture is one touch … release for host automation; a scroll releases 0.4 s after its last
  event (`ScrollSession`);
- the −/+ steppers exist on iOS only (no drag precision on a touchscreen);
- AppKit-only code (`NSEvent`, the scroll catcher) is behind `#if os(macOS)`: the file is shared
  with the iOS plug-in and the Mac app's preview.

**There is deliberately no Tab loop** between fields. In a plug-in the host owns the keyboard:
Logic's own plug-ins are mouse-first, take keys only while a value is being typed, and hand the
keyboard straight back so Logic's shortcuts (Space = play) keep working. So Tab sets the typed
value and leaves the field, even though in the stand-alone preview that looks like "nothing
happens".

Live redraws (waveform, bpm readout) run off `PanelTicker`, a timer in the **common** run-loop
modes: `TimelineView` and default-mode timers pause while a menu is open or a value is dragged.

### Building, registering and validating on the Mac

```bash
cd ios
xcodebuild -project op1-lfo-hero.xcodeproj -scheme op1-lfo-hero-mac -configuration Debug build
osascript -e 'quit app "op1 lfo hero"'   # `open` only brings a running copy to the front
open "$(xcodebuild -project op1-lfo-hero.xcodeproj -scheme op1-lfo-hero-mac -configuration Debug -showBuildSettings 2>/dev/null \
  | awk '/ BUILT_PRODUCTS_DIR /{print $3}')/op1 lfo hero.app"   # registers the plug-in
auval -v aumi olfh Arln     # expect: AU VALIDATION SUCCEEDED
```

- Don't open the app through a `DerivedData/op1-lfo-hero-*` glob: every checkout or worktree gets
  its own folder, and the glob picks the first, often an old build. Ask `xcodebuild` for
  `BUILT_PRODUCTS_DIR`, as above.
- `pluginkit -a <path>/OP1LFOHeroAU.appex` registers without launching; `pluginkit -mv -i
  com.andrewralon.op1-lfo-hero.macau` lists what is registered. Keep **one** registered copy of the
  codes on a Mac: remove an iOS ("Designed for iPad") copy or an older build with `pluginkit -r`.
- **A host-level check beyond `auval`:** `tools/au-host/audiff.swift` hosts the registered plug-in the way a
  host does (tempo, transport, notes in, a parameter change, a stop and restart, saved states of every
  version) and writes everything observable to a text file. Run it against two builds (swap what is
  registered with `pluginkit -r` / `-a`) and `diff` the files: it found nothing different between the build
  before and the one after the neutral-events, shared-parameter-list and footer-menu changes.
- **Re-run `auval` before believing a failure right after a rebuild.** The previous build's
  extension process can still answer (every parameter reads back 0, or "didn't find the
  component"); it passes on the next run.
- **`auval` on a Release build:** build it with its own `-derivedDataPath`, then copy the app (`ditto`) to a folder
  that is not under `/tmp` (e.g. `~/Library/Developer/Xcode/DerivedData/olfh-release-check/`) and open it once: an
  app under `/private/tmp` is listed by `pluginkit` but never reaches `auval -a`. `pluginkit -mv` shows the copy in
  use; old builds in other `DerivedData` folders (and an archive's `ArchiveIntermediates`) get registered again on
  their own, so `pluginkit -r` until the one you want is listed, and put the dev build back afterwards.
- **Logic must be restarted** to list a newly registered plug-in (or Plug-in Manager → Reset &
  Rescan Selection).
- In Logic it goes in the **MIDI FX slot of a software instrument track** (external MIDI tracks have no MIDI FX
  slot). On the Mac it sends to the device itself, so the External Instrument's MIDI Destination is None (the
  plug-in passes no MIDI to its host on the Mac). The External Instrument is **still required**: with the instrument
  slot empty, Logic stops calling the plug-in's render block, so it sends nothing (measured 2026-12-04). It also
  brings the device's audio back. Logic does not record a MIDI FX plug-in's output.

### Panel screenshots without a host

The Mac app renders the plug-in's panel on the real engine (130 bpm, no MIDI) and writes a PNG:

```bash
"op1 lfo hero.app/Contents/MacOS/op1 lfo hero" --panel-snapshot panel.png [--size 780x460] [--slot 2] [--stopped] [--meter 6/8] [--ratio <name>] [--set <address>=<value> …]
```

`--ratio` also switches the clock to multiplier; `--set` (repeatable) sets any parameter by
address, e.g. the longest menu choices for a width check. The app is sandboxed, so the PNG lands
in its container's tmp folder, which is a **UUID** container
(`~/Library/Containers/<uuid>/Data/tmp/`), not one named after the bundle ID: use the path it
prints (`wrote <path>`). Copy the result to `/tmp/claude-ss/` with the other screenshots.

### Releasing the Mac app

`cd ios && fastlane mac beta` builds the Mac app with its plug-in and uploads it to TestFlight
(automatic signing with the App Store Connect key; the iOS lanes keep using `match`). The Mac app
has its own build numbers, but always the iOS app's version. The steps are in `notes/SHIPPING.md` ("Mac app
and plug-in").

## Ableton Live plug-in (VST3, `ios/VST3/`)

Live cannot host the Audio Unit (it lists no `aumi` plug-ins, and an AU has no MIDI out there), and Live merges
every MIDI channel to one when it routes MIDI between tracks. So this is a **VST3 instrument** that opens the
device's CoreMIDI port itself and sends straight to it, keeping all channels. The evidence, the measurements and
every decision are in `notes/RESEARCH.md` ("Ableton Live: MIDI out of a VST3 plug-in") and `notes/PLANS.md` ("op1
lfo hero in Ableton Live"). The user-facing page is `docs/live.html` (not linked from the home page until release).

What it is: the **Audio Unit's own parts, not a rewrite**, compiled into a static library by `build.sh`: the
engine (`LfoRenderCore`, which also resolves "auto"), the MIDI out (`LfoMidiOut`: port scan, timestamped direct send,
"a plug-in is sending"), the parameter list, presets and state migration, and the panel (`LfoPanelView`). They sit
behind a C interface (`OlfhCAPI.swift`, `olfh.h`), driven by a thin C++ shell on the Steinberg VST3 SDK (MIT,
v3.8.1, cloned into the ignored `build/vst3sdk`). The Logic and Live plug-ins cannot disagree, and both panels have
the same fields, menus (device with auto, presets, midi port) and status line.

| File | Role |
|---|---|
| `OlfhCAPI.swift`, `olfh.h` | the C interface: events in, MIDI out, the parameter list, presets, state, the port |
| `OlfhPanel.swift` | the shipping SwiftUI panel in an `NSHostingView`, answering the same `LfoPanelSource` as the AU's |
| `Source/OlfhPlugin.cpp` | processor, controller and view: no MIDI, device or state logic of its own |
| `build.sh`, `CMakeLists.txt`, `package.sh` | library, plug-in, and the signed (and notarized, with credentials) disk image |
| `harness.cpp`, `panel_smoke.mm` | host-less checks of the C interface, and the panel rendered off-screen to a PNG |

Rules, because some of them are not obvious:

- **Frozen at the first release**, like the AU: the VST3 class ids (in `OlfhPlugin.cpp`), the bundle identifier
  `com.andrewralon.op1-lfo-hero.vst3`, the parameter ids (= the engine's addresses, the same as the AU's), the state
  format (the AU's `fullState` content as JSON, `op1lfohero.port` included; the pre-release `olfh.port` and
  `olfh.deviceAuto` keys are migrated), preset order. Live sets store them.
- **The parameter list is `LfoParamDescriptors.all`** (`LfoParamNames.swift`): the AU's tree and the VST3 both read
  it. Never edit one side's copy. `LfoStateMigration.migrate` is the one state upgrade path. Names, strings,
  grouping and order are free; identifiers and addresses are not.
- **Swift 5 language mode** (`SWIFT_VERSION = 5.0`, as every shipping target), nonisolated by default. The library
  build matches; Swift 6 rejects `PluginPresence`.
- **Not `kDistributable`**: the processor and the controller share one engine (the panel draws its live state and
  sets its port), so they must run in one process.
- **The render thread never allocates, locks or waits**: `process()` packs the host's events into a buffer sized in
  the constructor (a null `packed` crashed the SDK validator once), reads the factory presets from tables built in
  the constructor, and calls `olfh_render` and `olfh_midi_send`, both `@_noLocks`. A call with **zero samples** still
  renders, so its parameter changes land. Port scans and presence posts run on `LfoMidiOut`'s timer. Never call
  `olfh_set` from `process()`.
- **Timestamp every send** (`LfoMidiSender` does: the buffer's host time plus each event's sample offset). Sending
  with timestamp 0 is quantised to the audio block (measured: up to 7.5 ms of jitter at a 1024 buffer). The USB
  driver honours a future timestamp.
- **One panel, two sources.** What a plug-in shows belongs in `LfoPanelView` and `LfoPanelSource`, answered by both
  the AU and `OlfhPanel.swift`; no host gets a control of its own. After touching the panel, render it from both:
  the Mac app's `--panel-snapshot` and `panel_smoke.mm`.
- **The version is the apps'**: `CMakeLists.txt` reads `MARKETING_VERSION` from the Xcode project (and stops if the
  targets disagree) and passes it to the class versions; `package.sh` names the image from the same number.
- **Do not rebuild the plug-in a running Live has loaded** into its own folder. `package.sh` builds in
  `build/cmake-dist` with the dev link off; a normal dev build (`build/cmake`) links itself into
  `~/Library/Audio/Plug-Ins/VST3`.

```bash
cd ios/VST3
./build.sh && cmake -S . -B build/cmake -G Xcode && cmake --build build/cmake --config Release --target Op1LfoHero
build/cmake/bin/Release/validator "build/cmake/VST3/Release/op1 lfo hero.vst3"     # expect: 47 tests passed
clang++ -std=c++17 harness.cpp build/libolfh.a -L/usr/lib/swift -Wl,-rpath,/usr/lib/swift -o build/harness && build/harness
./package.sh        # signed image; set NOTARY_PROFILE, or source ../fastlane/.env in a subshell, to notarize
```

Testing it in Live: **restart Live after every rebuild**; **clear any automation on the track first** (a stepped
"Device On" lane once looked like a bug); **turn the device's output "Track" switch off** in Live's MIDI ports (Live
and the plug-in would both write to it); the OP-1 can be read with `tools/midi/anymidi` only when sending to IAC (it
transmits nothing back; its own MIDI monitor screen is the proof of delivery). Live lists a plug-in's parameters for
automation only after "Configure" (touch a control in the panel); with 96 parameters its own strip starts empty and a
VST3 cannot draw there. `tools/midi/miditimes` and `futuresend` (built by `tools/midi/build.sh`) measure the timing
and timestamps.

## Python desktop app (`src/`)

```bash
source venv/bin/activate
python -m src.app
```

- `ui.py` — PyQt6 dark-theme UI (single file)
- `automation.py`, `clock.py`, `controller.py` — same role as the iOS `Engine/` files
- `server.py` — FastAPI/uvicorn WebSocket server backing `src/web/index.html` (mobile remote control)
- `app.py` — entry point; port auto-detection; CLI flags (`--debug`, `--no-device`)

## Visual style (shared across iOS and Python apps)

- Track colors are fixed and identical in both apps:
  - Track 1 = `#4477bb` (steel blue)
  - Track 2 = `#bb9933` (ochre)
  - Track 3 = `#848c94` (blue-gray)
  - Track 4 = `#ff6a00` (orange)
  - Track 5 = `#c25fa0` (magenta) — 6-channel devices only (TX-6 / TP-7)
  - Track 6 = `#3fb0a8` (teal) — 6-channel devices only
- Dark theme throughout — near-black backgrounds (iOS `Theme.swift`: `#111111` / `#1a1a1a` / `#2a2a2a`, with `#454545` reserved for borders that need more contrast)
- **All UI text is lowercase** — labels, button text, status messages (e.g. "scanning…", "tap to connect a device", "tempo mode:", window title "op1 lfo hero"). Match this in any new strings.
- Green (`#4ec94e`-ish) marks active/centered/selected state (e.g. pan knob indicator is green at dead-center, white/text-colored off-center).

## iOS UI scaling (`LayoutMetrics`)

All iOS dimensions are derived from a single `LayoutMetrics` struct defined at the top of `ContentView.swift`. **Never hardcode a point value in a leaf view.** Always add a property to `LayoutMetrics` and read it via `@Environment(\.metrics)`.

### Two-tier model

**Tier 1 — structural:** how the screen is divided into zones. Derived directly from `geo.size`.
- `tracksH` — height of the mixer row
- `transportColW` — width of the transport column (landscape only)
- `trackColW` — width of one track strip (`mixerWidth / 4`)
- `lfoH` — height of the LFO panel (remainder after tracks + transport + status bar)

**Tier 2 — content:** how elements fill their zone. Derived from Tier 1, never from `geo.size`.
- Track strip: `muteLabelFont`, `panKnobPortrait`, `panKnobLandscape`, `panHPad`, …
- LFO panel: `toggleBtnSize`, `scrubH`, `iconSize`, `pickerFont`, `waveformH`, …

### How to tune a value

Change one fraction in `LayoutMetrics` — it updates every device size at once. Common adjustments:

| Feels wrong | Property to change | Direction |
|---|---|---|
| Mute button text too small/big | `muteLabelFont` | adjust `0.09` multiplier |
| Pan knob too small in portrait | `panKnobPortrait` | adjust `0.30` (tracksH fraction) |
| Track/master toggle buttons too small | `toggleBtnSize` | adjust `0.18` (landscape) / `0.13` (portrait) fraction |
| Icons in control row too small | `iconSize` | adjust `0.08` (landscape) / `0.06` (portrait) fraction |
| ScrubValue / picker boxes too short | `scrubH` | adjust `0.14` (landscape) / `0.10` (portrait) fraction |
| Waveform too short in portrait | `waveformH` | adjust `0.18` (lfoH fraction) |
| Waveform section too tall in landscape | `landscapeWaveH` | adjust `0.47` (lfoH fraction) |
| Action column (repeat/1x/trash) too narrow | `actionColW` | adjust `1.4` (toggleBtnSize multiplier) |
| repeat/1x/trash/help/settings icons too small | `actionIconSize` | adjust `0.06` (iPad) / `0.04` (iPhone) fraction |

### Scaling UI elements using percentages instead of hardcoded values

Never hardcode a pt value. Instead, express it as a fraction of `screen.width` (or a Tier 1 dimension like `lfoH`) so it scales correctly across every device and orientation automatically — no `isIpad` branch needed.

#### What to scale (and what not to)

Scale **spacing and layout dimensions** — gaps between elements, padding, element sizes. These values need to feel proportionally correct relative to the overall layout, and a value tuned on one device will feel cramped or oversized on another.

Do **not** scale hairline borders or dividers. A `lineWidth: 1` border looks visually correct at 1pt on every device — scaling it to a percentage produces values like 3.5pt on iPad landscape, which is far too heavy. Keep 1pt strokes and dividers hardcoded.

#### How to convert a hardcoded pt value to a percentage

1. **Find the reference screen width** for the layout where the value looks correct:

   | Layout | Reference `screen.width` |
   |---|---|
   | iPhone portrait | ~390pt |
   | iPhone landscape | ~844pt |
   | iPad portrait | ~1024pt |
   | iPad landscape | ~1366pt |

2. **Divide** the target pt value by the reference width:
   ```
   percentage = target_pts / reference_screen_width
   ```
   Example: an 8pt gap that looks right in iPhone landscape → `8 / 844 ≈ 0.0095` → use `screen.width * 0.0095`

3. **Verify** on at least one other device size. Because the same percentage is used everywhere, an 8pt gap on iPhone landscape becomes ~10pt on iPad landscape — proportionally correct without any extra branches.

#### Standard gap reference

**6pt** is the validated visual distance between major UI elements or groups, for spacing between
*zones*. Use `screen.width * 0.015` (portrait) / `0.007` (landscape) — ~6pt on iPhone, ~10-15pt on
iPad.

`trackGapUnit` is **not** that constant, despite what this section used to claim. It is much
tighter, because it is applied three times per column boundary (each strip's own padding on both
sides plus the `HStack` spacing):

| Layout | Formula | iPhone | iPad |
|---|---|---|---|
| portrait | `screen.width * 0.005` | ~2pt | ~5pt |
| landscape | `screen.width * 0.0024` | ~2pt | ~3pt |

Read the value out of `LayoutMetrics` rather than from this table before doing arithmetic with it
— quoting the old 0.007 here made a layout bug look 4x worse than it was.

**Do not size text against `trackColW`.** It is the *nominal* column and subtracts none of those
gaps, so it overstates the real width by ~5%. `stripContentW` is what a strip's content actually
gets, and `faderColW` is what is left after the pan knob in landscape — see `volValueFont`, which
was clipping digits because it was derived from the column instead of the space they occupy.

### Rules

- The only allowed hardcoded point value is `max(..., 44)` to enforce Apple's minimum touch target. Everything else is a fraction.
- `isLandscape` and `isIpad` are the only boolean branches permitted — use them to choose which Tier 1 formula applies, not to pick between two pixel values.
- New views: add needed Tier 2 properties to `LayoutMetrics`, then read `@Environment(\.metrics) private var m` in the view. Do not reach for `@Environment(\.horizontalSizeClass)` or `isPad ? x : y`.

## Notes workflow (`notes/`)

- `FEATURES.md` — iOS backlog: `## To fix` / `## Later (or not possible)` / `## Done`, each item prefixed with a severity (`HIGH`/`MED`/`LOW`)
- `FEATURES_PYTHON.md` — same structure, for the Python app
- `RESEARCH.md` — empirical MIDI protocol findings (e.g. why certain OP-1 tempo modes are indistinguishable over MIDI)
- `SHIPPING.md` — the checklist for every App Store release (version numbers, what goes stale, fastlane lanes). Copy it into a scratch plan per release.

When a task originates from one of these files, check the box (`- [ ]` → `- [x]`) and move the item under `## Done` as part of the same change — don't leave completed items unchecked.

## Device reports (`docs/mapper/`, `notes/DEVICE_REPORTS/`)

Supporting a device needs measurements from the hardware itself — reading the published MIDI
reference has repeatedly produced wrong answers. `docs/mapper/` is a crowdsourcing page published on
GitHub Pages (`https://andrewralon.github.io/op1-lfo-hero/mapper/`) that walks someone who owns a
device through recording what it sends, and produces a JSON report.

| File | Role |
|---|---|
| `docs/mapper/steps.js` | **canonical capture step list** — the single source of truth |
| `docs/mapper/index.html` + `mapper.js` | guided wizard: identity → guided capture → opt-in send tests → JSON download |
| `docs/mapper/manual.html` | the same steps as instructions for an off-the-shelf MIDI monitor |
| `.github/ISSUE_TEMPLATE/device-report.yml` | optional structured intake; most reports arrive as an op-forums DM to `andrewralon` |
| `notes/DEVICE_REPORTS/` | submitted reports, kept verbatim |
| `notes/OUTREACH.md` | copy-paste templates for asking people to run it |
| `scripts/report_to_profile.py` | turns a report into a **draft** device profile literal |
| `tools/mapper/selftest.js` | `node tools/mapper/selftest.js` — no browser or hardware needed |

Rules when touching this:

- **Both pages render `steps.js`.** Never add a step to one page only — they must stay in lockstep,
  or one decoding effort can't cover both submission paths.
- **Safari has never shipped Web MIDI**, on macOS or iOS, so the mapper cannot be universal.
  `manual.html` is not optional polish; it is the only path for Safari users, and the mapper's
  no-Web-MIDI screen links to it.
- **The send tests can damage a stranger's device.** They are opt-in behind a checkbox, only ever
  replay CCs the device itself just transmitted, never send CC 14 (record arm), never send CC 120
  unless that device's own mute used it, and send exactly one `0xFC` (a second stop rewinds a
  TP-7). `selftest.js` asserts all of this — keep it passing.
- **Pages builds from `main`.** The mapper is unreachable from a branch. Test locally with
  `python3 -m http.server` from `docs/` — `localhost` is a secure context, so Web MIDI and the
  SysEx prompt both work there.
- **A step can be revisited, so nothing may append blindly.** The back button makes every earlier
  step reachable. Route every write into `report.captures` through `storeCapture()`, which finds an
  existing answer via `captureIndexFor()` and replaces it. Match on `stepId` **and** `track` — every
  track of a per-track step shares one `stepId`, so matching on that alone shows track 1's capture
  on track 2 and then overwrites it. `repeat` steps (freeform) are the one exception and accumulate.
- **The session autosaves to `localStorage`** (`op1lfohero.mapper.session.v1`) and is offered back
  on the next visit. It is same-origin and never transmitted, so "nothing is uploaded" still holds
  — keep it that way. On quota exhaustion the saved copy drops `raw` and keeps `analysis`; the
  in-memory report and the download always keep every byte.
- **`#navBack` needs its own `[hidden]` rule.** An id selector outranks the browser's
  `[hidden]{display:none}`, so any id-selector `display:` here must be paired with
  `#thing[hidden] { display: none }` or the element ignores `hidden` entirely.
- `analysis.primary` in a report is a *guess*. Honour `confidence: "low"` and `ambiguous: true`
  rather than writing a profile straight from it.
- `report_to_profile.py` emits a **draft**. It exits non-zero with a `BLOCKERS` block when a device
  cannot be expressed, and it never invents transport ops — it lists what each button *transmitted*
  and leaves what to *send* to a human, because guessing there is the destructive kind of wrong.

## Known iOS crash: List inside sheet on iPad

Never use `List` inside a `NavigationStack` inside a `.sheet` (or `.fullScreenCover`). On iPad, the UIKit focus system recursively traverses `UITableView` focus containers and hits an assertion, crashing the app (and sometimes Springboard). This has bitten us twice.

**Fix:** replace `List { ... }` with `ScrollView { VStack { ... } }`. Style section headers manually with `Text(...).font(.subheadline)` and `Divider()`. See `HelpView`, `DevicePickerView`, and `SettingsView` in `ContentView.swift` for examples.

## MIDI cannot be tested in the simulator

The iOS Simulator has **no MIDI at all**. Verified by probing CoreMIDI from a test running in
the simulator with a TP-7 attached to the host Mac and visible to it:

```
MIDIGetNumberOfDestinations() = 0
MIDIGetNumberOfSources()      = 0
```

It does not bridge the host's USB MIDI devices, and it has no Bluetooth radio. So the simulator
can verify layout, navigation and anything that reads a `DeviceProfile` — but never that bytes
reach a device.

Anything involving real MIDI has to run on physical hardware:

| | |
|---|---|
| `iPad Pro Dawg` (iPad8,9) | **USB-C** — connects the OP-1 / TX-6 / TP-7 directly |
| `iPhone Dawg` (iPhone12,3) | Lightning — needs an adapter for USB MIDI, or use BLE |

For byte-level verification without hardware, use `RecordingDestination` in the unit tests: it
implements `MidiDestination` and records the exact wire bytes. That is how the OP-1 golden byte
table works.

### Confirming delivery to real hardware

Nothing can observe the bytes the app sends to a physical device: a CoreMIDI client only sees
what the device *transmits*, and the OP-1 Field (USB and BLE, every mode tested) transmits no CC
and echoes none of what it receives. An earlier on-device listener test assumed an echo and could
never pass; it was removed (see "Hardware findings — OP-1 Field transmit behavior" in
`notes/RESEARCH.md`).

So delivery is confirmed by watching the device react. Use `notes/HARDWARE_CHECKLIST.md` for the
OP-1 pass and the `tools/midi/` probes (below) to send from a Mac. `mirrorsIncomingCC` is `false`
for all three devices — do not assume any of them reports state back.

## Screenshots and simulator testing

All testing/Xcode/simulator screenshots go in `/tmp/claude-ss/`. Create the directory if it doesn't exist (`mkdir -p /tmp/claude-ss`) before writing. Use this path in `xcrun simctl io` commands, UITest screenshot saves, and any other screenshot output.

### UITest patterns

Use XCUITest (not `cliclick` coordinate math) to drive the simulator — accessibility identifiers make taps reliable across device sizes.

**Known accessibility identifiers:**
- `helpButton` — opens HelpView sheet
- `settingsButton` — opens SettingsView sheet
- `deviceOverridePicker` — device selection segmented control in SettingsView
- `panKnob1` … `panKnob<n>` — per-track pan knob (absent on devices with `caps.hasPan == false`)
- `paramPicker` — parameter CompactPicker button
- `wavePicker` — wave shape CompactPicker button
- `track1Button` … `track<n>Button` — track toggle buttons (4 on the OP-1, 6 on the TX-6/TP-7)
- `masterButton` — master track toggle button
- `previewButton` — preview (P) toggle button
- `repeatButton` — looping LFO start button (↻)
- `oneShotButton` — one-shot LFO start button (→|)
- `trashButton` — delete all chips button
- `tourCard`, `tourTitle`, `tourCounter` — first-run tutorial hint card, its title and its `n/total` counter
- `tourSkipButton` (top right) / `tourLaterButton` / `tourBackButton` / `tourNextButton` (bottom row) — the card's buttons (`tourNextButton` reads "next", or "done" on the last step; `tourBackButton` is disabled on the first)
- `replayTourFromHelp` (help) — the "start tutorial" button, the first item in the help sheet; restarts the tutorial at step 1. `versionLabel` — the app version at the top left of the help sheet (not settings)
- `muteButton1` … `muteButton<n>` — mute pads; `value` is `muted` / `unmuted`

**Reset app state in UITests** — pass `--uitest-reset` as a launch argument to clear UserDefaults before the test. It also marks the first-run tutorial done, because the tutorial's overlay swallows every tap — **every UI test must pass `--uitest-reset`** (or `--uitest-tour` to test the tutorial itself), including tests that otherwise want no setup. Add `--uitest-profile <id>` (`op1` / `tx6` / `tp7`) to pin the device, so 6-track layouts can be tested with no hardware attached:
```swift
app.launchArguments = ["--uitest-reset", "--uitest-profile", "tx6"]
app.launch()
```

**Spoof a connection for screenshots and previews** with `--uitest-spoof-connected`: the simulator has no Bluetooth, so the status bar would read a yellow "bluetooth off". The flag makes it read a green `<device> (ble)` for the pinned `--uitest-profile` (default OP-1 Field). Display only — no transport is touched.

**Segmented controls in the settings sheet** need settling: a tap made while the sheet is still animating in is silently dropped by UIKit. Tap, verify `isSelected`, and retry — see `selectDevice` in `MultiDeviceUITests`.

**Run specific tests from the command line:**
```bash
cd ios
xcodebuild test \
  -project op1-lfo-hero.xcodeproj \
  -scheme op1-lfo-hero \
  -destination 'id=<simulator-udid>' \
  -only-testing:op1-lfo-heroUITests/HelpSettingsUITests/testHelpModalOpensAndDismisses
```

**Taking screenshots inside a UITest:**
```swift
// Portrait — direct write is fine
let raw = XCUIScreen.main.screenshot()
try raw.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/claude-ss/my_screen.png"))

// Landscape — use Snapshot.fixLandscapeOrientation to bake in orientation metadata
// (requires @MainActor on the test method)
let raw = XCUIScreen.main.screenshot()
let image = Snapshot.fixLandscapeOrientation(image: raw.image)
try image.pngData()?.write(to: URL(fileURLWithPath: "/tmp/claude-ss/my_screen.png"))
```

**Find the booted simulator UDID:**
```bash
xcrun simctl list devices available | grep Booted
# or pick any available iPhone:
xcrun simctl list devices available | grep iPhone
```

### App Store screenshots and previews — the standard way

Capture at each device's **native** resolution, and fill every slot App Store Connect requires.
`ios/fastlane/capture_screenshots.sh` does all of it: three simulators, size-checked, then it
replaces `ios/fastlane/screenshots/en-US/` (never a half-updated set). Look at every image in
`/tmp/claude-ss/` afterwards, then `cd ios && fastlane upload_media overwrite:false`.

**Mac App Store screenshots:** `ios/fastlane/capture_mac_screenshots.sh` makes the same six shots
from the Mac app at 2560×1600 (16:10) into `ios/fastlane/screenshots_mac/en-US/`, kept apart from
the iOS set. The Mac app has no UI tests, so each shot is a launch with flags (`--uitest-demo-lfos`
starts the two LFOs, `--uitest-open help|settings|devices`); the window is captured by id, so nothing takes
the focus, but the screen must be awake. It overwrites the Mac app's own saved settings, as the iOS
tests do in the simulator.

| Slot (App Store Connect name) | Simulator | Pixels | Set |
|---|---|---|---|
| iPhone Dynamic Island (medium) — **required** | `iPhone 17` | 1206×2622 | `APP_IPHONE_61` |
| iPhone Face ID (large) — required unless a Dynamic Island (large) set is given | `iPhone 13 Pro Max Screenshots` | 1284×2778 | `APP_IPHONE_65` |
| iPad 13" — **required** | `iPad Pro 13-inch Screenshots` | 2064×2752 | `APP_IPAD_PRO_3GEN_129` |

The two custom-named simulators are plain clones with those names, created once per machine:

```bash
xcrun simctl create "iPhone 13 Pro Max Screenshots" "iPhone 13 Pro Max"   # 1284x2778
xcrun simctl create "iPad Pro 13-inch Screenshots"  "iPad Pro 13-inch (M5)" # 2064x2752
```

Learned the hard way on 1.1.0:

- **Filling only the 6.5" slot is not enough.** The iPhone tab shows the medium slot, which stays
  greyed ("Using Existing Assets", 0 of 10) until it has uploads of its own.
- **The file name prefix is the device set** for previews: `IPHONE_61_preview_1.mov` (886×1920),
  `IPHONE_65_preview_1.mov` (886×1920), `IPAD_PRO_3GEN_129_preview_1.mov` (1200×1600).
  Record the iPhone one on the iPhone 17 and the iPad one on the 13" iPad simulator.
- **`overwrite_preview_videos` deletes the previews in EVERY device set**, not just the ones you
  have files for, and Apple then reprocesses all of them (up to 24 hours). Always pass
  `overwrite:false` unless you mean it; deliver then skips any file whose checksum is already there.
- **A poster-frame error after a preview upload is expected.** deliver sets the poster frame as soon
  as `videoUrl` is non-nil, but App Store Connect returns `""` while the video is processing, and
  rejects the update ("Asset Not in Complete state! can't update Image!"). `assetDeliveryState` reads
  `COMPLETE` as soon as the upload ends, which is not "processed". The lanes in `Fastfile` treat
  exactly that error as a warning; pick the poster frame in the web UI once processing finishes.
  An empty cloud tile in the UI during that time is normal.
- **Screenshots are replaced on every upload** (`sync_screenshots` + `overwrite_screenshots`), so the
  `screenshots/en-US` folder must always hold *all* the sets, which is what the script produces.
- `fastlane upload_screenshots` also uploads previews (it cannot skip them); prefer `upload_media`.
- Preview videos are large and gitignored (`ios/fastlane/app_previews/**/*.mov`); keep them local.

### App Store Preview video recording

App Store Connect wants 15-30 s, max 30 fps, H.264, and 886x1920 portrait for the large iPhone sizes. `simctl` records the simulator's native 1284x2778 and starts before the app does, so trim and rescale with ffmpeg afterwards (add a silent AAC track, as the earlier previews have):

```bash
ffmpeg -ss <main ui appears> -to <last change + ~4.5s> -i preview.mov \
  -f lavfi -i anullsrc=channel_layout=stereo:sample_rate=44100 -map 0:v -map 1:a -shortest \
  -vf "scale=886:1920:flags=lanczos,fps=30,format=yuv420p" -c:v libx264 -profile:v high -level 4.0 \
  -b:v 10M -maxrate 12M -bufsize 20M -movflags +faststart -c:a aac -b:a 256k out.mov
```

`ffmpeg -vf "select='gt(scene,0.01)',showinfo"` lists scene-change times, which find the cut points. `AppPreviewUITests` has a `pace` constant for slowing the whole demo down.

Use `--codec h264` (not the default HEVC) and stop with SIGINT so the file is properly finalized:

```bash
# Terminal 1: start recording (manually rotate iPad simulator to landscape first)
xcrun simctl io <udid> recordVideo --codec h264 /tmp/claude-ss/preview.mov

# Terminal 2: run the demo test
cd ios && xcodebuild test \
  -project op1-lfo-hero.xcodeproj \
  -scheme op1-lfo-hero \
  -destination 'id=<udid>' \
  -only-testing:op1-lfo-heroUITests/AppPreviewUITests/testAppPreviewDemo

# Back in Terminal 1: press Ctrl+C (SIGINT) to finalize. Do NOT use kill/SIGTERM — it corrupts the file.
```

**Important:** Do NOT use `XCUIDevice.shared.orientation` inside the demo test — it causes the video to record in portrait dimensions with rotated content. Instead, rotate the simulator manually via the Hardware menu before starting the recording.

### Landscape screenshots

`XCUIScreen.main.screenshot()` always captures raw portrait pixel buffers — landscape content comes out sideways unless you fix the orientation. The UITests use `Snapshot.fixLandscapeOrientation()` (from `SnapshotHelper.swift`) to re-render the image correctly via `UIGraphicsImageRenderer`. No `sips --rotate` step needed.

Run the `testLandscapeLayout` UITest to get a correctly-oriented landscape PNG:
```bash
cd ios
xcodebuild test \
  -project op1-lfo-hero.xcodeproj \
  -scheme op1-lfo-hero \
  -destination 'id=<simulator-udid>' \
  -only-testing:op1-lfo-heroUITests/HelpSettingsUITests/testLandscapeLayout
```

The PNG is written directly to `/tmp/claude-ss/landscape_<DeviceName>.png` in the correct landscape orientation.

**Find simulator UDIDs:**
```bash
xcrun simctl list devices available | grep -E "(iPad|iPhone)"
```

### Deploying to a physical device

`xcodebuild build` compiles the `.app` into DerivedData but does **not** install it on a physical device. Always follow with an explicit install step:

```bash
# 1. Build
cd ios
xcodebuild \
  -project op1-lfo-hero.xcodeproj \
  -scheme op1-lfo-hero \
  -destination 'id=<device-id>' \
  -configuration Debug \
  build

# 2. Install
xcrun devicectl device install app \
  --device <device-id> \
  ~/Library/Developer/Xcode/DerivedData/op1-lfo-hero-*/Build/Products/Debug-iphoneos/op1-lfo-hero.app
```

**Find physical device IDs** (format used by both xcodebuild and devicectl install):
```bash
xcrun xctrace list devices 2>&1 | grep -E "(iPad|iPhone)"
```

**`devicectl install` will happily ship a stale binary.** It installs whatever is in DerivedData,
so if the build failed the install still reports `App installed:` — with the *previous* build. A
locked device produces exactly this:

```
error: Timed out waiting for all destinations matching the provided destination specifier
       iPhone Dawg may need to be unlocked
```

Always confirm `** BUILD SUCCEEDED **` before installing. To be certain the binary is new:

```bash
ls -l ~/Library/Developer/Xcode/DerivedData/op1-lfo-hero-*/Build/Products/Debug-iphoneos/op1-lfo-hero.app/op1-lfo-hero
```

## Running the tests

Unit tests only (fast — the whole suite is well under a second):

```bash
cd ios
xcodebuild test \
  -project op1-lfo-hero.xcodeproj \
  -scheme op1-lfo-hero \
  -destination 'id=<simulator-udid>' \
  -only-testing:op1-lfo-heroTests 2>&1 | grep -E "error:|Executed .* tests"
```

The same test files also run **on the Mac** (`op1-lfo-heroMacTests`, hosted by the Mac app, in the
`op1-lfo-hero-mac` scheme), which is where the `#if os(macOS)` branches and macOS framework
behaviour get tested. Run both after touching shared code:

```bash
xcodebuild test -project op1-lfo-hero.xcodeproj -scheme op1-lfo-hero-mac \
  -destination 'platform=macOS,arch=arm64' -only-testing:op1-lfo-heroMacTests 2>&1 | grep -E "error:|Executed .* tests"
```

Text that names a gesture differs by platform ("tap" / "click", `GestureWord`): compare against
`"\(GestureWord.tap) …"` in a test, not a literal.

**A launch failure is not a test failure — just rerun.** This appears intermittently and has
nothing to do with the code:

```
Simulator device failed to launch com.andrewralon.op1-lfo-hero
Application failed preflight checks … RequestDenied … Busy
```

It usually succeeds on the next attempt. Don't start editing tests over it; check for real
`error:` lines first — a genuine failure names a file, a line and an assertion.

## Hardware MIDI probes (`tools/midi/`)

Standalone Swift tools for measuring what a device actually does, since the simulator has no MIDI
and by-ear testing has repeatedly produced wrong conclusions. `./build.sh` compiles them all. See
`tools/midi/README.md` for the full list and the traps.

Before running anything that measures:

- The TP-7 must be in **`sync`** mode and its **tape rolling** — it transmits clock only while
  moving, and `off`/`cue` transmit nothing at all while still *receiving* CC, which looks exactly
  like broken hardware.
- To prove a receive path works independently of all that, use **`ctrl`** mode and press buttons:
  it transmits unconditionally. (It also refuses incoming MIDI, so it cannot be used for control.)
- `./mididiag` first if anything looks wrong. Unplugging leaves stale same-named endpoints behind,
  and binding to one is indistinguishable from a device that has stopped transmitting.

## MIDI reference

CC mapping, transport messages, and the OP-1 MIDI spec link are documented in `README.md` — refer there rather than duplicating the tables here.
