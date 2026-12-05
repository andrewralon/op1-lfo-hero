#!/bin/zsh
# Capture the Mac App Store screenshots: the same six shots as the iOS set, at 2560x1600 (16:10,
# one of the sizes App Store Connect accepts for the Mac), from the Mac app's window.
#
# Run from anywhere:  ios/fastlane/capture_mac_screenshots.sh
#
# The Mac app has no UI tests, so each shot is a launch with flags instead of taps:
#   --uitest-reset            clean settings, tutorial marked done
#   --uitest-spoof-connected  a green "<device> (ble)" status, no hardware needed
#   --uitest-demo-lfos        the two running LFOs of the "chips" shots (AppState.startScreenshotDemoIfRequested)
#   --uitest-open help|settings, --uitest-profile tx6|tp7
# The window is sized to 1280x800 points (2560x1600 pixels on a Retina screen) and captured by its
# window id, so other windows on top don't matter and nothing takes the focus. Needs the screen
# awake (a locked or sleeping display captures black) and a Retina display.
#
# WARNING: it overwrites the Mac app's own saved settings (--uitest-reset), as the iOS screenshot
# tests do in the simulator. A final launch clears the device pin the tx6/tp7 shots leave behind.
#
# Output goes to /tmp/claude-ss first, is size-checked, and only then replaces
# fastlane/screenshots_mac/en-US (kept apart from the iOS set, which `upload_media` syncs whole).
set -euo pipefail
setopt null_glob                 # rm of a glob that matches nothing is not an error

cd "$(dirname "$0")/.."          # ios/
OUT=fastlane/screenshots_mac/en-US
TMP=/tmp/claude-ss
mkdir -p "$TMP" "$OUT"

echo "building the Mac app…"
xcodebuild -project op1-lfo-hero.xcodeproj -scheme op1-lfo-hero-mac -configuration Debug build -quiet
BP=$(xcodebuild -project op1-lfo-hero.xcodeproj -scheme op1-lfo-hero-mac -configuration Debug -showBuildSettings 2>/dev/null \
  | awk '/ BUILT_PRODUCTS_DIR /{print $3}')
APP="$BP/op1 lfo hero.app"
BIN="$APP/Contents/MacOS/op1 lfo hero"

# The id of the app's main window, from the window server (no accessibility permission needed).
window_id() {
  swift -e '
import CoreGraphics
let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
for w in l where (w["kCGWindowOwnerName"] as? String) == "op1 lfo hero" && (w["kCGWindowName"] as? String) == "op1 lfo hero" {
    print(w["kCGWindowNumber"]!); break
}' 2>/dev/null
}

quit_app() {
  osascript -e 'quit app "op1 lfo hero"' 2>/dev/null || true
  for i in {1..6}; do pgrep -f "$BIN" >/dev/null || return 0; sleep 0.5; done
  pkill -f "$BIN" || true      # a Quit is ignored while a sheet is open
  sleep 1
}

# shot <name> [app args…]
shot() {
  local name=$1; shift
  quit_app
  open -g "$APP" --args --uitest-reset --uitest-spoof-connected "$@"
  local id=""
  for i in {1..30}; do id=$(window_id); [[ -n $id ]] && break; sleep 0.5; done
  [[ -n $id ]] || { echo "no window for $name"; exit 1; }
  # To the top of the screen first: where it opens, the screen's bottom edge can cap its height.
  osascript -e 'tell application "System Events" to tell process "op1 lfo hero"
      set position of window "op1 lfo hero" to {0, 0}
      set size of window "op1 lfo hero" to {1280, 800}
    end tell' >/dev/null
  sleep 5                       # splash (2 s), the demo LFOs starting, a sheet sliding in
  screencapture -x -o -l "$id" "$TMP/mac_raw_$name.png"
  # No transparency (the window's rounded corners): flatten through JPEG, back to PNG.
  sips -s format jpeg -s formatOptions 100 "$TMP/mac_raw_$name.png" --out "$TMP/mac_flat_$name.jpg" >/dev/null
  sips -s format png "$TMP/mac_flat_$name.jpg" --out "$TMP/Mac-$name.png" >/dev/null
  rm -f "$TMP/mac_raw_$name.png" "$TMP/mac_flat_$name.jpg"
  local size=$(sips -g pixelWidth -g pixelHeight "$TMP/Mac-$name.png" | awk '/pixel/{print $2}' | paste -sd x -)
  [[ $size == 2560x1600 ]] || { echo "Mac-$name.png is $size, expected 2560x1600 (Retina screen? window clipped?)"; exit 1; }
  echo "Mac-$name.png  $size"
}

rm -f "$TMP"/Mac-*.png
shot 01_main
shot 02_chips_active --uitest-demo-lfos
shot 03_help         --uitest-open help
shot 04_settings     --uitest-open settings
shot 05_tx6_chips    --uitest-profile tx6 --uitest-demo-lfos
shot 06_tp7_chips    --uitest-profile tp7 --uitest-demo-lfos

# Leave the app as it was before the device pins: a plain reset launch, then quit.
quit_app
open -g "$APP" --args --uitest-reset; sleep 4; quit_app

rm -f "$OUT"/*.png
cp "$TMP"/Mac-*.png "$OUT"/
echo "done: $(ls "$OUT" | wc -l | tr -d ' ') screenshots in ios/$OUT; look at each in $TMP before uploading"
