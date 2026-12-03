# V0 spike: the Swift engine in a VST3

Step V0 of `notes/PLANS.md` ("The real plug-in: scope and plan"). Throwaway until the go/no-go.

The shipping engine (`LfoRenderCore`, from `ios/Sources/Engine/`, not copied) behind a C interface
(`OlfhCAPI.swift`, `olfh.h`), driven by a bare VST3 on the Steinberg SDK (MIT, v3.8.1). It runs one
OP-1 track-1 pan LFO from the host's playhead and sends it straight to the first CoreMIDI
destination whose name contains `$OLFH_PORT` (default `OP-1`), each message timestamped.

```bash
git clone --depth 1 --branch v3.8.1_build_84 --recurse-submodules --shallow-submodules \
    https://github.com/steinbergmedia/vst3sdk.git build/vst3sdk
./build.sh                                   # build/libolfh.a, arm64 + x86_64
cmake -S . -B build/cmake -G Xcode
cmake --build build/cmake --config Release --target OlfhV0
build/cmake/bin/Release/validator build/cmake/VST3/Release/OlfhV0.vst3
```

The build links the bundle into `~/Library/Audio/Plug-Ins/VST3`. `harness.cpp` drives the engine
from C++ without a host (`clang++ harness.cpp build/libolfh-arm64.a -L/usr/lib/swift
-Wl,-rpath,/usr/lib/swift`).
