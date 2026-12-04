#!/bin/bash
# Builds the VST3, signs it (Developer ID, hardened runtime) and wraps it in a disk image.
# Notarizes and staples only when it is given credentials; without them the image is signed but not
# notarized. Either a notarytool keychain profile (xcrun notarytool store-credentials ...) or the App
# Store Connect API key that fastlane already uses (ios/fastlane/.env: `set -a; source ../fastlane/.env`, in a subshell).
#
#   SIGN_IDENTITY="Developer ID Application: ..."   default: the first one in the keychain
#   NOTARY_PROFILE=<profile>                        or
#   APP_STORE_CONNECT_KEY_PATH / _KEY_ID / _ISSUER_ID   default: do not notarize
set -euo pipefail
cd "$(dirname "$0")"

# The apps' version (CMakeLists.txt reads the same number and stops if the targets disagree).
VERSION=$(sed -n 's/.*MARKETING_VERSION = \([0-9.]*\);.*/\1/p' ../op1-lfo-hero.xcodeproj/project.pbxproj | sort -u | head -1)
OUT=build/dist
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -1)}"
[ -n "$IDENTITY" ] || { echo "no Developer ID Application identity: set SIGN_IDENTITY"; exit 1; }

if [ ! -d build/vst3sdk ]; then
    git clone --depth 1 --branch v3.8.1_build_84 --recurse-submodules --shallow-submodules \
        https://github.com/steinbergmedia/vst3sdk.git build/vst3sdk
fi
./build.sh
# Its own build folder, and no link into the plug-in folder: a running host's copy is left alone.
BUILD=build/cmake-dist
cmake -S . -B $BUILD -G Xcode -DSMTG_CREATE_PLUGIN_LINK=OFF > /dev/null
cmake --build $BUILD --config Release --target Op1LfoHero > "$OUT.log" 2>&1 || { tail -30 "$OUT.log"; exit 1; }

BUNDLE="$BUILD/VST3/Release/op1 lfo hero.vst3"
$BUILD/bin/Release/validator "$BUNDLE" | tail -3

rm -rf "$OUT" && mkdir -p "$OUT/stage"
ditto "$BUNDLE" "$OUT/stage/op1 lfo hero.vst3"
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$OUT/stage/op1 lfo hero.vst3"
codesign --verify --deep --strict "$OUT/stage/op1 lfo hero.vst3"
echo "signed: $(codesign -dvv "$OUT/stage/op1 lfo hero.vst3" 2>&1 | sed -n 's/^Authority=//p' | head -1)"
lipo -archs "$OUT/stage/op1 lfo hero.vst3/Contents/MacOS/op1 lfo hero"

ln -s /Library/Audio/Plug-Ins/VST3 "$OUT/stage/vst3 folder"
cp installer/install.txt "$OUT/stage/read me.txt"
DMG="$OUT/op1-lfo-hero-$VERSION-vst3.dmg"
hdiutil create -quiet -volname "op1 lfo hero" -srcfolder "$OUT/stage" -ov -format UDZO "$DMG"
codesign --force --timestamp --sign "$IDENTITY" "$DMG"

NOTARY=()
if [ -n "${NOTARY_PROFILE:-}" ]; then
    NOTARY=(--keychain-profile "$NOTARY_PROFILE")
elif [ -n "${APP_STORE_CONNECT_KEY_PATH:-}" ] && [ -n "${APP_STORE_CONNECT_KEY_ID:-}" ] && [ -n "${APP_STORE_CONNECT_ISSUER_ID:-}" ]; then
    NOTARY=(--key "$APP_STORE_CONNECT_KEY_PATH" --key-id "$APP_STORE_CONNECT_KEY_ID" --issuer "$APP_STORE_CONNECT_ISSUER_ID")
fi
if [ ${#NOTARY[@]} -gt 0 ]; then
    xcrun notarytool submit "$DMG" "${NOTARY[@]}" --wait
    xcrun stapler staple "$DMG"
    spctl --assess --type open --context context:primary-signature -v "$DMG"
else
    echo "NOT notarized (give it NOTARY_PROFILE, or the App Store Connect key variables, to notarize and staple)"
fi
echo "$DMG ($(du -h "$DMG" | cut -f1))"
