#!/bin/zsh
# App Store screenshots from the demo mode: iPad 13" (landscape), iPhone 6.9" (portrait) and Apple Vision Pro.
# Usage: tools/store-shots.sh [ipad-sim-id] [iphone-sim-id] [vision-sim-id]   → build/shots/{ipad,iphone,vision}/*.png
set -eu
cd "$(dirname "$0")/.."
IPAD=${1:-$(xcrun simctl list devices available | grep -m1 'iPad Pro 13-inch' | grep -oE '[0-9A-F-]{36}')}
PHONE=${2:-$(xcrun simctl list devices available | grep -m1 'iPhone 17 Pro Max' | grep -oE '[0-9A-F-]{36}')}
dd=(); [ -n "${DD:-}" ] && dd=(-derivedDataPath "$DD")   # DD: reuse a derived data folder
for pair in "ipad:$IPAD" "iphone:$PHONE"; do
  kind=${pair%%:*}; id=${pair#*:}
  rm -rf build/shots/$kind; mkdir -p build/shots/$kind
  xcrun simctl boot $id 2>/dev/null || true
  xcrun simctl status_bar $id override --time 9:41 --batteryLevel 100 --batteryState charged --wifiBars 3 --cellularBars 4
  TEST_RUNNER_SIDRA_SHOT_DIR=$PWD/build/shots/$kind xcodebuild test -project Sidra.xcodeproj -scheme Sidra -destination "id=$id" "${dd[@]}" \
    -skipPackagePluginValidation -skipMacroValidation -only-testing:SidraUITests/StoreScreenshotsUITests -quiet
  # XCUIScreen captures the iPad in its portrait frame: turn it to the landscape it was shot in.
  if [ $kind = ipad ]; then for f in build/shots/ipad/*.png; do sips -r 270 "$f" >/dev/null; python3 tools/dev/strippng.py "$f" >/dev/null; done; fi
  # The Substrate shot is its sign-in sheet, which is no store picture. The voice assistant takes its place, from a plain launch.
  rm -f build/shots/$kind/02-substrate.png
  xcrun simctl terminate $id nl.kunba.sidra 2>/dev/null || true
  xcrun simctl launch $id nl.kunba.sidra -sidra.demo -sidra.freshWorkspace -sidra.noAutoFocus -sidra.onboarded YES -sidra.assistantDemo $([ $kind = ipad ] && echo talk || echo thread) >/dev/null
  sleep 12; xcrun simctl io $id screenshot build/shots/$kind/02-voice.png
done

# Apple Vision Pro: 3840x2160, the store's size. One launch for each shot, because the simulator stacks the windows.
# ponytail: the simulator's room and its viewing distance; a headset capture (Reality Composer Pro) shows the windows larger.
VISION=${3:-$(xcrun simctl list devices available | grep -m1 'Apple Vision Pro' | grep -oE '[0-9A-F-]{36}')}
rm -rf build/shots/vision; mkdir -p build/shots/vision
xcrun simctl boot $VISION 2>/dev/null || true
xcodebuild build -project Sidra.xcodeproj -scheme Sidra -destination "id=$VISION" -derivedDataPath build/vision-dd -skipPackagePluginValidation -skipMacroValidation -quiet
xcrun simctl install $VISION build/vision-dd/Build/Products/Debug-xrsimulator/Sidra.app
vshot() {
  xcrun simctl terminate $VISION nl.kunba.sidra 2>/dev/null || true; sleep 2
  xcrun simctl launch $VISION nl.kunba.sidra -sidra.demo -sidra.freshWorkspace -sidra.onboarded YES "${@:2}" >/dev/null
  sleep 12; xcrun simctl io $VISION screenshot build/shots/vision/$1.png
}
vshot 01-chat -sidra.visionOpen w1 -sidra.visionChat YES
vshot 02-terminal -sidra.visionOpen w3
vshot 03-voice -sidra.assistantDemo thread
vshot 04-sessions

# The store refuses a PNG with an alpha channel, and simctl writes one.
for f in build/shots/*/*.png; do ffmpeg -v error -y -i "$f" -pix_fmt rgb24 "$f.rgb.png" && mv "$f.rgb.png" "$f"; done
ls build/shots/*/
