# op1 lfo hero for Ableton Live (VST3)

The Logic plug-in's own parts in a VST3 shell, because Live cannot host the Audio Unit (`CLAUDE.md`, "Ableton Live
plug-in", has the layout, the rules and the traps; `notes/PLANS.md` the history).

The shipping engine and panel (from `ios/Sources/Engine/`, `ios/AUExtension/` and `ios/Sources/UI/`, not copied)
behind a C interface (`OlfhCAPI.swift`, `olfh.h`), driven by a VST3 on the Steinberg SDK (MIT, v3.8.1):

- **parameters:** the engine's published list (`LfoParamDescriptors`, 224 of them, under their frozen addresses as
  VST3 parameter ids), grouped into one unit per lfo plus "stop";
- **presets:** the factory presets as a program list, and in the panel's presets menu;
- **state:** the Audio Unit's `fullState` content as JSON (`LfoStateMigration` upgrades older states);
- **host:** playhead, tempo and time signature from `ProcessContext`, parameter changes and notes as engine events
  (notes pass through to the device, merged with the LFO in time order);
- **device:** the device menu, with "auto" (the connected one), resolved by the engine as in the Audio Unit;
- **out:** `LfoMidiOut`, as in the Audio Unit: straight to the device's CoreMIDI port (found by name, or chosen in
  the panel's midi port menu), every message timestamped to its moment, ports looked for again every second;
- **panel:** the Audio Unit's SwiftUI panel in an NSView (`OlfhPanel.swift`); its edits reach the host as
  begin / perform / end edit. `panel_smoke.mm` renders it off-screen without a host.

```bash
git clone --depth 1 --branch v3.8.1_build_84 --recurse-submodules --shallow-submodules \
    https://github.com/steinbergmedia/vst3sdk.git build/vst3sdk
./build.sh                                   # build/libolfh.a, arm64 + x86_64
cmake -S . -B build/cmake -G Xcode
cmake --build build/cmake --config Release --target Op1LfoHero
build/cmake/bin/Release/validator "build/cmake/VST3/Release/op1 lfo hero.vst3"   # expect: 47 tests passed
clang++ -std=c++17 harness.cpp build/libolfh.a -L/usr/lib/swift -Wl,-rpath,/usr/lib/swift -o build/harness && build/harness
```

The dev build links the bundle into `~/Library/Audio/Plug-Ins/VST3` (quit Live first). `./package.sh` makes the signed
disk image in its own build folder, without the link.
