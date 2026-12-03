# The Swift engine in a VST3

Steps V0-V2 of `notes/PLANS.md` ("The real plug-in: scope and plan"): the shell for Ableton Live.

The shipping engine (`LfoRenderCore`, from `ios/Sources/Engine/`, not copied) behind a C interface
(`OlfhCAPI.swift`, `olfh.h`), driven by a VST3 on the Steinberg SDK (MIT, v3.8.1):

- **parameters:** the engine's own published list (`LfoParamDescriptors`, 224 of them, under their
  frozen addresses as VST3 parameter ids), grouped into one unit per lfo plus "stop";
- **presets:** the three factory presets as a program list;
- **state:** the engine's JSON state (the same content as the Audio Unit's `fullState`);
- **host:** playhead, tempo and time signature from `ProcessContext`, parameter changes and notes
  as engine events (notes pass through to the device, merged with the LFO in time order);
- **out:** straight to the current device's CoreMIDI port, each message timestamped to its moment.
  The port is the first destination whose name contains one of the device's name fragments (or
  `$OLFH_PORT`), looked up again every second (hot-plug), with the app's "plug-in is sending" signal.
- **panel:** the full shipping SwiftUI panel in an NSView (`OlfhPanel.swift`); its edits reach the host as
  begin / perform / end edit. `panel_smoke.mm` renders it off-screen without a host.

```bash
git clone --depth 1 --branch v3.8.1_build_84 --recurse-submodules --shallow-submodules \
    https://github.com/steinbergmedia/vst3sdk.git build/vst3sdk
./build.sh                                   # build/libolfh.a, arm64 + x86_64
cmake -S . -B build/cmake -G Xcode
cmake --build build/cmake --config Release --target OlfhV0
build/cmake/bin/Release/validator build/cmake/VST3/Release/OlfhV0.vst3
```

The build links the bundle into `~/Library/Audio/Plug-Ins/VST3`. `harness.cpp` checks the C interface
without a host (`clang++ -std=c++17 harness.cpp build/libolfh.a -L/usr/lib/swift
-Wl,-rpath,/usr/lib/swift -o build/harness && build/harness`).
