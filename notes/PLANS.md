# Plans

Planning documents, newest first. Each carries its status, because a plan written before hardware
testing records what was *assumed* — not what the code does.

| plan | status |
|---|---|
| op1 lfo hero as an Audio Unit (AUv3 MIDI effect), **release 1.2.0** | ✅ **released 2026-12-07** (both approved): 1.2.0 ships four things in one App Store record: the iOS app, the iOS plug-in, the Mac app (new: the full app) and the Mac plug-in (✅ passed in Logic 2026-12-01). See the tracker at the top of the plan |
| op1 lfo hero in Ableton Live (VST3 / Max for Live) | 🟡 **experiment run 2026-12-02**: the Audio Unit cannot work in Live; a VST3 instrument's MIDI reaches a hardware port but **loses its channels** (result below); decision pending |
| OP-1 tape level, master EQ, sustain, pitch bend | 🟢 **built** (2026-10-23) — unit-tested, all four measured on an OP-1 from a Mac; not yet driven from the app on the iPad (`HARDWARE_CHECKLIST.md`) |
| TX-6 FX I / FX II transport buttons | 🟡 **deferred** — not built; open questions below |
| Volume digits clipped in landscape | ✅ **shipped** |
| Multi-device support (OP-1 / TX-6 / TP-7) | ⚠️ **superseded** — several assumptions proved wrong; see its banner |

For what the code actually does, read these instead:

1. `ios/Sources/Engine/DeviceProfiles.swift` — the device profiles as they are
2. `RESEARCH.md` — measured hardware behaviour, including corrections to TE's own references
3. `FIELD_DEVICE_SUPPORT.md` — what is done and what is untested
4. `../tools/midi/` — the probes that produced the measurements

---

# op1 lfo hero as an Audio Unit (AUv3 MIDI effect)

> 🟡 **In progress — started 2026-11-27** on `feature/auv3-plugin`, in the worktree
> `~/Repos/op1-lfo-hero-auv3`. That keeps it out of GitHub Desktop's way. Each step is tagged 🤖
> (Claude does it unattended) or 🙋 (needs your hands, eyes or accounts). Claude does every 🤖
> step it can reach, and stops only at a 🙋 gate.

## Release 1.2.0: tracker (start here)

Decided 2026-12-01: **1.2.0 ships four things**, all in the one App Store record (universal
purchase: one listing, one purchase), and **iOS and Mac always carry the same version number**.

| | app | plug-in |
|---|---|---|
| **iOS / iPadOS build** | the app (shipped, 1.1.1 is live) | the iOS plug-in, embedded in the app: built, **untested on the iPad** (B) |
| **macOS build** | the Mac app becomes **the full app** (A): today it is only the Logic setup page | the Mac plug-in, embedded in the Mac app: ✅ **done**, passed in Logic 2026-12-01 |

**Released 2026-12-07.** Next: the Ableton Live plug-in (V7, L1-L5), which was not part of 1.2.0. Track A done (A7 hands-on 2026-12-02).

| track | what | status |
|---|---|---|
| — | Mac plug-in: panel controls, lfo clock (project / fixed / multiplier), signature, saved-state migration, tempo and undrivable params left out | ✅ PR #7 merged into `feature/auv3-plugin` 2026-12-01; Logic checks 1-9 passed |
| — | versions synced at 1.2.0 (every target, plug-in integer 66048) | ✅ `23a0f7e`, on `feature/mac-universal-purchase`; goes into `feature/auv3-plugin` with the next PR |
| A | the full Mac app (phase 8) | ✅ A1-A7 done: the whole app runs as a native Mac app (menus, sheets, wording), MIDI over USB and Bluetooth checked on the OP-1, Logic steps and preview in the Help menu, warns when the plug-in drives the same device; tests run on the Mac; Mac screenshots made |
| B | the iOS plug-in on the iPad (2.7, 3.1, 3.3, 7.1's iOS help) | ☐ needs a host (B1) |
| C | release: App Store Connect, screenshots, TestFlight, submit (phase 7, `SHIPPING.md` 8) | 🟡 C1-C3 done (macOS 1.2.0 is on the record, unsubmitted); C4 onwards once A and B are far enough along |

Order: A and B can overlap (B mostly waits on you); C3 onwards waits for both, because both
platforms submit 1.2.0 together. Branches: work continues on `feature/mac-universal-purchase`,
merged into `feature/auv3-plugin` by PR; `feature/auv3-plugin` goes to `main` (PR #6) at release.
**Merging to `main` publishes `docs/`** (GitHub Pages), so the support and home pages change then.

### A. The full Mac app (details in phase 8)

- [x] A1 🤖 Decision D7 (native SwiftUI) and a first build: the app's `Sources/` (all but
      `LFOHeroApp.swift`) compiled into `OP1LFOHeroMac`. Done 2026-12-01:
      - Fewer real changes than the ~40 counted: `Sources/UI/Platform.swift` holds the
        cross-platform names (`PlatformView`, `PlatformFont`, `decimalPadKeyboard()`,
        `inlineNavigationTitle()`, `.sheetLeading` / `.sheetDone`, `fullScreenCoverOrSheet`); size
        classes exist on macOS, so the Mac window just sets `horizontalSizeClass = .regular` and
        every iPad branch applies. The touch observer and on-deck marker got AppKit twins (a local
        mouse-down monitor, a pass-through `NSView`). Background/foreground observers stay iOS-only
        (a Mac app is never suspended).
      - `AppRootView` (main screen, splash, then the tutorial) is shared by both apps.
      - Bluetooth: usage string and `com.apple.security.device.bluetooth` added now, so the first
        launch can't crash; A3 still has to prove BLE MIDI works.
      - The Mac app's first window is now the app; "logic pro setup" and "plug-in preview" are
        still windows of their own (A4).
      - iOS unaffected: 371 unit tests, the tutorial and help/settings UI tests pass.
      Found on the first run, for later steps: the status bar lists the Mac's network MIDI sessions ("akai network - …") as if
      they were devices (A3); SwiftUI reopens whichever window was open at the last quit, so
      quitting with only the preview open brings back only the preview, and the preview is not
      in the Window menu (A4).
- [x] A2 🤖 A Mac layout: `LayoutMetrics` from the window's size (a resizable window with a
      minimum size, landscape-like), mouse and keyboard instead of touch (hover, scroll, menus in
      place of full-screen sheets), the tutorial and help sheets as Mac windows or sheets.
      Done 2026-12-01:
      - The main screen at 1000×672 (the minimum) and 1500×782 matches the iPad landscape layout
        (compared with `testLandscapeLayout` on the 13" iPad): no layout change was needed. The
        volume digits either side of the fader are the iPad's design, not a bug (A1's note was
        wrong).
      - Help and settings open from the Mac menus: **settings… (⌘,)** in the app menu, **op1 lfo
        hero help (⌘?)** in Help, beside "use it in logic pro…" and "preview the plug-in" (so the
        preview is reachable again; A4 still has the window-restoration fix). Their state moved
        to `AppState.showHelp` / `showSettings`; `--uitest-open help|settings` opens one at launch.
      - Sheets on the Mac: the version sits left of "done" (Mac sheets show no top-left items);
        the icon art moved to `SharedAssets.xcassets`, in both apps (it was blank on the Mac, in
        the sheets and the splash).
      - Wording: help, tutorial and status text say "click" / "double-click" / "click and hold" on
        the Mac (`GestureWord` in `Models.swift`); iOS text unchanged.
      - The tutorial on the Mac (2026-12-02): spotlight and cards land right at steps 1, 3, 10
        and 17; `--uitest-tour-step <n>` starts it at step n, for screenshots.
      - iOS: 371 unit tests, the tutorial (6), help/settings (10) and multi-device (22) UI tests
        pass. (The UI test runner can't start while the Mac's screen is locked: "Timed out while
        loading Accessibility". Not a test failure.)
      Moved to A7's fixes, after the hands-on: scroll wheel on the knobs, faders and value boxes,
      as the plug-in has.
- [x] A3 🤖 MIDI on the Mac: USB via CoreMIDI (works in the sandbox, measured from the plug-in);
      Bluetooth MIDI needs the `com.apple.security.device.bluetooth` entitlement and a usage
      string. Clock master and slave as on iOS. Done 2026-12-02, without hardware:
      - USB send path measured with `tools/midi/fakedevice` (a virtual port named "OP-1 loopback
        test"): the Mac app connected by itself, the status bar read "op-1 loopback test (usb)",
        and it sent clock at exactly its 100.00 bpm; nothing else unprompted, as on iOS.
      - The status bar no longer names other apps' virtual ports ("akai network - midi") as
        found devices: on the Mac an endpoint with no device behind it is skipped there (still
        offered in the device picker). iOS unchanged.
      - Bluetooth: with the entitlement and usage string, the app scans ("scanning…") in the
        sandbox.
      **To A7 (needs the OP-1):** clock in (the app following the device), LFO CCs reaching it,
        BLE MIDI connecting, the device picker. Same CoreMIDI/CoreBluetooth code as iOS, so the
        risk is low; the checks couldn't be automated without taking over the screen (the
        settings are in the keychain, and a background-launched app shows no windows to
        accessibility).
- [x] A4 🤖 The Logic setup page and the panel preview move into the app's menus (e.g. Help →
      "use it in logic pro"); launching the app still registers the plug-in. Done 2026-12-02:
      both are under Help (added in A2). SwiftUI reopens only the windows open at the last quit,
      so a secondary window that opens at launch without the main window now brings the main
      window too (`bringsBackMainWindowAtLaunch`). Tested: preview opened from Help, main window
      closed, quit, relaunch → both windows.
- [x] A5 🤖 Guard: the app and the plug-in must not both drive the same device (duplicate CCs,
      two clocks). At least a warning; design in phase 8. Done 2026-12-02 (`PluginPresence`):
      while its host plays and a slot has sent, the plug-in posts a Darwin notification once a
      second, named per device (`…plugin-sending.op1`); the app (Mac and iOS) shows a yellow
      "· the plug-in is also sending to the <device>" in its status bar while connected to that
      device, for 3 s after the last post. No App Group or signing change. Help explains it.
      Measured: the app side end to end (`notifyutil -p` as the plug-in, the fake OP-1 connected):
      the warning shows, and goes ~3 s after the posts stop. **To A7:** that the sandboxed
      plug-in in Logic may post (Logic playing + the app open).
- [x] A6 🤖 Tests: the unit tests also run for the Mac target where they touch shared code;
      Mac screenshots (16:10) generated, as `capture_screenshots.sh` does for iOS. Done 2026-12-02:
      - `op1-lfo-heroMacTests`: the same 9 test files, hosted by the Mac app, in the Mac scheme.
        372 pass on the Mac (one needed the "click" wording) and on iOS.
      - `ios/fastlane/capture_mac_screenshots.sh`: the six shots of the iOS set at 2560×1600 into
        `ios/fastlane/screenshots_mac/en-US/` (main, LFOs, help, settings, TX-6, TP-7), using
        `--uitest-demo-lfos` in place of taps. Looked at: all six right. Uploading is C5.
- [x] A7 🙋 Hands-on on the Mac with the OP-1, done 2026-12-02 (TX-6 / TP-7 skipped: same code
      as iOS). Passed: USB and Bluetooth connect, the device picker, LFOs, mixer, clock both ways
      (app leads in midi sync, OP-1 leads in beat match), the A5 warning with Logic playing the
      plug-in on the OP-1, the tutorial, help, settings, ⌘, and ⌘?, the Help menu windows.
      Fixed from it:
      - Mac sheets (device picker, help, settings) had a grey bar along the bottom with a blue
        "done": now a title bar of their own, centred title, round ✕ at the top right (Escape
        closes), the version at its left in help (`sheetTitleBar` in `Platform.swift`; iOS keeps
        its navigation bar and "done"). `--uitest-open devices` opens the device picker.
      - "disconnect" (both platforms): white on a red capsule, centred.
      - Help menu items and windows renamed "logic pro plug-in setup" / "logic pro plug-in
        preview".
      - Mac screenshots 03/04 recaptured with the new sheets.
      Not a bug: play/stop do nothing while the OP-1 is in beat match. The app sends MIDI Start /
      Continue / Stop, which the OP-1 obeys only in midi sync (HARDWARE_CHECKLIST, 2026-10-16;
      iOS the same); the arrows are CC 82/83, which work in every mode. The OP-1 has no known
      play/stop CC. Open question for the user: grey out play/stop in beat match.
      Scroll wheel on knobs/faders: not missed, left out for now.

### B. The iOS plug-in on the iPad

- [ ] B1 🙋 Pick a host. **Logic Pro for iPad**: 1 month free, then $4.99/month or $49/year (US);
      needs iPadOS 26 and an A12 or later (iPad Pro Dawg, iPad8,9, is an A12Z: fine on iPadOS 26).
      **AUM** (Kymatica): about $20.99 once, hosts AUv3 MIDI effects with its own transport.
      Logic for iPad is the one the support page and reviewers will think of; AUM tests the
      "no host transport" path (`when stopped = free-run`).
- [x] B2 🙋 3.1 / 3.3 with Claude's click-by-click steps (checked against the host's current
      guide first): the plug-in loads, the panel fits the iPad, the OP-1 moves, a saved project
      reopens, automation records. 2.7's iPad panel screenshots.
      Done 2026-12-05 in Logic Pro for iPad (B1: Logic, the free month) on the iPad Pro with an
      OP-1: loads, drives the OP-1, "?" steps, save and reopen. Found and fixed: the iOS extension
      may send CoreMIDI to a USB device, so it sends directly as the Mac's does (External
      Instrument destination none); a wide layout for Logic iPad's short strip (~1194x270).
      Automation not re-tested on the iPad (same engine as the Mac, where it passed). A shrill
      sound from the OP-1 was one damaged Logic track (gone on a new track). Left for later: the
      panel takes seconds to redraw on open or resize (FEATURES.md, LOW).
- [ ] B3 🤖 Fixes from B2; the iOS in-app help gets a "use it as a plug-in" entry (7.1).

### C. Release 1.2.0 (phase 7, `SHIPPING.md` sections 1-8)

- [x] C1 🤖 Developer portal: App ID `com.andrewralon.op1-lfo-hero.au` registered (API, 2026-12-01).
- [x] C2 🤖 `fastlane ios certs`: the `.au` development and App Store profiles are in match.
- [x] C3 🤖 App Store Connect: add the **macOS** platform to the record, version **1.2.0** (no
      submission; invisible until submitted). Can be done any time. Done 2026-12-02 (API): macOS
      1.2.0 "Prepare for Submission"; the iOS versions unchanged.
- [x] C4 🙋 Pricing and Availability: turn **off** "iPhone and iPad apps on Apple silicon Macs"
      (a Mac must never get the iPad build: a second copy of the plug-in codes).
      Done 2026-12-05. App Store Connect notes that once the macOS version is approved, the iOS
      app is no longer offered to Mac users anyway; until then, new Mac customers cannot get 1.1.1
      (existing installs stay).
- [x] C5 🤖 Versions (done: 1.2.0 everywhere), "What's New" for both platforms, the macOS
      description and keywords, `docs/index.html` ("what's new in 1.2.0", the Mac), the support
      page for the Mac app, the reviewer notes (Help → "logic pro plug-in setup" / "logic pro plug-in preview"; with a
      full Mac app, lead with the app).
      Drafted 2026-12-05: iOS text in `ios/fastlane/metadata/`, macOS text in
      `ios/fastlane/metadata_mac/` (description, what's new, keywords, promo; reviewer notes in the
      gitignored `review_information/` of each), `docs/index.html` and `docs/support.html` (Logic on
      Mac and iPad, the TP-7 freeze as a known issue). Upload: `fastlane ios metadata` /
      `fastlane mac metadata` (new lanes; no binary, no screenshots, no submission). Uploaded 2026-12-05, precheck clean on
      both. The Mac version takes no "What's New" (Apple: first version on the platform); its
      `release_notes.txt` is for 1.2.1.
- [x] C6 🤖 Screenshots: iOS as usual (does the plug-in need one?), Mac 16:10: the app, and Logic
      with the plug-in open.
      Done 2026-12-05 and uploaded (`fastlane ios upload_screenshots`, `fastlane mac
      upload_screenshots`): iOS 3 x 6 from `capture_screenshots.sh`; the iPadOS 26 simulator draws
      a window-resize grip in the bottom-right corner, painted out (only its grey pixels: the
      status text runs under it). Mac: the six app shots from `capture_mac_screenshots.sh`, plus
      `Mac-07_logic.png`: Logic's main window sized to 1280x800 by System Events, then the main and
      plug-in windows captured by window id (`screencapture -o -l`, no focus needed; Logic will not
      let a script move its plug-in window) and composited at their real positions; an empty dark
      field in Logic's control bar filled with the bar's colour. No separate plug-in shot for iOS.
- [x] C7 🤖 `fastlane ios beta` and `fastlane mac beta` (Release builds; `auval` on the Release
      build first).
      Done 2026-12-05: Release `auval` passed (universal build); TestFlight iOS 1.2.0 (2)
      (`beta/1.2.0-2`) and Mac 1.2.0 (1) (`mac-beta/1.2.0-1`). The Mac lane's first runs found:
      the signing flags passed twice to the export; the API key may not use cloud-managed
      distribution certificates (now match: `fastlane mac certs`); the plug-in's ID `….mac.au`
      rejected (90347), now `….macau`. Beta tags now carry the version (build numbers restart).
