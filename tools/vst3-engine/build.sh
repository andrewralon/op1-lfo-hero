#!/bin/bash
# Builds build/libolfh.a: the shipping engine files plus the C interface, as one universal
# (arm64 + x86_64) static library.
set -e
cd "$(dirname "$0")"
E=../../ios/Sources/Engine
mkdir -p build
for ARCH in arm64 x86_64; do
    swiftc -parse-as-library -emit-library -static -module-name OlfhEngine -O \
        -target "$ARCH-apple-macos14.0" -swift-version 6 \
        $E/LfoKernel.swift $E/Models.swift $E/DeviceProfile.swift $E/DeviceProfiles.swift $E/LfoParamNames.swift \
        OlfhCAPI.swift -o "build/libolfh-$ARCH.a"
done
lipo -create build/libolfh-arm64.a build/libolfh-x86_64.a -output build/libolfh.a
echo "built build/libolfh.a: $(lipo -archs build/libolfh.a)"
