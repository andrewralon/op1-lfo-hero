#!/bin/bash
# Builds build/libolfh.a: the shipping engine files plus the C interface, as one universal
# (arm64 + x86_64) static library, in Swift 5 language mode like the shipping targets (SWIFT_VERSION = 5.0).
set -e
cd "$(dirname "$0")"
E=../../ios/Sources/Engine
mkdir -p build
for ARCH in arm64 x86_64; do
    swiftc -parse-as-library -emit-library -static -module-name OlfhEngine -O \
        -target "$ARCH-apple-macos14.0" -swift-version 5 \
        $E/LfoKernel.swift $E/Models.swift $E/DeviceProfile.swift $E/DeviceProfiles.swift $E/LfoParamNames.swift $E/PluginPresence.swift \
        ../../ios/AUExtension/LfoPanelView.swift ../../ios/Sources/UI/LfoChipText.swift \
        ../../ios/Sources/UI/Theme.swift ../../ios/Sources/UI/WaveformView.swift \
        OlfhCAPI.swift OlfhPanel.swift -o "build/libolfh-$ARCH.a"
done
lipo -create build/libolfh-arm64.a build/libolfh-x86_64.a -output build/libolfh.a
echo "built build/libolfh.a: $(lipo -archs build/libolfh.a)"