- [x] C8 🙋 TestFlight on both: the app on iPhone/iPad and Mac, the plug-in in Logic (Mac) and in
      B1's host (iPad). App Store signing is not the debug signing tested so far.
      Done 2026-12-06: passed on iPhone, iPad and Mac (Mac build 2). Found: the Mac app asked for
      the login keychain password on every save (fixed in Mac build 2: settings in the container);
      TestFlight offered the iPad build on the Mac (the tester groups' "iPhone and iPad apps on
      Apple silicon Macs" setting, separate from C4's), whose "?" crashed: not the Mac app.
- [x] C9 🙋 Submit both 1.2.0 versions; then PR #6 to `main` (publishes `docs/`), tag `v1.2.0`.
      Submitted 2026-12-06 (iOS build 2, Mac build 2; release: automatically after approval).
      Both approved and ready for distribution 2026-12-07; #8 squash-merged, #6 merged to `main`,
      `v1.2.0` tagged, the repo's GitHub description updated.

## Goal

Run op1 lfo hero's LFOs **inside a DAW** as a plug-in, so the host's transport and tempo drive
them. The first target is Logic Pro, on the Mac and on the iPad. One AUv3 extension, shipped
inside the existing App Store app, reaches:

| Host | How | Expected |
|---|---|---|
| Logic Pro for iPad | AUv3 in the app | ✅ AUv3 MIDI FX are supported |
| AUM, Loopy Pro, Cubasis (iPad) | AUv3 in the app | ✅ |
| Logic Pro / MainStage on an Apple silicon Mac | the iPad app installed on the Mac ("Designed for iPad") | ❓ **unverified**: step 3.2 decides it |
| Logic Pro on a Mac, if ❓ fails | a native macOS app wrapping the same extension (phase 6) | ✅ more work |
| GarageBand for iOS | — | ❌ does not host MIDI-processor AUs |
| Ableton Live | — | ❌ does not host AU MIDI FX; out of scope (a Max for Live device would be separate work) |

**Non-goals for v1:**
- MIDI clock master/slave and SPP/tape transport. The host owns the clock, and Logic's own MIDI
  sync settings send clock to the device.
- Tempo as an LFO target. A plug-in cannot change the host's tempo, and Logic drops clock from a
  MIDI FX plug-in's output. Left out of the param menus on 2026-12-01 (`LfoParamTable.leftOut`);
  what it would take is in notes/RESEARCH.md, "MIDI clock from the plug-in".
- `.transport` bindings, such as the TX-6 FX buttons. An LFO that toggles transport on a stranger's
  device is the destructive kind of wrong. The TP-7's (direction, play, play/stop) were left out of
  the param menus on 2026-12-01, with record, rec seq, cue rec and loop (`LfoParamTable.leftOut`).
- Recording the generated CCs into Logic regions. Logic does not record MIDI FX output; the
  IAC-bus workaround is documented in step 7.1.

## What already exists (read from the code, 2026-11-27)

- `Models.swift`, `DeviceProfile.swift` and `DeviceProfiles.swift` are Foundation-only and can
  compile into a second target, apart from **one line**: `DeviceProfile.swift:384` reads
  `AppState.minBpm/maxBpm`. Step 1.1 moves those two constants into `Models.swift`.
- `AutomationEngine` **cannot** run on a render thread: it takes `NSLock` around 59 critical
  sections, keys dictionaries by `UUID`, allocates arrays every tick, and reads `AppState`. It
  stays as the app's engine. The plug-in gets a new real-time kernel (phase 1) with **parity tests
  against `AutomationEngine`**, so the two cannot drift.
- `Controller.send` holds the byte encoding (`.cc` + `ValueEncoding.wireValue`, `.pitchBend`). The
  kernel precompiles each slot's binding once, off the render thread, into
  `(status, data1, encoding)`, so the render thread never touches a `DeviceProfile`.
- `tools/logic/op1-lfo-hero.js` (Logic Scripter) already reproduces the screenshot's three LFOs
  with song-position-locked phase and a project-tempo ratio. That is the behaviour spec for host
  sync, and its simulator is a third parity reference.
- Signing: fastlane `match` (`development`, `appstore`). The extension needs its own App ID and
  profiles (step 2.6, 🙋).
- Project: `objectVersion = 77` with classic groups. Targets are added with the `xcodeproj` gem
  (1.28.1, already in the bundle through fastlane), so no Xcode GUI step is needed.
- Machine: Apple silicon, macOS 26.6, Xcode 27.2, Logic Pro and GarageBand installed. Physical
  device: iPad Pro Dawg (USB-C, connects the OP-1 directly).

## Architecture

```
            host (Logic / AUM)
   transport + tempo + beat ─┐      ┌─ incoming MIDI (notes) ─┐
                             ▼      ▼                         │
 ┌───────────── OP1LFOHeroAU.appex (aumi) ─────────────┐      │
 │ AUAudioUnit subclass                                │      │
 │  ├─ AUParameterTree  (fixed addresses, automatable) │      │
 │  ├─ internalRenderBlock ── LfoKernel (RT-safe) ─────┼──► midiOutputEventBlock
 │  │     param events → kernel.setParam               │   (generated CCs merged with
 │  │     musicalContext → beat, tempo                 │    passed-through notes, sorted
 │  │     transportState → moving / cycling            │    by sample offset)
 │  └─ fullState / presets                             │
 │ AUViewController → SwiftUI (Theme, WaveformView…)   │
 └─────────────────────────────────────────────────────┘
          shares: Models.swift · DeviceProfile.swift · DeviceProfiles.swift · LfoKernel.swift
```

### The kernel (`ios/Sources/Engine/LfoKernel.swift`, shared by app, extension and tests)

- A `struct` with **fixed capacity** (8 slots). Each slot is plain data: enabled, wave, rate
  ticks or free period, native centre and depth, inverted, one-shot, and the precompiled binding
  `(status, data1, kind: cc/bend/switch(threshold))`. No classes, no `Array` growth, no
  `Dictionary`, no `String`, no locks.
- `render(beat:tempo:frames:sampleRate:moving:into:)` writes `(sampleOffset, 3 bytes)` events
  into a caller-owned fixed buffer (capacity: slots × 4 per buffer; overflow is counted, never
  allocated).
- **Phase:** `lfoTick = floor(hostBeat × ratio × 24)`, evaluated on the same 24 PPQN grid as the
  app, so values match the app tick for tick. Phase 0 is host beat 0 (Logic's bar 1). Free rates
  (f1–f17) use sample time.
- **Value:** the exact `scaled()` from `AutomationEngine`: invert, centre + y × depth, round,
  clamp to `valueMax`. Send only on change, per slot, as the app does.
- **Random:** xorshift64, as the app does, seeded per slot, so a bounce is repeatable (the app's
  is seeded from `UInt64.random`; the plug-in seeds from the slot index plus a state-saved seed).
- **Clock:** `clockMode` is `follow host × ratio` (default 2/3 is the screenshot) or
  `fixed bpm`. With the transport stopped: `silent` (default, like the Scripter script) or
  `free-run` from sample time at the host tempo (useful in AUM, whose transport is often off).
- **Stop:** `hold` or `return to rest` (`restValue` from the profile, else the centre).

### Parameter tree. **Addresses are a persistence contract: never renumber.**

| Address | Parameter | Values |
|---|---|---|
| 0 | device | op1 / tx6 / tp7 |
| 1 | clock mode | follow host / fixed bpm |
| 2 | clock ratio | 1/2 · 2/3 · 3/4 · 1 · 4/3 · 3/2 · 2 |
| 3 | fixed bpm | 40–300 (the app's min/max) |
| 4 | when stopped | silent / free-run |
| 5 | on stop | hold / return to rest |
| 100 + 20·s + 0 | slot s · on | off / on |
| … + 1 | track | m, 1…6 (clamped to the device's track count) |
| … + 2 | param | index into the **device's** LFO-capable params; names come from `valueStrings` callbacks that read the current device, so the strings follow a device switch |
| … + 3 | wave | the app's `LfoWave` order |
| … + 4 | rate | app rate index 1–25 (8…1 synced, f1–f17 free) |
| … + 5 / 6 | center / depth | 0–99 display scale (converted with the profile's `nativeCenter`/`nativeDepth`) |
| … + 7 | invert | off / on |
| … + 8 | mode | loop / one-shot (one-shot fires on the trigger, below) |
| … + 9 | trigger | manual (a parameter edge) / note-on |

Default state = the screenshot: slots 1–3 = `1·p1·sin·2·85±15`, `1↑↓·p3·sin·2·85±15`,
`1↑↓·p2·sin·2·35±20`, ratio 2/3.

## Decisions. Claude proceeds on the defaults; change any of them when you see this

| # | Decision | Default | Why it matters |
|---|---|---|---|
| D1 | AU manufacturer and subtype codes | manufacturer `Arln`, subtype `olfh`, name `andrew ralon: op1 lfo hero` | **Frozen at the first public release.** Changing them later orphans every saved Logic project. All-lowercase manufacturer codes are reserved by Apple. |
| D2 | Slot count | 8 | Fixed, because hosts cache the tree. 8 × 10 parameters is fine for Logic's automation menus. |
| D3 | Kernel language | Swift with strict no-allocation rules, enforced by a test (step 1.5) | Keeps one copy of the maths in Swift. The fallback is C++ (Apple's template style) if step 1.5 cannot be made to pass. |
| D4 | Plug-in UI | A purpose-built slot panel that reuses `Theme`, `WaveformView` and the chip view, not the full `LFOPanelView` | The app's compose-then-start chip flow does not fit fixed, automatable slots, and refactoring a 1218-line view away from `AppState` is the biggest risk to the app. |
| D5 | Mac route | ~~Designed for iPad first~~ → **native macOS is the primary deliverable** (decided 2026-11-27: "do it for macos"); the iOS AUv3 stays as the iPad bonus | Works on Intel Macs, independent of Logic's iOS-plug-in support, no iPad app on the Mac, distributable outside the iOS App Store. Same component codes on both, so Logic for iPad projects open on the Mac. Turn off "available on Mac" for the iOS app (7.3) so a Mac never has two copies. |
| D6 | Price | Free, inside the existing app | Changes the App Store setup if it is an in-app purchase. |
| D7 | How the Mac app is built (2026-12-01) | **Native SwiftUI**: the existing `OP1LFOHeroMac` target compiles the app's `Sources/` with `#if os(iOS)` around the iOS-only calls | The Mac bundle already exists and carries the tested native plug-in, under the shared bundle ID. **Mac Catalyst** would replace that bundle with a Catalyst build and need the plug-in rebuilt and retested as a Catalyst extension. **Designed for iPad** on Mac stays off: no Intel Macs, and a second copy of the plug-in codes. |

## Steps

Legend: 🤖 Claude, unattended · 🙋 you · ✋ **gate**: Claude stops and walks you through it.

### Phase 1: real-time kernel (🤖, no hardware)

- [x] 1.1 🤖 Move `minBpm/maxBpm` from `AppState` into `Models.swift` (`TempoLimits`), keeping
      `AppState.minBpm` as an alias so nothing else changes. *Done when:* the unit tests pass
      unchanged.
- [x] 1.2 🤖 `LfoKernel.swift`: slots, precompiled bindings, the wave/scale maths, render into a
      fixed buffer, the clock modes, stop behaviour. App target membership only at first.
- [x] 1.3 🤖 `LfoKernelParityTests`: for every wave × a spread of rates × invert × centre/depth
      × OP-1/TX-6/TP-7 × pitch bend, drive `AutomationEngine.onTick` and the kernel over the same
      tick sequence and assert **identical wire bytes** in the same order. Random is checked for
      its step structure, since the seeds differ by design.
- [x] 1.4 🤖 `LfoKernelHostSyncTests`: 130 BPM, ratio 2/3, buffers of 64/512/1024 frames at 44.1
      and 48 kHz → the screenshot slots produce the same values at the same beats as the Scripter
      simulator; one cycle = 12 host beats; a loop jump re-anchors; a stop then a start resends.
- [x] 1.6 🤖 Port the Scripter script's simulator into `tools/logic/selftest.js`, the third
      reference. `node tools/logic/selftest.js`.
- [x] 1.5 🤖 Real-time safety, **enforced at compile time** instead: `render` and `evaluate` are
      `@_noLocks`, so the compiler rejects any lock, allocation, reference-count operation or
      opaque call on the render path, in Debug and Release. What it took (2026-11-27):
      - The runtime malloc counter that was planned (`malloc_logger`) was tried first and dropped.
        On the iOS 26 allocator it gave 0 allocations in one test process and 106,200 in another,
        and could abort the host with "pointer being freed was not allocated".
      - The kernel is a `~Copyable` struct with raw-pointer storage, not arrays: reading an `Array`
        retains its buffer.
      - Every loop on the render path is a `while`: in Debug, `for i in 0..<n` heap-allocates on
        every iteration (measured: 1 per step).
      - The render path is self-contained in `LfoKernel.swift`. Debug compiles file by file, so
        a body in another file (`LfoWave.value`, `PPQN`, `ValueEncoding.wireValue`) is opaque to
        the check. The restated copies (`LfoShape`, `kPPQN`, the encoding switch) are pinned by
        `LfoKernelRestatementTests` (bit-identical shapes over 10,000 phases) and by the parity tests.
      - Rounding uses exact integer-conversion helpers: `rounded(_:)` touches
        `FloatingPointRoundingRule` metadata.
      - The only escape hatch is `_unsafePerformance`, around three libm calls (`log1p`, `log`,
        `pow`). `sin` is a builtin and needs none.
      - **D3 is settled: Swift.** No C++ needed.

      Also found: releasing an `AutomationEngine`/`Controller` as a test-method local crashes the
      Swift runtime in `swift_task_deinitOnExecutor` (main-actor default isolation); the parity
      tests keep them alive, as `LfoRestartOnPlayTests` already did.

*Phase 1 gate (🤖):* all unit tests green, including the existing golden byte tables.
✅ **Passed 2026-11-27:** 339 tests, twice in a row; the selftest passes; Debug and Release both build with the check on.

### Phase 2: headless extension (🤖, then one 🙋)

- [x] 2.1 🤖 Add target `OP1LFOHeroAU` (app extension, embedded in the app) with the `xcodeproj`
      gem. Bundle id `com.andrewralon.op1-lfo-hero.au`. Shared files get dual membership.
      ✅ Target `OP1LFOHeroAU`, `SWIFT_DEFAULT_ACTOR_ISOLATION = nonisolated` (the app is MainActor). Shared: Models, DeviceProfile, DeviceProfiles, LfoKernel, LfoParamNames.
- [x] 2.2 🤖 Info.plist: `NSExtensionPointIdentifier = com.apple.AudioUnit-UI`, an
      `AudioComponents` entry (type `aumi`, D1 codes, `sandboxSafe`, tags `MIDI`, version).
- [x] 2.3 🤖 `OP1LFOHeroAudioUnit: AUAudioUnit`: the parameter tree above; `midiOutputNames`;
      `musicalContextBlock` and `transportStateBlock` captured in `allocateRenderResources`;
      render handles parameter events, passes MIDI through, runs the kernel and merges by offset.
      **One silent stereo output bus**: Logic is reported to skip the render block of some MIDI
      FX without one (see Risks).
      ✅ All logic is in `LfoRenderCore` (LfoKernel.swift: parameter events, an off-thread mailbox drained with `trylock`, kernel, MIDI merge), `@_noLocks`; the subclass in `AUExtension/` is glue. **Identifiers are frozen too:** through the AUv2 bridge, `auval` shows parameter IDs hashed from the identifier key path, not the addresses.
- [x] 2.4 🤖 A minimal `AUViewController`: a text readout of the slots. Hosts show their generic
      controls for the parameters.
- [x] 2.5 🤖 `AudioUnitRenderTests`: instantiate the AU in-process (`registerSubclass`), fake the
      musical-context and transport blocks, call `renderBlock`, capture `midiOutputEventBlock`
      → assert bytes and offsets. Covers note pass-through ordering and parameter automation.
      ✅ As `LfoRenderCoreTests` + `LfoParamTableTests` against the core (the `AUAudioUnit` subclass can't compile into the MainActor app target). The table equals `LfoSlot.make` for every device × param × track × wave.
- [ ] 2.6 🙋 **Signing**: register the App ID `com.andrewralon.op1-lfo-hero.au` and run
      `fastlane match development` and `match appstore` for it, or let Claude run them if the
      match passphrase and API key are already on this Mac. Development builds can use automatic
      signing until then.
- [ ] 2.7 🤖 Build for: the simulator, iPad Pro Dawg, and "My Mac (Designed for iPad)". Install
      on the iPad (standing permission).
      ⏸ Simulator and Designed-for-iPad builds ✅ (automatic signing created the dev profile). iPad Pro Dawg was `unavailable` on 2026-11-27 — install when it is awake and connected.
- [x] 2.8 🤖 On this Mac: launch the Designed-for-iPad app once so the extension registers, then
      `auval -v aumi olfh Arln`. *Done when:* `AU VALIDATION SUCCEEDED`.

### Phase 3: does it work in real hosts? (✋ gate: the go/no-go of the whole project)

      ✅ **2026-11-27: `AU VALIDATION SUCCEEDED`.** Registered without launching the app: `pluginkit -a <DerivedData>/…/op1-lfo-hero.app/PlugIns/OP1LFOHeroAU.appex`. Only warning: `CurrentPreset` deprecated (bridge; goes with factory presets, 4.3).
- [ ] 3.1 🙋 **Logic Pro for iPad** on iPad Pro Dawg, OP-1 on USB-C. Claude gives click-by-click
      steps: a new project at 130 BPM → a software instrument track → MIDI FX → op1 lfo hero →
      instrument = OP-1 as an external MIDI destination → play. *Pass:* p1/p2/p3 visibly move on
      the OP-1, 3 bars per cycle.
- [x] 3.2 🙋 **Logic Pro on the Mac**: does `andrew ralon: op1 lfo hero` appear under MIDI FX →
      Audio Units? Same test, using the External Instrument plug-in → OP-1 Field. *Pass* → phase 6
      is skipped. *Fail* → phase 6 moves up, before phase 5.
      ✅ **PASSED 2026-11-27 (native macOS build, Logic Pro 13.0):** the screenshot LFOs audibly drive the
      OP-1 over USB. Diagnostics line: `renders` climbing, `transport yes`, `context yes`, `midi out connected`.
      Learned: Logic must be **restarted** to list a newly registered AU; it has to sit on the
      **same strip** as External Instrument (on another track its MIDI goes to that track's instrument);
      External MIDI tracks have no MIDI FX slot. **Bug to fix (phase 4):** Logic's Controls view shows raw
      numbers for `param` and `rate` (`1 param: 4`, `1 rate: 7`): it ignores `implementorStringFromValueCallback`
      for parameters without `valueStrings`. Needs static `valueStrings` (per-device param lists, or a tree
      rebuild on device change — check how Logic handles that before choosing).
- [ ] 3.3 🙋 (if installed) **AUM** on the iPad: the plug-in in a MIDI slot → OP-1, transport off,
      `when stopped = free-run`.
- [ ] 3.4 🤖 Add the results to `HARDWARE_CHECKLIST.md`, and a "Hardware findings" entry to
      `RESEARCH.md`.

### Phase 4: feature completeness (🤖, then a 🙋 check)

- [x] 4.1 🤖 Device switching: `param` strings follow the device; slots whose parameter does not
      exist on the new device go dormant, not wrong.
      ✅ Labels fixed for Logic's Controls view: `rate` is 0-based with fixed value strings (8…1, f1…f17), and
      each slot has a param per device (`1 op1 param` @ +2, `1 tx6 param` @ +10, `1 tp7 param` @ +11), each with
      fixed strings. The slot uses the one for `device`. A tree rebuild was rejected: no verified source for how
      Logic handles a changed parameter tree. A slot whose track the device lacks goes dormant.
- [x] 4.2 🤖 One-shots: manual trigger and note-on trigger; `keepsFinalValue` (slope/hold) as in
      the app.
      ✅ Per-slot `mode` (+8): loop / one-shot on play (each transport start) / one-shot on note (any note-on in
      the buffer). One cycle from the start of the wave; then rest, or the final value for slope/hold. A
      retrigger restarts. Unlike the app, a one-shot's phase starts at its trigger, not on the clock grid.
- [x] 4.3 🤖 State: `fullState` carries a schema version and the random seed; factory presets
      ("screenshot", "slow filter sweep", "tremolo 1-4", …); user presets enabled.
      ✅ Factory presets "screenshot" (= the defaults), "tremolo, all tracks", "master fx drift"; preset order
      frozen; user presets via the base class. auval: `HAS FACTORY PRESETS`, CurrentPreset warning gone.
      **Gotcha:** run `auval` straight after a rebuild and the *previous* build's extension process may still
      answer: every parameter read back 0 and validation failed once, then passed twice. Re-run before
      believing an auval failure after a rebuild. "didn't find the component" right after
      `pluginkit -a` is the same thing: it passed on the third run (2026-11-28).
- [x] 4.4 🤖 Tests for each item above.
- [x] 4.5 🙋 Ten-minute check in Logic: save the project, reopen it, automate `slot 1 · depth`,
      switch the device.
      2026-11-27: presets ✅, one-shot on note ✅, param names ✅, automation ✅ (track automation menu →
      "1 op1 lfo hero" → global params + "lfo 1…8" submenus; Logic sorts them alphabetically), save/close/reopen keeps every value ✅, device op1 → tx6 → op1 ✅. Rates read "1" instead of "2" in the
      test project: it was saved by the first build, where address 104 held the 1-based rate index (7);
      c4b74eb made it 0-based, so 7 now means index 8 = "1". Not a bug in the current build, but it is
      exactly what D1 warns about: **never change what a value at a frozen address means after a
      release** — add a new address, or bump `op1lfohero.version` and migrate in `fullState`'s setter.

### Phase 5: real UI (🤖 build, 🙋 review)

- [x] 5.1 🤖 Extract the chip view and the `WaveformView` drawing into views that take plain
      values (no `AppState`), used by the app **and** the plug-in. The app's UITests must stay
      green.
      ✅ `lfoCurvePoints` + `strokeStriped` (WaveformView.swift) and `LfoChipText` (the chip's text)
      are shared; `Theme.swift` compiles on macOS (`CapsuleButtonStyle` is iOS-only). The app's chip
      view stays where it is and builds its text with `LfoChipText`, so the app looks the same.
- [x] 5.2 🤖 The plug-in panel: 8 slot rows (chip-style summary, tap to edit), a live waveform
      with a playhead (the kernel publishes phases through a lock-free atomic snapshot, read at
      30 Hz), the global clock controls. `LayoutMetrics` derived from the plug-in view's own size,
      following the CLAUDE.md rules (no hardcoded points, lowercase text).
      ✅ `AUExtension/LfoPanelView.swift`. Header: device, lfo clock, ratio or fixed bpm, live lfo bpm.
      Waveform: every enabled LFO as the values it sends (0-99), 8 LFO beats, playhead, a dot and
      number per LFO; one-shots dashed. Rows: the dot toggles on/off, click selects. Editor: track
      buttons, param / wave / rate (with "8 beats" / "2.31 s") / mode menus, centre and depth
      sliders, invert. Footer: when stopped, on stop, host status. Every edit goes through the
      parameter tree with touch/value/release, so Logic's Touch/Latch can record it. The snapshot
      is a plain `Double` buffer the render core writes once per buffer (`displaySnapshot()`);
      aligned 64-bit stores are atomic on Apple CPUs, so no lock and no `Synchronization` (which
      needs macOS 15). `PanelMetrics` is the plug-in's `LayoutMetrics`.
- [x] 5.3 🤖 Screenshots of the plug-in hosted in a test host app, at iPad and Mac sizes →
      `/tmp/claude-ss/`.
      ✅ The Mac app is the test host: "preview the plug-in's panel" opens the panel on the real
      engine clocked at 130 bpm (no MIDI), and `"op1 lfo hero" --panel-snapshot <name>.png
      [--size WxH] [--slot N]` writes a PNG into the app's sandbox tmp
      (`~/Library/Containers/com.andrewralon.op1-lfo-hero/Data/tmp/`) and quits. Checked at
      600×380, 780×460 (default) and 1100×650. iPad: not yet (needs an iOS host; see 2.7/3.3).
- [x] 5.4 🙋 Review the screenshots and a hands-on session in Logic.
      ✅ **2026-12-01, all nine Logic checks passed** after the PR #7 rounds: loads (and saved
      projects reopen), menus without tempo or "(n/a)", value editing (drag, shift, scroll,
      double-click to type, option-click), Space after typing, Touch/Latch automation, live redraw
      with a menu open, lfo clock project / fixed / multiplier with the signature, the OP-1
      responds and on stop hold / reset, Logic's Controls view in panel order.
      Round 1 (2026-11-28): works in Logic. Changes asked for, done: no title of our own (Logic
      already names the plug-in at the bottom of its window, and a plug-in cannot remove that);
      chip text no longer shrinks (`minimumScaleFactor` scaled the text but not the ⇅ image, so
      inverted rows came out small); invert is a second click on the selected track button, whose
      label then turns upside down (as in the app; picking another track resets it); track buttons
      are square at the menus' height (`fieldH`); wave sits beside param and mode beside rate (a
      `Grid`, with a spare-width column so the second column stays close).
      Round 2: "stopped: press play in your host" moved from the waveform (the curves hid it) to the
      front of the footer status, in yellow; with no host transport it reads "no transport: set
      when stopped to free-run" instead. `--panel-snapshot … --stopped` renders that state.
      Round 3: **time signatures.** The user's project is 6/8, and the panel assumed 4/4. Logic's
      tempo and AU beat positions are quarter notes in every meter (Apple's guide: the tempo
      "always relates to quarter notes"), so a 6/8 bar is 3 beats and the power-of-two rates never
      land on its bar lines. Added a ratio option **"4 per bar"** (appended: index 7, so saved
      projects keep their meaning; ratio value 0 is its marker): four LFO beats per host bar in any
      meter (4/4 → × 1, 6/8 and 3/4 → × 4/3, 7/8 → × 8/7), counted from each bar's downbeat, so
      rate 4/8/16 = 1/2/4 bars. The AU now reads the numerator, denominator and downbeat from the
      musical context. The waveform grid is the host's meter (a line per meter beat, bars
      brighter) over whole bars; rate meanings read "2 bars" when they are a whole number of bars;
      the footer shows the meter. Snapshot flags `--meter 6/8 --ratio "4 per bar"`.
      ✅ 2026-12-01: covered by the Logic pass below (the header shows the project's meter).
      Round 4: "4 per bar is not intuitive" — the ratio was a hack. **Following the project is now
      the default**: the lfo clock menu is one choice, "follow project" (clock ratio index 7, the
      new parameter default), "host tempo" (then the old ratio menu) or "fixed bpm"; the two
      parameters underneath are unchanged, so saved projects keep their clock. Following the
      project, rates read in bars in the menu ("2 bars", "½ bar") and in the rows ("2bar"), and the
      header shows the project's tempo and time signature ("65.00 bpm 6/8"). All three factory
      presets follow the project; "screenshot" keeps its three LFOs but no longer runs at × 2/3.

### Phase 6: native macOS — **promoted to primary (D5), done before phase 3** (🤖)

✅ 2026-11-27: targets `OP1LFOHeroMac` (container app "op1 lfo hero", `com.andrewralon.op1-lfo-hero`, the same ID as the iOS app (universal purchase), a page of
Logic instructions) and `OP1LFOHeroMacAU` (`….macau`, was `….mac.au` until 2026-12-05, the same sources, sandboxed, hardened runtime, macOS 14+);
scheme `op1-lfo-hero-mac`. Launching the app registers the plug-in; `auval -v aumi olfh Arln` → **AU VALIDATION
SUCCEEDED**. The iOS build's registration on this Mac was removed (`pluginkit -r`) so only one copy has the codes.

- [x] 6.1 🤖 A macOS app target (a small container app: "open logic, find op1 lfo hero under
      MIDI FX") embedding the same extension sources.
- [x] 6.2 🙋 Distribution choice: **Mac App Store, universal purchase** (decided 2026-11-30): the Mac app reuses the iOS app's bundle ID (`com.andrewralon.op1-lfo-hero`; the Mac extension is `….macau`: App Store Connect rejected `….mac.au` on the first upload, 2026-12-05, error 90347, because an extension's ID may add only **one** part to its app's), so macOS is added to the existing App Store Connect record. Not taken: a second listing; 
      Developer ID + notarization (a direct download).
- [x] 6.3 🤖 Build, `auval` ✅; then 🙋 the Logic Mac test from 3.2.

### Phase 7: docs and release

- [ ] 7.1 🤖 README section, in-app help copy ("use it in logic"), a CLAUDE.md section for the
      extension (targets, codes, the address contract, how to run `auval`), `FEATURES.md`
      entries, and the IAC-bus recipe for recording the CCs.
      ⏸ 2026-11-30: `CLAUDE.md` ("Audio Unit plug-in"), the README section, `ios/README.md`, the
      Logic troubleshooting in `docs/support.html` and `SHIPPING.md` section 8 are done. The Mac
      app's own instructions already cover "use it in logic". Left: the iOS in-app help (wait for
      the iPad test), `FEATURES.md` entries, and the IAC-bus recipe (not yet tried in Logic).
- [ ] 7.2 🤖 Fastfile: add the extension's app identifier to the `match` calls; check that
      `build_app` exports both profiles.
      ⏸ 2026-11-30, not yet run: the `Matchfile` lists `….au`, and `match` hands `build_app` the
      profile for each identifier it lists. The iOS lanes now pass `target: "op1-lfo-hero"` to
      `get_version_number`, which asks which target to use once a project has several. A
      `fastlane mac beta` lane builds and uploads the Mac app (automatic signing).
- [ ] 7.3 🙋 App Store Connect: the "available on Mac" toggle (if D5 holds), a "What's New" text,
      new screenshots per `SHIPPING.md`.
- [ ] 7.4 🙋 TestFlight build → Logic for iPad and Logic Mac retest → submit.
      → now tracked as C1-C9 in the 1.2.0 tracker at the top.

### Phase 8: the full Mac app (1.2.0, decided 2026-12-01; tracked as A1-A7 at the top)

Replaces the `FEATURES.md` "later" item "a full macos app". The Mac app keeps its bundle ID
(`com.andrewralon.op1-lfo-hero`), its embedded plug-in and its launch-time registration; what
changes is that its window is the app itself, not a page of Logic steps.

What carries over unchanged: the engine (`Sources/Engine/`: MIDI transports, clock, automation,
device profiles), already Foundation/CoreMIDI/CoreBluetooth, all of which exist on macOS; most of
the SwiftUI views. What needs Mac work:

- **iOS-only calls** (about 40, A1): haptics (no Mac equivalent: drop), `UIScreen`/`UIDevice`
  checks (the window's size instead), `fullScreenCover` (a sheet or window), `UIApplication`
  (idle timer, opening URLs → `NSWorkspace`), `UIColor`/`UIImage` (SwiftUI or AppKit types),
  size classes. `Theme.swift` already shows the pattern (`#if os(iOS)`).
- **Layout** (A2): `LayoutMetrics` keeps its two-tier model; Tier 1 comes from the window's size,
  treated like iPad landscape, with a minimum window size so nothing clips. CLAUDE.md's rules
  still apply (fractions, no hard-coded points). Controls built for touch (scrub values, the pan
  knob, faders) get mouse drag and scroll, as the plug-in's `ValueControl` does.
- **Windows and menus** (A4): the main window is the app; Help, settings and the tutorial as on
  iOS; a menu item opens the Logic setup steps and the plug-in preview (today's windows).
- **Two senders, one device** (A5): the app and a running plug-in would both send CCs, and the
  app may send clock. Options: (a) a warning in the app's status bar while the plug-in runs on
  this Mac (the plug-in and app share an app group, so the plug-in can publish a heartbeat);
  (b) only a note in help. Default: (a) if the app group works for a sandboxed extension in
  Logic's process, else (b).
- **Tests and screenshots** (A6): the shared unit tests already run on the iOS simulator; add a
  macOS test run for anything `#if os(macOS)`. Mac App Store screenshots at 16:10 (1280×800 up
  to 2880×1800), generated rather than hand-taken where possible.
- **Risks:** the iOS app's UI tests must stay green after every `#if` (run them per step); the
  tutorial overlay and sheets are the most iOS-shaped parts; Bluetooth MIDI on the Mac is
  untested.

## Risks

| Risk | Mitigation |
|---|---|
| Logic on Mac never calls a MIDI FX AU's render block on some machines (Apple forum thread 697640, M1 Pro) | The silent output bus (2.3); step 3.2 tests it on this Mac early, before any UI work |
| Logic on Mac does not load a Designed-for-iPad AUv3 | Phase 6 |
| Swift kernel allocates on the render thread | Test 1.5 fails loudly → the C++ fallback (D3) |
| Kernel and app drift apart | Parity tests (1.3) run against `AutomationEngine` on every test run |
| Hosts cache the parameter tree | Addresses frozen; device-dependent names come from callbacks, not by rebuilding the tree |
| Sending CCs on a channel the user did not expect | Defaults touch only track 1's p1–p3; `on stop = hold` by default; no transport bindings |
| The OP-1 echoes nothing, so delivery cannot be measured | As for the app: watch the device; the checklist in `HARDWARE_CHECKLIST.md` |

## How we work through it

1. Claude runs every 🤖 step in order, commits each phase on `feature/auv3-plugin` once you have
   said commits are fine, and keeps this checklist current.
2. At a ✋/🙋 step Claude stops with: what was done, exact steps for you, what "pass" looks like,
   and what it will do next for each outcome.
3. Decisions D1–D6 stand on their defaults until you change them. D1 must be settled before the
   first TestFlight build.

---

# op1 lfo hero in Ableton Live

> 🟡 **Researched and tested 2026-12-02; decision pending.** Branch for the experiment:
> `feature/ableton-live-vst3` (first `feature/ableton-vst3-experiment`), in the worktree `~/Repos/op1-lfo-hero-vst3`; the plug-in is in `ios/VST3/`. Nothing here
> changes the shipped Audio Unit or the frozen codes in CLAUDE.md.

## Finding: the Audio Unit cannot run in Live

Tested on Live 12.2.5 on this Mac, with the Mac plug-in registered (`auval` passes, Logic loads
it):

- Live's own plug-in index
  (`~/Library/Application Support/Ableton/Live Database/Live-files-*.db`, table `files`, column
  `device_id`) holds **27 `au:audiofx` and 6 `au:instr`** devices and **no MIDI-effect type at
  all**. `auval -a` on the same Mac lists 27 `aufx`, 6 `aumu` and 2 `aumi`. Both `aumi` components
  (ours and moForte GeoShred's) are missing; GeoShred appears only through its `aumu` entry.
- "Use Audio Units v2" and "v3" both on, plus an Option-click full rescan: no change. This is not
  a signing or build problem.
- Ableton's own article says it outright: *"the Audio Unit (AU) plug-in standard does not support
  a direct MIDI out"* (help.ableton.com, "Accessing the MIDI output of a VST plug-in", "Live
  Versions: All", updated 2026-11-09). So declaring a second `aumu` component, as GeoShred does,
  would make Live list the plug-in but give its CCs nowhere to go. Not worth building.
- Live 12.4.16 (current) and the Live 13 beta show no change in the release notes; the notes
  speak of "plug-ins and Max for Live MIDI effects" as separate things. Updating Live is not
  expected to help.

## What is left for Ableton users

| Route | Reaches the OP-1? | Cost | Open question |
|---|---|---|---|
| **Max for Live MIDI device** (`.amxd`) | yes, on one channel; **several channels from one device is the known problem** (see E5) | full rewrite of the LFO and the device tables in Max; buyers need Live Suite, or Standard plus the Max for Live add-on | timing at fast LFO rates |
| **VST3 instrument that emits MIDI** | yes, per Ableton's article: a second MIDI track takes "MIDI From" the plug-in's track (lower chooser: the plug-in), and its "MIDI To" is the device | C++ (JUCE): the kernel and device tables are rewritten, the panel redone; a second codebase | **Live merges all channels to one when routing track to track.** The OP-1's tracks are MIDI channels, so per-track CCs may collapse. The article says nothing about the hop to a hardware port |
| **The Mac app as the sender** (no plug-in) | yes: Live sends MIDI clock over an IAC bus, the app follows it as slave and drives the device | none | follows the clock, not the playhead; the A5 "two senders" warning applies |

Recommendation: run the VST3 experiment first. It is small, and it answers the one question that
decides between the VST3 and the Max for Live route. Ask an Ableton user to try the third row in
parallel; it needs no code.

## The experiment (E1-E5)

Goal: does a VST3 *instrument* put CCs on several MIDI channels out of Live to a hardware port,
with the channels intact?

- [x] E1 🤖 Finding written up (2026-12-02), on `feature/mac-universal-purchase`: it is the only
      line that carries the Audio Unit plan.
- [x] E2 🤖 A throwaway JUCE VST3 *instrument* in `tools/vst3-probe/` (experiment branch): sends
      CC `20+ch` = `ch*25 + step` on channels 1-4 once a second, no audio, ignores the transport.
      Built with CMake (JUCE 8.0.6), installed to `~/Library/Audio/Plug-Ins/VST3`. First build was
      rejected by Live (`plugin has instrument category, but no valid event input bus`, found in
      Live's `Log.txt`): a VST3 instrument needs a MIDI input bus even if it ignores it.
- [x] E3 🙋 Done in Live 12.2.7: probe on track 1; track 2 "MIDI From" = track 1 **and the plug-in
      in the lower chooser (not "Post FX")**, monitor In, "MIDI To" = IAC Driver Bus 1 (its output
      "Track" switch on, under Settings → Link, Tempo & MIDI). Read with
      `tools/midi/anymidi "IAC Driver" 10`.
- [x] E4 🙋 **Result: FAIL for per-channel CCs.** The probe's MIDI does leave Live and reach a
      hardware port (four CCs a second, none lost), but the channel is whatever the "MIDI To"
      channel chooser says, never the one the plug-in sent:

      | "MIDI To" lower chooser | CC 21-24 sent on ch 1-4 arrived on |
      |---|---|
      | Ch. 1 | ch 1 (all four) |
      | MPE | ch 1 (all four) |
      | Ch. 2 | ch 2 (all four) |

      The menu has Ch. 1-16 and MPE only: no "All Channels", no pass-through. This is Ableton's
      note ("Live merges all MIDI channels to one channel when being routed internally from track
      to track") plus a chooser that rewrites the channel.
- [x] E6 🙋 **Result: PASS.** The probe also opens the CoreMIDI destination "IAC Driver Bus 1"
      itself (raw `MIDISend`, no JUCE `MidiOutput`) and sends CC `40+ch` on channels 1-4, next to
      the Live-routed CC 21-24, with track 2's "MIDI To" on Ch. 2. 12 s on `anymidi`, 96 messages,
      none lost:

      | Path | CCs | Arrived on |
      |---|---|---|
      | through Live's routing | 21-24 | ch 2 (all four: the chooser rewrites them) |
      | direct CoreMIDI from the plug-in | 41, 42, 43, 44 | ch 1, 2, 3, 4 (**each on its own**) |

      So a VST3 that owns its output port keeps every channel, with one plug-in and no receiver
      tracks. Still open: it was tested on IAC, not on the OP-1/TX-6/TP-7 ports; the timing was not
      measured (JUCE forum reports about 11 ms extra and trouble when Live has also enabled the
      port: leave the device's "Track" output switch **off** in Live's MIDI Ports, or Live and the
      plug-in both write to it); the plug-in must find the right port itself (a port picker in the
      panel); and the probe ignores the transport, so the LFO clock from the host is untested.
- [x] E7 🙋 **Result: PASS on the real OP-1 Field over USB-C.** The probe's direct path now targets
      the "OP-1" CoreMIDI destination and sends CC 10 (pan) once a second, one value per channel.
      The OP-1's own MIDI monitor showed:

      ```
      CONTROL 01 10 0
      CONTROL 02 10 42
      CONTROL 03 10 84
      CONTROL 04 10 127
      ```

      All four channels arrived intact, each with its own value, from one VST3 instance with no
      receiver tracks, with Live's own "Track" output for the OP-1 port off. (The knob positions
      on the mixer screen were not reported; the monitor line is the proof of delivery.) Timing is
      still unmeasured, and the TX-6 and TP-7 were not tried.
- [x] E8 🙋 **Result: host sync works, and the timestamped direct send is as steady as Live's own.**
      Live 12.2.7, 120 bpm, 48 kHz, 512-sample buffer (output latency 12.9 ms), transport started
      mid-window. The probe sends a CC on every 16th of the host playhead (`getPlayHead()`: bpm,
      ppq, playing) by three paths to IAC; `tools/midi/miditimes` stamps each arrival.

      | Path | spacing, ms (ideal 125.00) | sd | 16ths skipped or repeated |
      |---|---|---|---|
      | through Live's routing (CC 21) | 125.00 | 0.02 | 0 |
      | direct, sent "now" (CC 41) | 124.97, range 117-128 | **4.81** | 0 |
      | direct, timestamped to the 16th (CC 61) | 125.00 | 0.04 | 0 |

      Against the Live-routed copy of the same 16th: the "now" path lands 16.7 ms early with
      3.1 ms of jitter, the timestamped path **11.6 ms early with 0.03 ms of jitter**.
      - Nothing was sent until play was pressed (16 s of silence first); no 16th was lost.
      - **Send "now" is not good enough:** it is quantised to the audio block (about 10.7 ms
        here), so an LFO would stair-step by a block. Timestamp every send to the event's own
        moment (`MIDISend` with now + sample offset) and the jitter disappears.
      - The 11.6 ms is Live delaying its own routed MIDI by the output latency (12.9 ms) so it
        lines up with its audio; a direct send is not delayed. The "about 11 ms" in the JUCE
        forum posts is probably this, the other way round: the direct path is not slow, Live's
        routed path is late. Fine for CC automation to a hardware device; if exact alignment with
        Live's own audio ever matters, the plug-in needs an offset setting (it cannot read the
        host's output latency).
      - **Other buffer sizes (same project, 120 bpm, 48 kHz):**

        | Buffer | Output latency shown | "now" path sd | timestamped sd | timestamped vs Live-routed |
        |---|---|---|---|---|
        | 128 | 4.92 ms | 0.92 ms | 0.13 ms | 3.67 ms early |
        | 512 | 12.9 ms | 4.81 ms | 0.04 ms | 11.6 ms early |
        | 1024 | 23.6 ms | 7.45 ms | 0.05 ms | 22.2 ms early |

        The timestamped path is steady at every size (sd 0.13 ms or better, no skipped 16th). The
        "now" path gets worse with the buffer. The gap to Live's routed MIDI is the output latency
        less about 1.3 ms (12.9 → 11.6, 4.92 → 3.67, 23.6 → 22.2), at all three sizes, which confirms it is Live's latency compensation
        and not a cost of the direct send. (A first 128 run read nothing: the wrong project was
        loaded.)
      - **OP-1 over USB (E9, 2026-12-03): future timestamps are honoured.** `tools/midi/futuresend`
        sent four pans stamped 3 s apart in one call; the OP-1's monitor showed them one at a
        time, in order (by eye). The USB delay itself is unmeasurable (the OP-1 transmits nothing
        back) and is common to every route anyway.
      - Not done: the USB delay itself
        (IAC was the receiver, so the USB driver's own delay is not in these numbers); loop,
        tempo changes and a stop mid-run.
- [x] E5 🙋 Decided 2026-12-03: **plan the single direct-send VST3** (E6-E9); the plan is below. Building
      starts with the spike (V0). What the results left:
      - **One VST3 that sends straight to the device's CoreMIDI port (E6):** the leading option now:
        one plug-in, all channels. Needs the timing and the real-device checks listed under E6.
      - **One VST3 instance per OP-1 track, each with its own receiver track** (Ch. 1-4 fixed in
        that track's "MIDI To"): works in principle, untested beyond this probe. Eight tracks to
        set up for four OP-1 tracks, and the master needs a fifth pair. A heavy setup to ask of
        users.
      - **Max for Live MIDI device**: sits in the MIDI effect slot. **Not the clean answer I first
        wrote.** A Cycling '74 forum thread ("M4L: About multiple midi channel outputs in Ableton
        Live", date not seen) says an M4L device "cannot" output to several channels and that
        Cycling '74 support called it "a 100% Ableton issue"; an Ableton forum thread (Live 10.1/11
        era) says M4L MIDI effects were forced to channel 1 between devices. Workarounds found
        there, none tested here: the "MaxForLive Control Surface" API (multi-channel, but low
        priority, so loose timing: probably fine for CCs); `[send]`/`[receive]` broadcast to
        16 External Instrument devices that each pass one channel (works inside one track's
        Instrument Rack); the community external `imp.midiout`; tagging each message with a CC
        that names its channel, then one track per channel.
      - **Mac app as clock slave**: no plug-in, nothing to build.
      The probe itself should be deleted once this is decided.

## The real plug-in: scope and plan (2026-12-03)

Written for the person deciding whether to build it. Rough effort figures are mine, not
measured: treat them as ±50%.

### What it is

One VST3 instrument (`op1 lfo hero`) for Live on the Mac. The host's playhead and tempo drive the
same LFOs as the Audio Unit; the generated CCs go **straight to the device's CoreMIDI port**,
timestamped to each LFO tick (E6-E9). No receiver tracks, every channel kept, one plug-in per
device.

### Decision: reuse the Swift engine, do not rewrite it

| | A. Swift engine behind a C ABI, thin C++ shell (**recommended**) | B. Rewrite in C++ / JUCE |
|---|---|---|
| Engine | the shipping `LfoKernel` / `LfoRenderCore`, unchanged maths | a second kernel, held in step by tests |
| Panel | the shipping SwiftUI panel in an `NSView` | a new JUCE panel |
| Device tables | `DeviceProfiles.swift`, one source of truth | a generated copy, or a second set to edit |
| Saved state, presets, parameter meanings | identical to the AU (state version 4) | reimplemented |
| Windows | **no** | possible, but CoreMIDI is gone too, so it is a separate port anyway |
| Licence | VST3 SDK is MIT since 3.8 ([Steinberg](https://steinbergmedia.github.io/vst3_dev_portal/pages/VST+3+Licensing/VST3+License)) | JUCE 8: free Starter tier, Indie $40/user/month or $800 perpetual, Pro $175/month or $3500 (launch coverage; the revenue limits I found conflict: check [JUCE's page](https://forum.juce.com/t/revenue-limits-for-juce-tiers/61058) before relying on any) |
| Cost | smaller, but the Swift-in-a-VST3 link is unproven (V0) | larger, and the two engines can drift |

Why A: the engine is already isolated from the host (`LfoRenderCore` takes timing and events in
and hands MIDI out; the `AUAudioUnit` is "thin glue", 392 lines), it is the one piece with a test
suite that pins its bytes (parity, restatement, real-time), and the Logic and Live versions then
cannot disagree. B only wins if Windows matters, and Windows is a separate port under either
option (the kernel uses `os_unfair_lock` and Foundation; the direct send is CoreMIDI).
The probe's JUCE was for the experiment only and is not carried over.

### What carries over, what is new

| Unchanged | Touched | New |
|---|---|---|
| `LfoKernel` maths, `LfoParamTable`, `LfoParamAddress` (the ~96 parameters, addresses frozen), `LfoParamNames`, factory presets, `LfoStateMigration`, device profiles, `LfoPanelView` layout | `LfoRenderCore.render` takes `UnsafePointer<AURenderEvent>` (an AU type): give it a plain event list, and the AU glue builds that. `LfoPanelSource.set` takes `AUParameterAutomationEventType`: give it its own touch/value/release enum | a C ABI over the render core; the C++ VST3 shell (`IComponent`, `IEditController`, `IPlugView`); the direct MIDI out (port discovery, picker, timestamped send); packaging |

Size of what exists: `LfoKernel.swift` 1234 lines (kernel, parameter table, render core),
`DeviceProfiles.swift` 449, `LfoPanelView.swift` 1261, AU glue 392. The shell is new code, a few
hundred lines of C++ plus a few hundred of Swift glue.

### Steps

- [x] V0 🤖 **Spike, one to two days, and the go/no-go. PASSED 2026-12-03 (notarization not yet submitted; result below).** `LfoRenderCore` behind `@_cdecl`
      functions in a static library; a bare VST3 built on the SDK that loads it, reads the
      playhead and sends one timestamped CC to the OP-1. Pass: Steinberg's `validator` passes, Live
      loads it, the CC reaches the OP-1, **and the bundle signs and notarizes** (a Swift library
      inside a C++ bundle is the unproven part). If any of those fails, fall back to B or stop.
      **V0 result** (`tools/vst3-engine/`, commits `6193b23` and after):
      - The shipping engine (`LfoKernel`, `Models`, `DeviceProfile(s)`, `LfoParamNames`, unchanged,
        not copied) compiles with the real-time checks on into a universal static library of
        about 550 KB behind nine `@_cdecl` functions. A C++ harness drives it with no host and
        gets the same CCs as the app (volume CC 7, pan CC 10, ...).
      - A bare VST3 on the Steinberg SDK v3.8.1 (MIT) links it. **Steinberg's validator: 47
        passed, 0 failed.** The bundle is universal (arm64 + x86_64), 804 KB, exports only
        `GetPluginFactory`, `bundleEntry`, `bundleExit` (with the SDK's export list; without it
        every Swift symbol is exported), and depends only on system libraries: the Swift
        runtime comes from `/usr/lib/swift` on macOS 14+, nothing is bundled.
      - It **signs with the hardened runtime** under the Developer ID Application identity and
        the signature verifies; `spctl` says "Unnotarized Developer ID", as expected. **The
        notarization upload has not been run** (it sends the binary to Apple); that is the one
        part of the pass criterion still open.
      - **In Live 12.2.7 on the OP-1 over USB-C:** it loaded (Live's log: "plugin processor
        successfully loaded"), the host reports playing, tempo 120 and the beat advancing, and
        the OP-1's monitor showed the generated `CONTROL 01 10 ...` pan values. A second copy
        sent to the IAC bus arrived at about 48 CC/s. Messages are timestamped sends.
      - **One unexplained first run:** the first build, loaded into a Live session that had
        been open for hours, put nothing on the OP-1's monitor. After a Live restart, with the
        same send path plus logging and an IAC mirror, it worked (the log shows the port found);
        **the original build, rebuilt from its commit, also worked after a restart** (with the
        two old probe tracks deactivated), so the first failure did not reproduce and its cause
        is not established. Suspects: the port is
        looked up once, when the plug-in is activated, so an endpoint that appears later or goes
        stale is never found (V3 must look it up again, and on a CoreMIDI change
        notification); or a stale plug-in copy in the long-running Live. V3 now looks the port up
        again every second and was tried by unplugging and replugging the device (below). The user
        confirms no automation ("Device On" or other) was in the set for that first run, so that is
        not the explanation; closed, not pursued further.
      - Known gaps in the spike, all on the plan: no parameters, state or presets (Live logs
        "couldn't get processor state: not implemented"), no panel, no port picker, a hard-wired
        slot, and `render` is fed no host events (no on-note one-shots).
- [x] V1 🤖 **Neutral event input** (done 2026-12-03 on `feature/render-core-neutral-events`, `71f9a1a`; **a Logic pass by you is still open**, see below) on `LfoRenderCore.render`, a separate change to the *shipping*
      Audio Unit: it must pass the parity, restatement and real-time tests, `auval`, and a Logic
      check, and be mergeable without the VST3. Do it as its own PR.
      **V1 result:** `LfoRenderCore.render` gained an `inEvents:count:` entry point over a new
      `LfoInEvent` (a parameter change or a MIDI message); the Audio Unit's `events:` entry
      point now converts its `AURenderEvent` list into a fixed 2048-event buffer and calls the
      same body, so `OP1LFOHeroAudioUnit.swift` is **untouched**. The merge, the note-on trigger
      and the pass-through are the same code. Eight new tests pin the two paths to identical
      output (parameters, pass-through order, mixed lists, one-shot triggers, nil and negative
      counts, the length cap, overflow counted in `inDropped`). **380 tests pass on iOS and on
      macOS** (the real-time, parity and restatement suites included, so `@_noLocks` still
      accepts the render path), and **`auval` passes twice** on the changed build. Not done:
      a pass in Logic with a real project (yours), and the PR (not opened; your call).
      The change is not on this branch yet: merge `feature/render-core-neutral-events` before V2.
      Side effect worth knowing: running the Mac tests from a second worktree **re-registers that
      worktree's plug-in over yours** (it did, and I restored the original with `pluginkit`).
- [~] V2 🤖 **VST3 shell** (built and validator-clean 2026-12-03; **not yet tried in Live**): ~96 parameters from `LfoParamTable` (same addresses, names and value
      strings), state and presets (the AU's state dictionary, so a preset means the same in both),
      `ProcessContext` → `LfoHostTiming` (tempo, `projectTimeMusic`, time signature, playing),
      parameter changes → `set`, incoming notes → the on-note one-shots, the kernel's events out.
      **V2 result:**
      - **V2a, on the shipping branch** (`d0652ca`, `feature/render-core-neutral-events`): the AU's
        parameter list lived inside `LfoParameterTree` in the AU glue, so the VST3 could not have
        shared it. It is now `LfoParamDescriptors.all` (shared engine code; the AU builds its tree
        from it), and the state upgrade is `LfoStateMigration.migrate`. **`auval`'s published
        parameter listing (96 parameters, ID hashes, names, ranges, strings, groups, presets) is
        byte-identical before and after**; 388 tests pass on iOS and macOS.
      - **V2b, the shell** (`tools/vst3-engine/`): the C interface now covers events, the
        descriptors, presets, state and device port names; the VST3 exposes the 96 parameters (ids =
        engine addresses, one unit per lfo and "stop", menus as string lists, bpm and 0-99 as ranges),
        the factory presets as a program list, the JSON state, `ProcessContext` → host timing, parameter
        changes and notes → engine events, and timestamped CoreMIDI out to the current device's port.
        **Steinberg's validator: 47/47** with real parameters and state; a host-less C++ harness checks an
        LFO configured only through parameter events, notes passing through in time order, state round
        trip, migration and presets.
      - Decisions: parameter ids are the engine addresses (frozen with them); notes pass through to the
        device (a MIDI clip on the track plays the device, in step with the LFOs); the class id is still
        the spike's (never released), and **freezes at the first release**. A program change applies
        the preset in both the processor and the controller from the same table.
      - Not done: any panel (V4), the port picker and hot-plug (V3; the port is still looked up once),
        `Live` trial of parameters, presets, save and reopen, and notes through the plug-in (V5).
      - **First look in Live 12.2.7 (2026-12-03):** the engine ran from the plug-in's default state
        (the "screenshot" preset's three LFOs) and changed the OP-1's parameters (user: "pass").
        **Automation is not reachable yet**: the track's automation Control chooser lists only
        "Device On". Per Ableton's manual
        ([Using Plug-Ins](https://www.ableton.com/en/live-manual/12/using-plug-ins/)), Live shows up to 64
        of a plug-in's parameters as sliders and, above that, opens an **empty panel that the user
        fills by "Configure"-ing**, i.e. by touching controls in the plug-in's own window; the
        automation chooser lists only what is configured. This plug-in publishes **96**, and has no
        window yet, so there is nothing to touch. **Consequence for V4:** the panel is not just
        polish, it is how Live users reach automation. Every edit in it must go through the
        controller's `beginEdit` / `performEdit` / `endEdit`, or Live neither configures nor records
        it (the AU panel's `.touch` / `.release` events are the same idea). Worth checking whether to
        publish fewer than 65 parameters to Live (for example by leaving the three per-device param
        menus as one visible menu), which would fill the panel automatically.
- [x] V3 🤖 **MIDI output** (done 2026-12-03; unplug and replug tried in Live, below): find the port from the device profile's name tokens; a port picker
      saved in the state; hot-plug (unplugging leaves stale endpoints, see `tools/midi/README.md`);
      every send timestamped (now + the event's sample offset, as in E8); on stop, the existing
      hold / return-to-rest; post `PluginPresence` so the app's two-senders warning works.
      **V3 result so far:** `PortRouter` in the shell owns the CoreMIDI client and port and, once a
      second on its own timer (never the render thread), looks for each of the three devices' ports again,
      skipping offline endpoints, and posts `PluginPresence` for a device it has sent to since the last tick
      (the app's two-senders warning). The render thread only reads an atomic endpoint and calls `MIDISend`.
      CoreMIDI's own change notification was not used: it reaches only a thread with a run loop, which a
      host may not give a plug-in. So an unplugged and replugged device is found again within a second,
      with no reload (the unexplained first run of V0 was the port looked up once). The log says
      "olfh: device N port found / lost" on each change.
      **V2 in Live:** notes in a MIDI clip on the track reached the OP-1 (three notes, on channel 1), and the
      device's own on/off switch stops and starts both the LFOs and the CCs. **Also found:** the shipping
      project builds in **Swift 5 language mode** (`SWIFT_VERSION = 5.0`); the library build now does too
      (Swift 6 rejected `PluginPresence`'s monitor class, and building the engine in a different mode
      than it ships in would have been the wrong fix). Not yet tried: save and reopen a set.
      **V3 in Live (OP-1 over USB-C, unplugged for 11 s while playing):** the log says "device 0 port lost"
      at 14:52:50 and "port found" at 14:53:01, the plug-in was not reloaded, and the presence posts
      stopped for exactly that stretch and resumed the second the port came back. **Not verified:** that
      the OP-1's monitor resumed (not reported). **Correction to what I first concluded:** the other
      gaps in the posts (3-4 s long, outside the unplugged stretch) were **not** the engine sending only on
      a change of value, as I wrote first. The Live set had a **stepped "Device On" automation lane**
      on the track (off, on, off, on over the 5-bar loop), and a switched-off device is not processed,
      so it posts nothing: that explains them, and also why the test needs that lane cleared. The change
      I made on that wrong reading stays, because it makes the VST3 follow the Audio Unit's presence rule
      (post for the current device while the host is playing and something has been sent, or while
      something went out in the last 3 s), but the "slow LFO makes the warning flicker" problem was
      **never demonstrated**. Built and validator-clean, **not yet seen in Live**. The port-lost and
      port-found log lines come from the router's own timer, so the automation did not touch them.
      **For every Live test of this plug-in: clear or deactivate automation on the track first.**
- [x] V4 🤖 **Panel** (done 2026-12-03, tried in Live; the port picker is not built, see below): decouple `LfoPanelSource` from the AU type, host the SwiftUI panel in an
      `IPlugView` (`NSView`, resizing, Live's window rules), add the port picker, and a status
      line for Live: stopped, no port found, and "turn off this port's *Track* output in Live's
      MIDI settings" (the conflict found in E7; the plug-in cannot see that switch).
      **V4 result so far** (`tools/vst3-engine/`): the full shipping SwiftUI panel (`LfoPanelView`,
      `LfoChipText`, `Theme`, `WaveformView`, not copied) is compiled into the library with a small Swift
      host (`OlfhPanel.swift`) that puts it in an `NSHostingView` the C++ shell adds to the host's window
      (`IPlugView`, `CPluginView`, NSView only). **Edits:** the panel's `.touch` / `.value` / `.release`
      become `beginEdit` / `performEdit` / `endEdit` on the controller (and update the controller's own
      value), which is what lets Live configure, record and automate a parameter; reads come from the
      controller's parameters. **Live state** (waveform, tempo, per-slot levels, "running") comes from the
      engine, which the processor now creates in its constructor and shares with the controller through
      a message (an id into a process-wide registry; each side holds a reference). The footer says
      "midi out: <device token>" or "no <token> port found" from the router. **Checks:** validator 47/47,
      host-less C++ harness, and `panel_smoke` (the panel attached to an off-screen window with the
      engine running at 120 bpm renders correctly: header, three live LFOs, slot list, editor, footer).
      Found on the way: the events buffer was sized in code I moved, and the validator's
      parameter-change test crashed on a null pointer; fixed. **No decoupling of the panel from AU
      types was needed** (the plan expected one): the library is macOS-only and the AU types exist there.
      Not done: the **port picker** (the device's port is still chosen automatically by name), keyboard
      behaviour inside Live's window (typed values), window resizing.
      **In Live 12.2.7 (2026-12-03):** the panel opens from the device title bar's wrench in a floating window
      ("op1 lfo hero/3-op1 lfo hero") and matches the Logic panel (header, waveform, slot list, editor,
      footer: "stopped: press play in your host · midi out: op-1"). Live's own device strip stays empty
      (96 parameters > 64, so no automatic sliders) and **a VST3 cannot draw into it** (only Max for Live
      can), so there is no way to put a "mini display" there. "Configure" (the hand icon) works: touching a
      control in the panel adds it to the strip as a slider (it took "1 track", "1 invert", "1 on",
      "1 op1 param"), which is also what makes it appear in the automation chooser. **The user does not
      like how Live shows them** (enumerated parameters as a slider with a triangle and the value as
      text), accepted for now. What is ours to improve: the parameter names, their order, and a short
      title for narrow displays (`shortTitle`); not how Live draws a menu.
      **V4 in Live, user checks (all pass):** with the panel open the waveform and the bpm readout move on
      play; a change in the panel (center, track) reaches the OP-1's monitor; typing a value (double-click
      a number, Return) takes; a configured parameter ("1 on") appears in the automation Control chooser
      and automates. The **port picker was not built**: the automatic match by device name has worked on
      the OP-1; build it if a second device of one kind, a Bluetooth port name, or a request makes it
      worth it (a VST3-only bar around the shared panel would do it without touching the Audio Unit's).
      **Port picker (2026-12-03, built, not yet tried in Live):** a bar under the shared panel, "midi port
      [auto ▾]", in the VST3 only (the Audio Unit's panel is untouched: in an AU the host routes the MIDI).
      The menu lists the online MIDI destinations; the choice is per instance, applies to whatever device
      is selected, is told to the processor by a message (`olfh.port`) and **saved in the plug-in's state**
      (`olfh.port` beside the engine's values; a state with none means "by the device's name"). A chosen
      port that is not there shows "not found" in orange and the footer says no port. Also fixed, from
      Live's log: it warned that `setProcessing` was not implemented and could not map the program-change
      parameter to a MIDI channel (now `getUnitByBus` answers for the event input). Checks: validator
      47/47; the harness round-trips the chosen port through the state; `panel_smoke` renders the bar.
      **Port picker, revised after the user's first look (2026-12-03):** the bar under the panel was ugly
      ("it works"), so it moved into the footer row after "on stop", drawn like the panel's own menus, and
      the status shortened from "stopped: press play in your host" to "stopped". That needed a hook in the
      **shared** panel (on the shipping branch, `bab7012`, `4568b19`): `LfoPanelSource.footerMenu`
      (default nil) and `LfoPanelMenu`, a fixed-width field that cuts a long name in the middle
      ("Akai Net…Control" vs "Akai Net…- MIDI"; tail-cutting made two Akai ports read the same). **The Audio
      Unit has no such menu: the Mac app's own panel snapshot (`--panel-snapshot --stopped`) is byte for byte
      identical before and after (sha 1b8212824d5895f2)**, and 388 tests pass on iOS. The footer's "midi out:
      <port>" text, which repeated the menu, now says something only when there is a problem ("no op-1
      port found"). Rendered host-less (`panel_smoke`, with `STOPPED`, `PORT`, `DETAIL`) for a long name, the
      stopped state and the no-port case; **not yet tried in Live**.
      **Port picker in Live, user checks (2026-12-03, all pass):** the footer reads as intended ("midi port"
      beside "when stopped" and "on stop", "stopped" at the right); choosing IAC Driver Bus 1 moves the output
      there (checked from the Mac: CC 46 and 48 on channel 1 at about 20 messages a second each, and the
      clip's notes passing through, on the IAC bus, with the OP-1's monitor quiet); "auto" and the OP-1
      both reach the OP-1; the choice survives saving and reopening the set. With the OP-1 off or unplugged
      the footer said "stopped · no op-1 port found" and the menu did not list it (correct). Live's log no
      longer has the `setProcessing` or program-change-mapping warnings, and says "Found 16 program change
      parameters for plugin op1 lfo hero".
      **Logic pass of the shipping changes (2026-12-03, user, all pass):** with the build that has the neutral events,
      the shared parameter list and the footer hook registered, Logic Pro shows the panel as before, opens an
      existing project with its saved settings, lists the presets under **Setting → AU Presets** (three, now
      "pulse flute-peggios" first, then the other two) and the status row says "stopped" (the AU's
      wording changed to match the Live plug-in's). The status row's "midi out connected" stays: Logic has no port
      menu, so it is the only place that says whether the host's MIDI out is wired. Also changed in that round:
      the first factory preset was renamed "screenshot" → "pulse flute-peggios" (contents and position
      unchanged). 388 tests pass on iOS and macOS, `auval` passes, and `tools/au-host/audiff` against the
      earlier build differs only in that preset's name. The user keeps this build registered.
      **Device auto, the track rule and the new defaults in Live (2026-12-03, user, pass):** with a TP-7 and then
      an OP-1 plugged in, hot-swapping between them made the **device** menu and the **midi port** menu read
      "auto (tp7)" then "auto (op1)" correctly; the track buttons a parameter cannot use are dimmed (no m on
      volume, no 1-4 on pitch bend); a new instance says "on stop: reset". Why the TP-7's pitch bend did nothing
      before: it is a master-only control, the slot was on track 1, and the engine had no output for that
      pairing. The engine now drives the master for a master-only parameter whatever the track says, and the
      panel shows and enforces it. Logic got the same device menu ("auto (...)" from a scan of the MIDI
      destinations by the profiles' name tokens) through one shared rule, `LfoDeviceAuto`.
      **Per-device LFOs (2026-12-03, built and tested; not yet tried in Live or Logic):** the user found that LFO
      1, 2... carried over when the device changed, and asked for a saved set per device. Each device now has its
      own block of 8 slots: the OP-1's is the original (addresses 100-259), the TX-6's starts at 300 and the TP-7's at
      500 (`LfoParamAddress.blockBase`, `slot(_:_:device:)`); the engine builds only the active device's block
      (`rebuild`, `apply`), and a device change swaps the whole set. The TX-6 and TP-7 sets **start with every LFO
      off** (the user's call: so plugging a device in moves nothing); the OP-1 keeps its three. Published
      parameters: 96 -> **224** (the header, the OP-1's lfos, 72 for each of the other two, the stop group).
      **Migration (state version 5):** a state from before had one shared set; each device's block starts as that
      set, with that device's own param, so a project behaves as it did and then diverges. Factory presets
      stay the OP-1's and touch only its block. **A mistake caught by auval:** my first version kept the old
      per-device `param` addresses (offsets 10 and 11) as aliases of the new ones and published both; `auval`'s
      "parameters retain value" check failed on exactly those 16, because two published parameters shared one
      storage cell. The old pair is no longer published (only read from a saved state); the AU is unreleased, so
      nothing public depends on them. Checks: 402 tests pass on iOS and macOS (new: defaults off, each device keeps
      its LFOs, the version 4 -> 5 migration, track rules); `auval` passes (224 parameters); the host-level MIDI of the
      OP-1's run differs from the original build only by three messages at the stop (the new on-stop reset).
      Also decided in this round: new instances default to **on stop: reset**, untouched LFO centres are **49**.
- [ ] V5 🙋 **Test in Live on the Mac:** write and read automation, save and reopen a set,
      presets, loop, tempo change, stop mid-run, several instances, 128 / 512 / 1024 buffers, the
      OP-1, and the TX-6 and TP-7 if you have them. This is the part only you can do.
- [~] V6 🤖/🙋 **Package** (signed, **notarized and stapled** 2026-12-03; the docs page is drafted; release steps and the decision in V7 are open): arm64 + x86_64, Developer ID signing and notarization (the Apple
      Developer membership you have covers it), installer or DMG, install to
      `/Library/Audio/Plug-Ins/VST3`, uninstall, a "Live setup" page in the docs. **Not
      distributable through the Mac App Store** (it cannot install into the plug-in folders), so
      it is a separate download, not part of the App Store record.
      **V6 so far** (`tools/vst3-engine/package.sh`, `dist/install.txt`): the bundle is now **"op1 lfo hero.vst3"**,
      identifier `com.andrewralon.op1-lfo-hero.vst3` (**freezes at the first release**, with the class ids),
      version **1.2.0** (the apps' version), copyright "© 2026 andrew ralon". The script builds the engine
      library and the VST3 (universal arm64 + x86_64), runs Steinberg's validator (47/47), signs the bundle with the
      **Developer ID Application** identity and the hardened runtime (found in the keychain), and makes a 1.0 MB
      disk image (`op1-lfo-hero-1.2.0-vst3.dmg`) with the bundle, a shortcut to `/Library/Audio/Plug-Ins/VST3`
      and a read-me. Checked: the image's signature, the bundle inside verifies, `spctl` says "Unnotarized
      Developer ID" (expected). **No pkg:** the keychain has no "Developer ID Installer" identity, and an image
      needs none. **Notarization not run** (it sends the file to Apple): the script does it, and staples, when given
      a notarytool profile or the App Store Connect key variables fastlane already uses. **Open:** the "Live
      setup" page for the docs; an uninstall note; whether the image should install to the user or the system
      folder (it offers the system folder, which asks for a password; the user folder needs none).
      **Notarization (2026-12-03):** `package.sh`, run with the App Store Connect key fastlane uses (loaded from
      `ios/fastlane/.env`, never printed), built the release in its own folder (`build/cmake-dist`, dev link off,
      so a running Live's copy is untouched), validated it (47/47), signed it, and submitted the disk image:
      **status Accepted** (submission id c09f0349-248b-45dd-bd6e-a5fd6b3e2c22), stapled, and `spctl` says
      "Notarized Developer ID". So **a Swift library inside a C++ VST3 does pass Apple's notary service**, the
      last unproven part of V0's pass criterion. The image is 1.0 MB: `build/dist/op1-lfo-hero-1.2.0-vst3.dmg`
      (not committed; rebuilt by the script). It holds the signed bundle, a shortcut to the system VST3 folder and
      a read-me. A side note: sourcing the `.env` printed `unmatched "` at line 21 (harmless here).
      **The probe is gone from the branch** (`tools/vst3-probe/`, the JUCE experiment), and its installed copy
      went to the Trash on 2026-12-04.
- [~] V7 🙋 **Decide how it is released.** Decided 2026-12-04: **not in 1.2.0**; **paid**, sold outside the App
      Store. It cannot come with the App Store purchase: guideline 2.4.5(ii) says a Mac App Store app "cannot
      install code or resources in shared locations", and `~/Library/Audio/Plug-Ins/VST3` is one (2.4.5(iv) and
      2.5.2 agree; the sandbox could not write there anyway). Shipping a VST3 inside the app for the user to copy
      out risks rejecting the whole 1.2.0 submission. The plan, when it is picked up:
      - [ ] L1 🙋 Pick the store, a merchant of record so VAT and sales tax are handled: **Lemon Squeezy** or
            **Paddle** (software stores, license keys built in), **Gumroad** (simplest), or a plug-in store
            such as Plugin Boutique (bigger cut, their audience). Pick the price, and whether App Store buyers
            get it free (a discount code, or L3's "the app is installed" check).
      - [ ] L2 🤖 **Offline license key**: the store issues a key (or a key signed with our private key); the
            plug-in checks it with an embedded public key, no server, no network. A "license" field behind the
            panel's "?". About a day.
      - [ ] L3 🙋/🤖 What an unlicensed copy does: a trial (full for N days), or LFOs that stop after some
            minutes. Optionally unlocked when the App Store app (with its receipt) is on the Mac.
      - [ ] L4 🤖 Release: `package.sh` (already notarized), the store's download, `docs/live.html` linked from
            the home page, buyers emailed each update by the store.
      - [ ] L5 🙋 Test in Live: buy, download, enter the key, the trial's end.

Rough effort: V0 1-2 days, V1 1, V2 3-4, V3 2, V4 3, V5 2 (your time), V6 3: **about three
weeks of focused work**, most of it before anything is visible. Only V0 is worth committing to
now.

### Rules the VST3 inherits

- **Frozen at its first release**, like the AU: the VST3 class ID (a new GUID, never the AU's
  `aumi`/`olfh`/`Arln`), parameter addresses and meanings, the state format, preset order, the
  presence notification name. Live sets store all of them.
- **Same version number as the iOS and Mac apps** (`notes/SHIPPING.md`).
- The render path stays real-time: `@_noLocks`, no allocation, nothing new that waits. The C++
  shell must not allocate or lock in `process()` either.
- A hardware port written by two things at once is a bug: the shell must never open a port Live
  has switched on without telling the user, and the app's "plug-in is sending" warning must see it.

### Risks, most likely first

1. **Swift inside a VST3** (V0): linking, the Swift runtime on macOS 14+, notarization. Never
   done here.
2. **Live's own port handling:** the *Track* switch conflict is a setup step users can get wrong;
   the plug-in cannot detect it. Mitigation is the status line and the setup page.
3. **Touching the shipping AU** (V1): a regression there costs more than the whole VST3 gains.
   Mitigation: its own PR, the existing test suites, `auval`, a Logic pass.
4. **Windows users** get nothing from this. If that matters, it is a separate C++ port of the
   kernel with a different MIDI layer.
5. **Live-only behaviour not yet seen:** loop, tempo changes and a stop mid-run were never run
   against the probe.

Delete `tools/vst3-probe/` after E5 unless the port goes ahead. The probe is not a product and
must never be shipped.

---

# OP-1 Field: tape level, master EQ, sustain, pitch bend

> 🟢 **Built 2026-10-23, unit-tested; not yet checked from the app on the iPad.** Written 2026-10-23 from a comparison of the OP-1 Field MIDI
> reference (https://teenage.engineering/guides/op-1#midi-reference) against the OP-1 profile in
> `DeviceProfiles.swift`, then revised the same day after probing a real OP-1 Field over
> Bluetooth with `tools/midi/sweep`. Sustain, pitch bend, master EQ and record level were all measured (below).
> The OP-1 transmits nothing and echoes nothing, so delivery can only be confirmed by watching or
> listening to the device.

## Context

The OP-1 profile covers CC 7, 9, 10, 46-61, 70-77, 82 and 83, tempo through the app's own clock,
and the clock/start/continue/stop/SPP transport messages. The reference lists more. The first batch
to add is the ones that fit the existing LFO parameter system: **tape record level (CC 78), master
EQ low/mid/high (CC 90-92), sustain (CC 64) and pitch bend**, the last modelled exactly the way the
TP-7's playback speed already is (one master-level bend).

The parameters themselves are profile data: CC numbers live only in `DeviceProfiles.swift`, and
`Controller.send` already handles `.cc` and `.pitchBend` bindings. **One small engine change is
needed** so that stopping an LFO leaves these parameters somewhere sensible — see "Rest value".

## Measured on hardware (2026-10-23, OP-1 Field over Bluetooth)

| finding | detail |
|---|---|
| **Sustain** | CC 64 = 127 holds notes; 0 and 63 release. Behaves like a piano pedal, so ≥ 64 is down. Exactly 64 was not sent; it is taken from the reference. It does nothing to tape playback, only to what is played live on the selected instrument (confirmed 2026-10-25). |
| **Pitch bend is global, on channel 1 only** | Bend on ch 1 moves the **selected instrument's live notes**. Ch 2, 3 and 4 do nothing: not the instrument, not the tape loop, not any other track (three runs each of 2, 3, 4). Channels 5-16 were not swept. |
| **Pitch bend never touches the tape** | Neither recorded nor played-back material moves, only notes being played now. It presumably uses the instrument's portamento / bend-range settings (T2 envelope screen); that link is a guess. |
| **Bend is a held level** | One `E0 7F 7F` stays in effect with nothing re-sent: held 3 s in one test, then held 30+ s in another through releasing keys and switching instrument. It only cleared when the patch was reset on the device (no recentre was sent). A bend LFO that merely stops sending therefore leaves the pitch wherever it last was. The exact no-bend value is **8192** (`E0 00 40`); 0-16383 has no integer midpoint. |
| **Master EQ (CC 90, 91, 92)** | All three move the matching knob on the OP-1's EQ screen and audibly change the sound. **64 is dead centre on all three.** |
| **Record level (CC 78)** | A global level, moved by the same CC on **channel 1 and channel 4** (two runs on 4), as the reference's "any channel" says. It drives the red record-level line on the tape screen and the volume of whatever the synth or drum engine is playing live, so it would set the level recorded to tape. Tape *playback* is unaffected. The app's binding (wire channel 0) is the one verified byte-for-byte: `B0 4E 00`, `B0 4E 7F`, `B0 4E 40` gave bottom, top, middle on the red line and in the sound. TE's guide calls it both the recording level and "the main level for Synthesizer and Drum sounds". No default is published and the device reports nothing back, but it resets on startup to a fixed position: CC 95 (about 75% up the line, measured from photos; see Parameters). |

So the original plan's per-track pitch bend was wrong: the reference's "accepted on channels 1-16"
does not mean per-channel bend on this device.

## Parameters

Appended after the existing `lfo 1-4` params. The 20 existing ids and their order are a
persistence contract for saved LFO clips and must not change.

| id | name | short | binding | `restValue` (native) | `defaultCenter` (display) |
|---|---|---|---|---|---|
| `op1.recLevel` | rec level | rcl | `masterOnly`, CC 78, ch 0, continuous | 95 | 74 |
| `op1.eqLow` | eq low | eql | `masterOnly`, CC 90, ch 0, continuous | 64 | 49 |
| `op1.eqMid` | eq mid | eqm | `masterOnly`, CC 91, ch 0, continuous | 64 | 49 |
| `op1.eqHigh` | eq high | eqh | `masterOnly`, CC 92, ch 0, continuous | 64 | 49 |
| `op1.sustain` | sustain | sus | `masterOnly`, CC 64, ch 0, `.switching(SwitchEncoding())` (127/0, threshold 64, as OP-1 mute) | 0 | — |
| `op1.pitchbend` | pitch bend | pit | `masterPitchBend(..., channel: 0)` — master-only, no track binding, **14-bit** | **8192** | 49 |

- Reuse the file-private `masterOnly(...)` and `masterPitchBend(...)` helpers. No track-bend
  variant. CCs 64, 78 and 90-92 collide with nothing on channel 0 (7, 9, 10, 46-61, 70-77).
- **Pitch bend is a master parameter that acts before the tape.** It only affects what the
  instrument is playing live, so an LFO on it does nothing to anything already recorded. The picker
  calls it `pitch bend` (the OP-1's own word, and the same label the TP-7 uses); the "live notes
  only, not the tape" caveat lives in the README and RESEARCH.md entries instead.
- Sustain gets no `defaultCenter`: a centre means nothing on a two-state switch.
- **Record level rests at its startup default: MIDI 95** (95 / 127 = 74.8% of max, about 75%; 74
  on the 0-99 display scale). The device resets to that level on power-up and the guide does not
  publish it, so it was measured from photos of the tape-screen record-level dot, aligned on its red
  line. Against the startup photo, a photo after sending CC 78 = 95 differs by -0.1 of a step and
  one after sending 96 by +0.6, which fits 95 and not 96. MIDI 78 was also sent and sat far below.
  `defaultCenter: 74` starts a new LFO there; plain conversion of display 74 already gives exactly
  95, so the neutral snap is a no-op for this parameter. Named "rec level" rather than "tape level"
  because it does not touch tape playback.

## Pitch bend is 14-bit end to end

**Problem.** Every LFO value is currently rounded to a whole number 0-127 *inside the LFO
evaluation* (`AutomationEngine.evaluate`, the two `.rounded()` clamps), and the centre and depth the
user sets are quantised to 128 steps by `uiToMidi`. `Controller` then stretches that to 14 bits. So
bend has 128 distinct positions, spaced ~129 apart, and the exact centre 8192 is unreachable from a
running LFO. This is true of the TP-7's bend today.

**Change.**
- `ParamSpec` gains `var valueMax: Double = 127` — the top of the parameter's native range. Bend
  sets `16383`. Everything that carries a parameter value (`LfoClip.centerValue`, `depth`,
  `originalValue`, `restValue`, the `evaluate` clamp, `DeviceProfile.clamp`) is in these **native
  units**. Tempo stays in BPM as now.
- `evaluate` clamps to `0...spec.valueMax` and rounds **once**, to a whole native unit. That one
  rounding is unavoidable (the wire carries an integer) and is the only one: nothing passes through
  a 7-bit value on the way.
- `Controller.send(.pitchBend)` stops scaling: it takes the native 0...16383 value, rounds once and
  splits it into two 7-bit bytes. The `* 16383 / 127` stretch is deleted.
- Display to native for 14-bit parameters is linear, `d * valueMax / 99` (depth 99 = full scale;
  inverse `native * 99 / valueMax`, rounding down, as `midiToUI` does). 7-bit parameters keep
  `uiToMidi`/`midiToUI` exactly as they are.
- **Neutral snap.** The 0-99 slider cannot express 8192 (it has no 49.5), and linear would put
  display 49 at 8126. So when a parameter declares both `defaultCenter` and `restValue`, the slider
  position `defaultCenter` converts to **exactly `restValue`**; every other position is linear.
  A new bend LFO therefore starts centred on exactly 8192, and the EQ bands on exactly 64
  (was 63). Slider positions either side of it step ~165 units apart for bend; that is a limit of
  the slider, not of the LFO.

**Persistence.** Saved `tp7.pitchbend` chips hold centre/depth/original in 0-127. A one-time
migration (flag in `UserDefaults`, same hook as `legacyParamIdMap`) rescales centre and depth by
`16383 / 127`, rounded, and sets `originalValue` to **8192** — what the old restore was reaching
for. Without it a saved chip would sweep a 128th of its range. The OP-1 bend is new, so it has
nothing to migrate.

## Rest value and ending an LFO

**Problem.** When a chip is paused, deleted or finishes, "previous" restores the chip's
`originalValue`. For a generic parameter the app has nothing better than the chip's own centre
(`AppState.capturedValue`, `.generic` case), because the OP-1 reports no state. With the default
centre that leaves sustain **down**, an EQ band **boosted**, and bend **off-centre** — and bend, as
measured above, stays that way until something sends 8192.

**Change.**
- `ParamSpec` gains `var restValue: Double? = nil`, in native units, documented next to
  `defaultCenter`: `defaultCenter` is where a *new* LFO's centre slider starts (display units);
  `restValue` is what the parameter goes back to when the LFO *stops* (native units).
- `capturedValue`'s `.generic` case returns `spec.restValue ?? fallback`, so "previous" sends the
  neutral value for sustain, EQ and bend.
- **No override.** "on pause" / "on finish" keep their documented meaning for every parameter,
  bend included: `previous` sends `restValue`, `center` sends the chip's centre, `hold` sends
  nothing, and a user who chooses `hold` or `center` gets what they asked for. Because a new bend
  LFO's centre starts at exactly 8192 (neutral snap above), `center` also ends at exactly 8192
  unless the user moved the slider.
- `masterPitchBend` sets `restValue: 8192`, so the TP-7's bend ends exactly at 8192 on `previous`
  as well.

**Not covered.** The device holds the level, so choosing `hold`, a force-quit, a crash or a Bluetooth drop in the
middle of a bend LFO leaves the bend on (`hold` by choice, the rest by accident). Sending 8192 (or resetting the patch on the device) clears it; note that in
the RESEARCH.md entry and the help text.

## Tests

- `DeviceProfileTests` pins the OP-1 id list, short names, master capability and a 504-message
  coverage count over *all* `profile.params`. Scope those four to the 20 legacy ids and assert the
  legacy ids are a prefix of `profile.params`, so they keep guarding the old contract unchanged.
- Wire bytes (`RecordingDestination` pattern):
  - CC 78 / 90 / 91 / 92 on ch 0 at 0, 1, 63, 64, 126, 127, passed through; all `isMasterOnly`.
  - CC 64 snaps: below 64 sends `[0xB0, 64, 0]`, 64 and above sends `[0xB0, 64, 127]`.
  - Bend on both devices, in native units: 0 gives `[0xE0, 0, 0]`, 8192 gives `[0xE0, 0, 64]`,
    16383 gives `[0xE0, 127, 127]`; 8191.4 gives 8191 and 8191.6 gives 8192 (one rounding, no
    intermediate). OP-1 bend is master-only on ch 0 and unavailable on tracks 1-4.
  - The existing TP-7 bend assertions (`NewDeviceProfileTests` near 732-745) change from 0-127
    inputs to native inputs.
- 14-bit LFO: a bend LFO over one cycle at full depth produces more than 100 distinct wire values,
  stays within 0...16383, and includes values that a 128-step grid could not (not all multiples of
  ~129). A bend LFO centred by the neutral snap at depth 0 sends exactly `[0xE0, 0, 64]`. The EQ
  neutral snap sends 64, not 63.
- Ending an LFO, for bend, sustain and EQ alike: with the setting on `previous`, a paused,
  finished, stopped or deleted chip, or an ended preview, sends the rest value (`[0xE0, 0, 64]`,
  `[0xB0, 64, 0]`, `[0xB0, 90, 64]`). On `center` it sends the chip's centre, and for a bend chip
  left at the default centre that is exactly `[0xE0, 0, 64]`. On `hold` it sends nothing.
- Persistence: migrating a saved `tp7.pitchbend` chip rescales centre and depth and sets
  `originalValue` to 8192; migrating twice changes nothing.
- Every `restValue` lies within `0...valueMax`, and only `.generic`-role params set one (the mixer
  roles already have real captured state).
- `NewDeviceProfileTests.testOnlyPitchBendDeclaresACentre` fails for any `defaultCenter` that isn't
  on a master pitch-bend binding, and the EQ params now declare one. Rename it and allow pitch bend
  or the three EQ ids explicitly, so a stray centre elsewhere still fails.
- The inbound-collision test in `DeviceProfileStructureTests` should pass unchanged.

## Docs

- `README.md` MIDI reference: rows for CC 64, 78, 90-92 and a pitch-bend line (channel 1 only,
  live notes only).
- `RESEARCH.md`: the "Measured on hardware" table above, under "Hardware findings — OP-1 Field".
  `HARDWARE_CHECKLIST.md`: an entry for record level, and for sustain on tape playback (tested: no effect).
- `tools/midi/README.md`: add `sweep` to the tool table (it ships with this branch).

## Verification

1. Unit tests (`-only-testing:op1-lfo-heroTests`); rerun on a "Busy / RequestDenied" launch failure.
2. Simulator with `--uitest-reset --uitest-profile op1`: the six new entries appear in the LFO
   picker, all of them force the master (m) target, and bend and the EQ bands start near 49. The
   simulator has no MIDI, so this checks layout only.
3. Hardware (iPad + OP-1, `HARDWARE_CHECKLIST.md`):
   - EQ and sustain react as measured; stopping each LFO chip returns EQ to flat and releases
     sustain.
   - Bend: a slow bend LFO is audibly smooth (no 128-step staircase); pausing, stopping, deleting
     and finishing a one-shot each leave **no** bend with the setting on `previous` (and on
     `center` at the default centre); on `hold` the bend stays where the LFO left it, by design. Repeat on the TP-7 (speed returns to exactly 1x) since its values were rescaled.
   - Record level: an LFO audibly rides the level of the live synth/drum sound and the red line on
     the tape screen; tape playback is unchanged.

## Not in this batch

Still unimplemented from the reference, left for later:

- **Tape transport CCs** 84 (jump to start), 85 (jump to end), 86/87 (loop in/out), 88 (toggle
  loop), 104/105 (stop/play). Trigger buttons rather than LFO targets.
- **Patch actions** CC 62 (randomize) and CC 63 (reset). Destructive to the active patch, so keep
  them out of the LFO picker like the TP-7's record.
- **Mode and slots** CC 93 (synth/drum), CC 102 (slot select), Program Change, CC 79 (octave).
- **Metronome level** CC 81.
- **Drum-mode meanings of CC 46-53** (pitch, loop in/out, play mode; attack, gain, release,
  smooth). The app labels them as synth parameters only.
- **Notes**: Note On/Off and CC 123 (all notes off). Needs a keyboard UI, a different kind of
  feature from automation.
- CC 80 (tempo) is deliberately not sent; the app retunes its own clock.

---

# TX-6 FX I / FX II transport buttons

> ⛔ **Dropped 2026-10-18.** The blocking question below is answered: a TX-6 over USB-C in `midi control = in` **does** act on the app's play/stop (play starts its sequencer, play again restarts it, stop pauses it), so the premise that they "appear to do nothing" was false and replacing them would remove a working control. FX I / FX II toggles could still be added *alongside* play/stop (the enables already exist as LFO parameters); that is not planned.

> 🟡 **Deferred — not built.** The two unresolved questions below need hardware or a decision.


## Context

With a TX-6 connected, the transport row's play/stop buttons appear to do nothing. The idea is to
replace them with **FX I / FX II toggles** mirroring the two buttons on the device itself (photo:
`I` on dark navy, `II` on orange), wired to the FX bus enables.

We are **not building it now** — it is being recorded as a planned feature. Two things are
unresolved and both need hardware or a decision, so writing them down is the point of this task.

### What is actually known

- **The FX enables are verified.** `CC 82 = 127` on channel 8 switched FX I on and `0` switched
  it off, on hardware. Both buses already exist as params: `tx6.fx1.en` / `tx6.fx2.en`
  (`DeviceProfiles.swift`), master-only, `teSwitch` encoding.
- **"Play/stop do nothing" is unverified.** `CC 46` is documented as the TX-6's start/stop toggle
  and appears in the transport map, but `notes/RESEARCH.md` lists its behaviour as an open
  question — it has never been sent to a real device.
- **Play/stop are not obviously pointless.** They also send `0xFB`/`0xFC`, and the TX-6 *is*
  verified to follow the app's clock (68 -> 101 BPM). Those are how a clock-slaved sequencer would
  start and stop in time, so removing them may remove the only way to do that.
- **The device never reports state** (`mirrorsIncomingCC: false`), so the app must track FX on/off
  itself and can desync — the same hazard already recorded for CC 46.

## Blocking question: are play/stop actually useless?

`CC 46` is documented as the TX-6's start/stop toggle, but it has **never been sent to a real
device** — `RESEARCH.md` lists its behaviour as an open question. Play/stop also send `0xFB`/
`0xFC`, and clock-following *is* verified (68 -> 101 BPM), so those are how a clock-slaved TX-6
sequencer would start and stop in time. Removing them may remove the only way to do that.

The 30-second test that settles it: send `CC 46 = 127` on channel 7 with a sequence loaded on the
device, and watch whether its transport moves. `tools/midi/` has everything needed.

## Open design question

In the reference photo the FX I button is dark navy and FX II is orange. Unknown whether those are
the buttons' **fixed identities** or their **on/off state** — it decides the styling, and only the
device answers it.

## Implementation constraints

- **Profile-driven, not an `if tx6` branch.** Adding a device is meant to be a profile literal
  (CLAUDE.md). This wants a capability or a declared transport-row variant.
- **The app must hold the on/off state.** `mirrorsIncomingCC: false` — the device never reports
  it, so the buttons can desync from the hardware exactly like CC 46 already can.
- **Write the same params an LFO writes** (`tx6.fx1.en` / `tx6.fx2.en`), so a chip and a button
  press do not fight over the bus.
- **New accessibility ids** for UITests, alongside the existing `track<n>Button` / `masterButton`.

## Where the code goes

`ios/Sources/UI/TransportView.swift` — row 1 of both `TransportColumnView` (landscape) and
`TransportBarView` (portrait), which today hold `play.fill` / `stop.fill`.

---

<!-- previous plan — completed and shipped -->

# Fix: volume digits clipped in landscape

## Context

In iPhone landscape the two volume digits either side of the fader are cut off on their right
edge — the "9" and "0" of 90 both lose part of the glyph. Reported from a TX-6 screenshot at
812x375. Portrait is fine.

**Cause:** `volValueFont` is derived from `trackColW`, but the digits do not live in a track
column — they live inside the *fader*, which in landscape is what remains after the pan knob and
four hardcoded paddings. `trackColW` also ignores the gaps `TracksView` and `TrackStripView` add,
so it overstates the real strip width by ~18%. The font ends up sized for roughly three times the
space the digits actually have.

Portrait escapes it because the pan knob sits *above* the fader there, so the fader gets the whole
strip and each digit has ~45pt for a ~17pt glyph.

### Measured — iPhone 11 Pro landscape (812x375), TX-6, 6 tracks

| quantity | pt | where from |
|---|---|---|
| `trackGapUnit` | 5.68 | `screen.width * 0.007` |
| `transportColW` | 110.32 | `(812 - 7 * 5.68) / 7` |
| strip content width | **98.95** | column 110.31 minus the strip's own 2x5.68 |
| `trackColW` (the metric) | 116.95 | **overstates the real width by 18%** |
| pan knob + `.padding(.leading, 6)` + `.padding(.trailing, 4)` | 54.44 | TrackStripView:42-44 |
| fader `.padding(.horizontal, 6)` | 12.00 | TrackStripView:53 |
| **fader width** | **32.51** | 98.95 - 54.44 - 12 |
| space per digit | **9.25** | `32.51 / 2 - volValueSpacing 7` |
| glyph width at 28pt | **16.8** | monospaced advance ~0.6em |

Short by 7.5pt — about half the glyph, which is what the screenshot shows.

**iPad landscape is worse and also broken** (untested by the user so far): ~19.5pt available
against ~34.8pt needed at the 58pt cap. That cap has never actually been rendered.

## Approach

Reclaim the padding first, as requested, then let the font size itself from the space that is
genuinely left. The four hardcoded paddings total only 22pt, so padding alone cannot fully close
a 7.5pt deficit while leaving any breathing room — trimming them to ~8pt yields 16.05pt per digit,
still 0.75pt under. A font of ~26pt closes it, a 7% reduction that is not perceptible.

Crucially the font stops being a guess: it is computed from the width that exists, so every device
and orientation is correct by construction rather than by a cap that happens to fit.

### 1. `ContentView.swift` — LayoutMetrics

- Add `var hasPan: Bool = true`, passed at construction from `app.profile.caps.hasPan` alongside
  the existing `trackCount` (ContentView.swift:186). The TP-7 has no knob, so its fader gets the
  whole strip and its digits can be larger.
- Add `stripContentW` — the *real* width one strip's content gets, subtracting the gaps
  `TracksView` and `TrackStripView` add. Verified against the measurement above (98.95).
  `trackColW` stays as-is for callers that want the nominal column.
- Add `stripInnerPad` and `panFaderGap`, both fractions of `trackGapUnit` (~0.5), replacing the
  hardcoded 6/4/6/6. Keeps the CLAUDE.md rule that leaf views hold no pt literals.
- Add `faderColW`: `stripContentW` minus the pan knob and those paddings in landscape when
  `hasPan`; the full `stripContentW` otherwise.
- Redefine `volValueSpacing` as `faderThumbW / 2` — the clearance that keeps a digit off the
  thumb, which is what it is actually for. Equals today's 7pt at the reference size, and removes
  the circular dependency on the font.
- Redefine `volValueFont` from the space per digit: `(faderColW / 2 - volValueSpacing) / 0.6`,
  still capped by the existing `isIpad ? 58 : 28` so nothing grows beyond today's sizes. 0.6 is
  the monospaced advance ratio and wants a named constant with a comment.

### 2. `TrackStripView.swift` — landscape branch (lines 36-55)

Replace `.padding(.leading, 6)` / `.padding(.trailing, 4)` on the knob and
`.padding(.horizontal, 6)` on the fader with the new metrics. Portrait is untouched.

### 3. `VolumeFaderView.swift` — safety net (lines 65-76)

Add `.lineLimit(1)` and `.minimumScaleFactor(0.8)` to both digit `Text`s. The 0.6 advance ratio is
an approximation; this guarantees a glyph shrinks rather than clips if a future size lands outside
the estimate. Cheap insurance against exactly this class of bug returning.

### Expected results

| device / orientation | digit space before | after | font |
|---|---|---|---|
| iPhone landscape, TX-6 | 9.25 (clipped) | ~16.1 | 28 -> ~26 |
| iPad landscape, TX-6 | ~19.5 (clipped) | ~23.4 | 58 -> ~39 |
| iPhone portrait | ~45 | unchanged | 28 (capped) |
| TP-7 landscape (no pan) | — | wider still | capped |

## Verification

1. `xcodebuild test ... -only-testing:op1-lfo-heroTests` — 156 tests must stay green (layout is
   untested there, but the profile/metric plumbing must not break).
2. Landscape screenshots via the existing UITest, which writes to `/tmp/claude-ss/`:
   `-only-testing:op1-lfo-heroUITests/HelpSettingsUITests/testLandscapeLayout`, run with
   `--uitest-profile tx6`, then `tp7` (no pan knob) and `op1` (4 tracks, widest strips).
3. Repeat on an iPad simulator — the case predicted to be broken today, so it is the one that
   proves the formula rather than the cap.
4. Read the digits in each PNG: both glyphs whole, clear of the thumb, still legible.
5. On device, drag a fader through 0-99 and check no digit clips at any value (11, 88 and 90 are
   the widest glyph combinations).

---

# Multi-device support: OP-1 Field + TX-6 + TP-7

> ## ⚠️ SUPERSEDED — historical planning document, do not use as reference
>
> This plan was written **before any hardware testing** and several of its assumptions turned
> out to be wrong. It shipped, and the implementation has since moved well past it.
>
> **Authoritative sources, in order:**
> 1. `ios/Sources/Engine/DeviceProfiles.swift` — the profiles as they actually are
> 2. `notes/RESEARCH.md` — measured hardware behaviour, with corrections to TE's own references
> 3. `notes/FIELD_DEVICE_SUPPORT.md` — what is done and what is still untested
> 4. `tools/midi/` — the probes that produced the measurements
>
> ### What this document gets wrong
>
> | claim below | reality (measured) |
> |---|---|
> | TP-7 `canBeClockMaster: false` | **true** — it streams 24 PPQN in `sync` mode, undocumented by TE |
> | TP-7 `hasTempoParam: false` | **true** — tempo retunes the app clock, which the device follows |
> | TP-7 play = `CC 14` | `CC 14` is **record**. Play is `0xFB`. This would have armed recording on every play |
> | TP-7 prev/next = `ccRelative(cc: 18, ±8)` | CC 18 is a **persistent bipolar speed state**, not a nudge — it must be released or the tape runs away |
> | CC 18 offset 4 = 1x | **x0.06.** It is the stall point. 1x is offset ~7.5, so no integer hits it |
> | CC 18 sets absolute speed | **additive** — it stacks on the device's own direction, giving ~3x if the tape is already reversing |
> | Pitch bend = magnitude multiplier x0.25-x2.0 | **signed velocity offset**, ~-20..+40 ticks/s; the sense flips while reversing, and it does nothing with the transport stopped |
> | TP-7 gain is per track | per **input jack** (3 jacks feeding 6 mix channels) |
> | TX-6 mute `CC 120` polarity assumed | verified; but note CC 120 is standard "all sound off" and leaks to other gear on a hub |
> | "verify TX-6/TP-7 follow `0xF8`" listed as open | TP-7 follows; TX-6 needs `clock SRC = usb` set on the device first |
>
> Two bugs not anticipated here were found later in the **BLE transport**, which this plan barely
> touches: outgoing packets stamped every message as time zero (a TX-6 read our clock as 640000
> BPM), and the receive parser mistook timestamp bytes for clock/start/stop. See
> `ios/Tests/BleMidiParserTests.swift`.

## Context

The iOS app is single-device end to end — there is no device abstraction anywhere. OP-1 Field assumptions are hardcoded in four independent layers: CC constants in `Controller`, a 4-track/channel-N-1 convention across `AppState` and every UI file, a 0-99 display scale in global `midiToUI`/`uiToMidi`, and name-matching (`"op-1"`/`"op1"`) device detection in `USBMidi`/`BLEMidi`.

You own a TP-7 and a TX-6 and can test against real hardware. Both are 6-channel devices with entirely different CC maps, native 0-127 values, and no documented MIDI clock. The goal is a data-driven `DeviceProfile` so all three devices are table entries rather than code branches, with **OP-1 behavior byte-for-byte identical** throughout.

Sources: [TP-7 MIDI reference](https://teenage.engineering/guides/tp-7#midi-reference), [TX-6 MIDI reference](https://teenage.engineering/guides/tx-6#midi-reference).

**Decisions made:** fully dynamic 1…N track strips; full TX-6 param coverage; FX buses (ch 8/9) folded into the master slot as master-only params; LFOs always run off the app's internal 24 PPQN clock, transport is profile-defined, clock-following on TX-6/TP-7 is an empirical unknown to verify on hardware.

**Out of scope:** the Python app in `src/`; simultaneous multi-device connection (one device at a time).

---

## Pre-existing bugs this work must fix first

Verified in the code — these block the refactor:

1. **Saved settings are silently wiped by any schema change.** [AppState.swift:95-101](ios/Sources/Engine/AppState.swift#L95-L101) uses `try? decode(...)` falling back to `Settings()`. Swift's synthesized `Decodable` does **not** apply property defaults for missing keys, so adding one field throws → every saved chip, track state and BPM is lost silently. Must be fixed before any schema change ships.
2. **`Controller.muteState`** ([Controller.swift:17](ios/Sources/Engine/Controller.swift#L17)) is a second source of truth for mute, never synced with `AppState.mutes`. Delete it; make `AppState.mutes` authoritative.
3. **`CompactPicker`'s portrait branch cannot scroll** — [LFOPanelView.swift:500-505](ios/Sources/UI/LFOPanelView.swift#L500-L505) is a bare `itemList.frame(width: w)`. TX-6's flat list is ~33 items; on iPhone portrait the tail is unreachable. The landscape branch already has the `ScrollViewReader` fix — reuse it.
4. ~~`VolumeFaderView` renders exactly two digits~~ — **not a bug.** The 0-99 display scale is an app-wide convention that applies to *every* device, not just the OP-1: the UI always shows 0-99 while MIDI carries 0-127, via `midiToUI`/`uiToMidi`. `DeviceProfile` deliberately has **no** per-device scale knob, so the two can't diverge. This removes most of Phase 4 and leaves every literal-`99` site untouched.
5. **Hardcoded pt values that break at 6 columns:** `panKnobPortrait`'s `trackColW - 24` and `volValueFont`'s `isIpad ? 58 : 28` in [ContentView.swift](ios/Sources/UI/ContentView.swift). Both violate the CLAUDE.md rule and must become fractions.
6. **`toggleBtnSize`'s 44pt floor overflows** at 6 tracks: 8 buttons × 44 + 7 × 6 gaps = 394pt > 390pt iPhone portrait. The row must wrap.

---

## New types — `Engine/DeviceProfile.swift`

```swift
enum ChannelRule: Hashable {
    case trackRelative(offset: Int)   // ch = (track - 1) + offset; track 0 → profile.masterChannel
    case pinned(Int)                  // absolute 0-based MIDI channel
}

struct SwitchEncoding: Hashable {
    var onValue = 127, offValue = 0, threshold = 64, inverted = false
}

enum ValueEncoding: Hashable {
    case continuous
    case switching(SwitchEncoding)
    case relative(center: Int)
    case enumerated(count: Int)       // TP-7 loop 0-2
}

enum ParamBinding: Hashable {
    case cc(cc: Int, channel: ChannelRule, encoding: ValueEncoding)
    case pitchBend(channel: ChannelRule)   // reserved: TP-7 playback speed, unused in v1
    case virtualTempo                       // app-internal BPM, no CC (OP-1 "tempo")
}

enum ParamRole: String, Hashable { case generic, volume, pan, mute, tempo }

struct ParamSpec: Identifiable, Hashable {
    let id: String                 // STABLE persistence id — never rename
    let name: String               // picker label, lowercase
    let short: String              // chip label
    let track:  ParamBinding?      // nil → master-only
    let master: ParamBinding?      // nil → not master-capable
    var role: ParamRole = .generic
    var availableTracks: ClosedRange<Int>? = nil   // TP-7 input gain = 1...3
    var defaultCenter: Double = 90
    var lfoTargetable = true

    var isMasterOnly: Bool    { track  == nil }
    var isMasterCapable: Bool { master != nil }
}
```

Separate `track`/`master` bindings are the load-bearing decision. They reproduce OP-1 exactly (fx 1 = CC 54 track-relative, CC 70 pinned ch 0 on master) **and** deliver "FX buses folded into the master slot" with zero new UI machinery — a TX-6 FX param is simply `track: nil`, so the existing `lfoParam.didSet` / `cycleMaster` / `cycleTrack` logic at [AppState.swift:43-56](ios/Sources/Engine/AppState.swift#L43-L56) works unchanged.

```swift
struct DisplayScale: Hashable {
    let max: Int
    func toUI(_ v: Double) -> Double { (v * Double(max) / 127).rounded(.down) }
    func toMidi(_ v: Double) -> Int  { (Int(v) * 127 + (max - 1)) / max }
    static let op1    = DisplayScale(max: 99)
    static let raw127 = DisplayScale(max: 127)
}
```
At `max = 99` these are character-identical to the current [Models.swift:186-192](ios/Sources/Engine/Models.swift#L186-L192). At `max = 127` both collapse to the identity. Golden-tested.

```swift
enum TransportOp: Hashable {
    case midiStartOrContinue                        // 0xFA / 0xFB
    case midiStop                                   // 0xFC
    case tapeSeek(cc: Int, steps: Int)              // OP-1: CC + SPP 0xF2 + resume
    case cc(ch: Int, cc: Int, value: Int)
    case ccRelative(ch: Int, cc: Int, delta: Int)   // sends 64 + delta
    case toggleCC(ch: Int, cc: Int, value: Int, whenPlaying: Bool)
}

struct TransportMap: Hashable {
    var play, stop, prev, next: [TransportOp]
    var prevSymbol = "arrow.left", nextSymbol = "arrow.right"
}

struct DeviceCapabilities: Hashable {
    var hasPan = true
    var canBeClockMaster = true   // hardware sends 0xF8 → app may slave
    var followsClock = true       // UNVERIFIED for tx6/tp7
    var hasTempoParam = true
    var clockLabel = "op1"
}

struct DeviceProfile: Identifiable, Hashable {
    let id: String                 // "op1" | "tx6" | "tp7"
    let displayName: String
    let nameTokens: [String]       // lowercase substrings matched against endpoint names
    let trackCount: Int
    let masterChannel: Int
    let scale: DisplayScale
    let params: [ParamSpec]        // flat, ordered — drives picker AND the cycle button
    let defaultParamId: String
    let defaultVolume: Double
    let transport: TransportMap
    let caps: DeviceCapabilities

    private let byId: [String: ParamSpec]
    private let inbound: [Int: (spec: ParamSpec, track: Int)]   // key = ch << 8 | cc

    var trackIndices: [Int] { Array(1...trackCount) }
    func param(_ id: String) -> ParamSpec?
    func binding(_ s: ParamSpec, track: Int) -> ParamBinding? { track == 0 ? s.master : s.track }
    func channel(_ rule: ChannelRule, track: Int) -> Int
    func inboundTarget(channel: Int, cc: Int) -> (spec: ParamSpec, track: Int)?
    func clamp(_ s: ParamSpec, track: Int, raw: Double) -> Double
    func matches(endpointName: String) -> Bool
}

enum DeviceRegistry {
    static let all: [DeviceProfile] = [.op1Field, .tx6, .tp7]   // order = tie-break
    static func profile(forEndpointName: String) -> DeviceProfile?
    static func profile(id: String) -> DeviceProfile            // defaults to .op1Field
}
```

`inbound` is built once in `init` by iterating `params × (0...trackCount)` and resolving concrete channels — one table serving both directions. Add a `#if DEBUG` assertion that fails on duplicate ids or key collisions. (Verified collision-free: OP-1 master 70-77 vs track 46-61 on ch 0; TX-6 ch 7/8 reuse CC 12/13/14/15/82 on distinct pinned channels.)

---

## Profile data — `Engine/DeviceProfiles.swift`

### OP-1 Field
`id "op1"` · tokens `["op-1","op1"]` · 4 tracks · masterChannel 0 · `.op1` scale · defaultVolume 90 · caps all default.
Transport: play `[.midiStartOrContinue]` · stop `[.midiStop]` · prev `[.tapeSeek(cc: 82, steps: -1)]` · next `[.tapeSeek(cc: 83, steps: +1)]`.

**Param ids are the legacy `Parameter` raw values** so old saved clips decode with an empty mapping table:

| id | short | track | master | role |
|---|---|---|---|---|
| `volume` | vol | cc 7 rel(0) | — | .volume |
| `pan` | pan | cc 10 rel(0) | — | .pan |
| `mute` | mut | cc 9 rel(0) switch(127/0/64) | — | .mute |
| `tempo` | tmp | — | `.virtualTempo` | .tempo |
| `par 1`…`par 4` | p1…p4 | cc 46-49 rel(0) | — | |
| `env A/D/S/R` | eA…eR | cc 50-53 rel(0) | — | |
| `fx 1`…`fx 4` | fx1…fx4 | cc 54-57 rel(0) | cc 70-73 pinned(0) | |
| `lfo 1`…`lfo 4` | l1…l4 | cc 58-61 rel(0) | cc 74-77 pinned(0) | |

`par`/`env` keep `master: nil` — exact parity with today's `isMasterCapable`.

### TX-6
`id "tx6"` · tokens `["tx-6","tx6"]` · 6 tracks · masterChannel 6 · `.raw127` · defaultVolume 115 · caps `canBeClockMaster false`, `hasTempoParam false`, `clockLabel "tx6"`.
Transport: play `[.toggleCC(ch:6, cc:46, value:127, whenPlaying:false), .midiStartOrContinue]` · stop `[.toggleCC(ch:6, cc:46, value:127, whenPlaying:true), .midiStop]` · prev/next `[.ccRelative(ch:6, cc:47, delta:∓1)]` with `minus`/`plus` symbols.

Per-track, `.trackRelative(offset: 0)` → ch 0-5: vol `7`(.volume), pan `8`(.pan), gain `9`, mute `120` switch(.mute), filter `74`, eq high `85`, eq mid `86`, eq low `87`, comp `93`, syn wave `3`, syn freq `89`, syn len `90`, syn detune `95`, fx1 send `91`, aux send `92`, aux2 send `94`, seq pattern `14`.

Master-only, pinned: main vol `7`/ch6, aux vol `14`/ch6, cue vol `15`/ch6, local ctl `122`/ch6 switch; fx1 en `82`/ch7 switch, fx1 eng `15`/ch7, fx1 p1 `12`/ch7, fx1 p2 `13`/ch7, fx1 p3 `14`/ch7, fx1 return `7`/ch7; fx2 en `82`/ch8 switch, fx2 eng `15`/ch8, fx2 p1 `12`/ch8, fx2 p2 `13`/ch8, fx2 p3 `14`/ch8, fx2 track `9`/ch8.

**CC 47 (tempo relative) is deliberately not a param** — a relative encoder would drift monotonically under an LFO, never oscillate. Reachable only via the ←/→ transport buttons.

### TP-7
> ⚠️ **Everything in this TP-7 section is wrong except `hasPan: false`.** See the banner at the
> top and `DeviceProfiles.swift` for what shipped. Left here only to show what was assumed.

`id "tp7"` · tokens `["tp-7","tp7"]` · 6 tracks · masterChannel 0 · `.raw127` · defaultVolume 115 · caps **`hasPan false`**, ~~`canBeClockMaster false`~~ (**true** — it streams clock), ~~`hasTempoParam false`~~ (**true**), `clockLabel "tp7"`.
Transport: ~~play `[.cc(ch:0, cc:14, value:127), .midiStartOrContinue]`~~ — **`CC 14` is RECORD**; this would have armed a take on every play. Play is `[.midiStartOrContinue]` alone.
~~prev/next `[.ccRelative(ch:0, cc:18, delta:∓8)]`~~ — CC 18 is a **persistent bipolar speed state**, not a nudge: it engages the transport and the tape keeps moving until released, so it needs `.directionalTransport` with a dead zone (offset = 4 + 4 × speed), plus a pitch-bend trim to reach 1x reverse.

| id | short | track | master |
|---|---|---|---|
| `tp7.vol` (mix volume) | vol | cc 7 rel(0) · .volume | — |
| `tp7.mute` (mix mute) | mut | cc 120 rel(0) switch · .mute | — |
| ~~`tp7.gain`~~ | gn | ~~cc 9 rel(0), `availableTracks: 1...3`~~ — gain belongs to the **3 input jacks**, not tracks. Shipped as three master-only params on pinned channels 0/1/2 | — |
| `tp7.rec` (record) | rec | — | cc 14 pinned(0) switch |
| `tp7.cueRec` (cue rec) | cue | — | cc 16 pinned(0) switch |
| `tp7.loop` (loop) | lp | — | cc 17 pinned(0) enumerated(3) |

---

## Engine changes

**`Controller.swift`** — delete `muteState` and all seven named setters; one generic entry point:
```swift
func send(spec: ParamSpec, track: Int, value: Double, profile: DeviceProfile? = nil)
func send(role: ParamRole, track: Int, value: Double)      // used by the mixer strip
func transport(_ ops: [TransportOp], isPlaying: Bool, spp: inout Int, step: Int)
private func sendCC(ch: Int, cc: Int, val: Int)            // body unchanged
```

**`AutomationEngine.swift`** — the 20-arm switch at `dispatch` (L241-267) collapses to a profile lookup + `controller.send(spec:track:value:)`; `updateCallback` becomes `((Int, ParamSpec, Double) -> Void)`; `lfo.parameter == .tempo` checks become `spec.role == .tempo`; clamping delegates to `profile.clamp`. Waveform/phase math, free rates, the random PRNG, preview and `onTick` are untouched — already device-agnostic. A `deviceId` guard drops any stale clip so a switch race can't send a TX-6 CC to an OP-1.

**`Models.swift`** — `Parameter` is deleted. `LfoClip` gains `var deviceId: String = "op1"` and swaps `parameter: Parameter` for `paramId: String`. `midiToUI`/`uiToMidi` become a thin `@MainActor` shim over `UIScale.current` (set only from `AppState.applyProfile`) so ~20 call sites don't churn — every existing caller is already main-actor, and `AutomationEngine` never calls them.

**`AppState.swift`** — the duplicated inbound CC map (L254-272, bare literals `7`/`9`/`10` and the `(1...4)` guard) is replaced by `profile.inboundTarget(channel:cc:)` + a `spec.role` switch, so OP-1 CC 9 and TX-6 CC 120 differ in *data*, not code. Add `@Published var profile`, `@Published var profileOverrideId`, `var uiMax: Double`, and `applyProfile(_:)`.

**`USBMidi.swift` / `BLEMidi.swift`** — `isOP1(_:)` → `isKnownDevice(_:)` backed by `DeviceRegistry.profile(forEndpointName:) != nil`; `scanForOP1` → `scanForDevices`; add `@Published var matchedProfileId: String?`. `connectSource()`'s entity-based discovery (L229-244) is model-independent and stays as-is.

Profile resolution precedence: manual override → auto name match (USB first, then BLE) → **keep the last used profile** (never reset). `StatusBarView` gets a tappable profile badge, dim when auto-detected and `C.yellow` when assumed; tapping opens Settings.

---

## Persistence and per-device state

`Settings` becomes versioned with **hand-written `init(from:)` using `decodeIfPresent(…) ?? default` for every field** on `Settings`, `DeviceState` and `LfoClip` — this alone makes all future schema changes non-destructive and fixes bug #1.

```swift
private struct Settings: Codable {
    var version = 1
    var deviceId = "op1"
    var profileOverrideId = "auto"
    var perDevice: [String: DeviceState] = [:]
}
private struct DeviceState: Codable {   // lfoWave, lfoParamId, lfoRate/Depth/Center,
    ...                                 // trackOn, masterOn, isClockMaster, bpm,
}                                       // volumes, pans, mutes, activeLfos
```

Migration: try v1 → else decode a `SettingsV0` mirror of today's struct (with `parameter` as a raw `String` so an unknown value can't throw) into `perDevice["op1"]`. **The old→new param id map is empty** because OP-1's ids are the legacy raw values; keep `legacyParamIdMap: [String: String] = [:]` as the documented hook. Clips with an unresolvable `paramId` or `track > trackCount` are dropped with a debug log, not a crash. Sanitize `trackOn` to the profile's range (falling back to track 1 on) so `lfoStart`'s "lowest non-zero track" can't target a nonexistent track. Preserve the existing ordering constraint: assign `lfoParam` **last** ([AppState.swift:109](ios/Sources/Engine/AppState.swift#L109)) because its `didSet` adjusts `masterOn`.

**State is stored per profile, not reset on switch.** A chip is `(track, paramId, depth, center)` in that device's MIDI units and param namespace — `"fx 1"` and `"tx6.eqHi"` aren't translatable, nor are 0-99 vs 0-127 centers. Resetting would destroy a session's work every time you unplug the OP-1 for the TX-6 and back. Global (not per-device): `chipPauseAction`, `oneShotFinishAction`, `cleanupOneShots`, `profileOverrideId`.

`applyProfile` sequence: clear automation + preview → flush current state to `perDevice[oldId]` and save → swap profile into `UIScale`/`Controller`/`AutomationEngine` → rebuild published state from `perDevice[newId]` (filling gaps with `defaultVolume`) → re-add `loop` chips → force app-master clock if `!caps.canBeClockMaster`.

---

## UI changes

All per the CLAUDE.md `LayoutMetrics` rules — no pt literals in leaf views, only `isLandscape`/`isIpad` branches, 1pt strokes stay hardcoded.

**`ContentView.swift`** — `LayoutMetrics` gains `let trackCount: Int` (default 4 in `LayoutMetricsKey`):
- `transportColW`: `let cols = CGFloat(trackCount + 1); (screen.width - cols * trackGapUnit) / cols` — identical at 4.
- `trackColW`: `mixerW / CGFloat(trackCount)`.
- `toggleBtnCount: Int { trackCount + 2 }`; `toggleBtnRows: Int { !isLandscape && !isIpad && toggleBtnCount > 6 ? 2 : 1 }`.
- `toggleBtnSize` iPhone-portrait formula divides by `ceil(toggleBtnCount / toggleBtnRows)` instead of the hardcoded 6 — byte-identical at 4 tracks, wraps to 2 rows of 4 at 6.
- `panKnobPortrait` → `min(trackColW * 0.76, tracksH * 0.30)` (0.76 reproduces the current −24pt at iPhone-portrait `trackColW ≈ 97.5`).
- `volValueFont(digits:)` becomes a function; 58/28 survives only as a cap.
- `StatusBarView`/`SettingsView`/`DevicePickerView`/`HelpView`: profile-driven `clockLabel` and `displayName` instead of hardcoded "op1"; new device-override picker row (a11y id `deviceOverridePicker`) backed by `app.profileOverrideId`; discovered endpoints annotated with their matched profile.

**`TrackStripView.swift`** — `ForEach(1...4)` → `ForEach(app.profile.trackIndices, id: \.self)`; pan knob wrapped in `if app.profile.caps.hasPan` (fader takes the space on TP-7); direct `uiToMidi` calls become role-based controller calls.

**`LFOPanelView.swift`** — `snapCenter` and `waveTracks` iterate `app.profile.trackIndices`; the toggle row chunks into `m.toggleBtnRows` with master + preview trailing the last row; the param picker takes `app.profile.params`; center/depth ranges use `app.uiMax`; chip labels resolve `profile.param(lfo.paramId)?.short`. `CompactPicker` drops its `RawRepresentable` constraint for a `label: (T) -> String` closure (`ParamSpec` is already `Identifiable & Hashable`, so `.id`, `scrollTo` and `==` all still work) **and the portrait branch gets the landscape `ScrollViewReader` treatment**, capped at `min(count * 44 + 40, screen.height * 0.6)`.

**`VolumeFaderView.swift`** — new `maxValue: Double` param replacing the hardcoded 99 at L30/31/90/92/95; digit count derived from `String(Int(maxValue)).count`.

**`TransportView.swift`** — prev/next SF Symbols and metronome label from the profile; metronome disabled + dimmed when `!caps.canBeClockMaster`.

**`Theme.swift`** — extend `C.track` to 6, clear of green (#4ec94e active), purple (#aa66cc preview) and red (#c04040 fader): `5: #c25fa0` magenta, `6: #3fb0a8` teal.

---

## Implementation phases

Each phase compiles and ships; OP-1 stays identical throughout.

0. **Safety net.** Add an `op1-lfo-heroTests` unit-test target. Capture a **golden byte table**: every current `Parameter` × track 0-4 × value {0,1,63,64,126,127} → exact `[UInt8]`, plus `midiToUI`/`uiToMidi` for all 0-127. Add a `--midi-log` launch arg printing every outgoing triple so UITest runs can be diffed.
1. **Types only.** `DeviceProfile.swift` + `DeviceProfiles.swift` with only `.op1Field` populated. Nothing consumes it. Test: the OP-1 profile reproduces the golden table.
2. **Route OP-1 through the profile** (highest regression risk). Rewrite `Controller`, collapse `dispatch`, `Parameter` → `ParamSpec` everywhere, unify the inbound map, hand-written decoders + v0→v1 migration, delete `muteState` and `Parameter`. Still 4 tracks, one profile.
3. **Dynamic track count**, still 4 for OP-1. `LayoutMetrics.trackCount` and all generalized formulas, de-hardcode `panKnobPortrait`/`volValueFont`, `ForEach` over profile tracks, 6 track colors, `CompactPicker` portrait scroll fix.
4. **Capabilities.** `caps.hasPan` in `TrackStripView`, `caps.canBeClockMaster` in the transport/status bar, profile-driven `TransportOp` execution (OP-1's map must reproduce `ClockEngine.play/stop/tapePrev/tapeNext` byte-for-byte). No display-scale work — see the note above; 0-99 stays app-wide and untouched.
5. **Add the devices.** TX-6 + TP-7 profiles, `nameTokens` matching in both transports, Settings override + `--uitest-profile <id>` launch arg, per-device state buckets, status-bar badge, unknown-device fallback.
6. **Hardware validation + docs.**

New `.swift` files need `PBXFileReference` + `PBXBuildFile` + group + Sources-phase entries (`project.pbxproj` uses classic groups, `objectVersion = 77`) — add them through Xcode, not by dropping files on disk.

---

## Verification

**Unit tests** (`op1-lfo-heroTests`) — `ControllerGoldenTests` (the phase-0 byte table; highest-value guard), `DisplayScaleTests` (`.op1` matches the golden table for all 0-127; `.raw127` is the identity), `DeviceProfileTests` (no duplicate ids, no inbound key collisions, outbound→inbound round-trip for every param × track), `SettingsMigrationTests` (a captured real v0 blob keeps its chips/params/tracks/`isEnabled`/`loop`; an unknown `paramId` drops one clip without throwing; garbage yields defaults without crashing).

**Existing UITests** — `HelpSettingsUITests` needs no change (OP-1 param labels are preserved exactly). `ScreenshotTests` and `AppPreviewUITests` should add `--uitest-profile op1` next to `--uitest-reset` so a leftover override can't perturb them; `track5Button`/`track6Button` come free from the existing `"track\(track)Button"` interpolation.

**New UITests** — `testDeviceOverrideSwitchesTrackCount`; `testTx6ParamPickerReachesLastItem` (asserts `"fx2 track"` is hittable in **portrait** — the regression test for the popover-scroll bug); `testTp7HidesPanKnob` (needs new `panKnob\(n)` a11y ids); `testTx6PortraitLayout` / `testTx6LandscapeLayout` / `testTp7PortraitLayout` screenshots to `/tmp/claude-ss/` (landscape via `Snapshot.fixLandscapeOrientation`, `@MainActor`); `testChipsSurviveDeviceRoundTrip`.

**Hardware.** OP-1 first and exhaustively — every param on every track and master, both clock modes, tape seek with SPP, incoming CC 7/9/10 UI sync, USB and BLE. Then **TX-6**: does it act on 0xF8 at all; CC 120 polarity (does 127 mute or unmute); does CC 46 desync when the transport is started from the panel; do the ch 7/8/9 pinned params land; does it echo CC back for UI sync; what is the BLE peripheral name (it may not do BLE MIDI at all). Then **TP-7**: CC 14 record semantics, CC 17 absolute 0-2 loop, a CC 18 step size that feels right, clock following, BLE name.

---

## Notes to update

**`notes/FEATURES.md`** — add under `## To fix`: `HIGH` multi-device `DeviceProfile` abstraction; `HIGH` dynamic 1..N track count incl. toggle-row wrap; `HIGH` settings schema v1 + non-destructive decode; `MED` manual device override; `MED` per-device saved state; `MED` TX-6 fx bus params in the master slot; `MED` collapse `Controller.muteState` into `AppState.mutes`; `LOW` CompactPicker portrait scroll; `LOW` TP-7 pitch-bend playback speed as an LFO target; `LOW` TP-7 input gain only on channels 1-3; `LOW` listen to TP-7 controller-mode CCs as app input. Also: `add parameter: ENVELOPE x4` is already implemented and should move to `## Done`; `MASTER EQ low/mid/high - CC 90-92` becomes three table rows once `ParamSpec` lands.

**`notes/RESEARCH.md`** — a `## Multi-device MIDI mapping` section with all three CC tables as implemented, plus the OP-1 0-99 scale note (why the `max`-parameterized form is identical at 99 and the identity at 127), and an `## Open questions (answer on hardware)` list matching the hardware checklist above.

**`CLAUDE.md`** — extend the track palette to 6 (noting 5-6 apply only to TX-6/TP-7), add the device list, and add the new accessibility ids (`deviceOverridePicker`, `track5Button`, `track6Button`, `panKnob<n>`).

---

## Risks

- **CC 120 is standard MIDI "All Sound Off"** — sending it on ch 1-6 will silence unrelated gear behind a hub. Inbound is already scoped to the active profile's table; the outbound hazard needs documenting.
- **TX-6 CC 46 is a stateless toggle** — the app can't read the hardware transport state, so `.toggleCC(whenPlaying:)` gates on the app's own `isPlaying` and can desync if you press play on the device. Accept and document.
- **TX-6/TP-7 BLE peripheral names are unverified**, and the TX-6 may not expose BLE MIDI at all. The manual override is the escape hatch.
- **Track gap accumulation** — `TracksView`'s `HStack(spacing:)` plus each strip's `.padding(.horizontal, trackGapUnit)` costs 3 gap units per boundary, and `trackColW` doesn't subtract it. At 6 tracks on iPhone portrait that's ~35pt of 390. Acceptable, but revisit if the strips feel cramped.
- **Phase 2 is the regression risk** — it rewrites the entire outbound path at once. The golden byte table and `--midi-log` diff exist specifically to catch it.
