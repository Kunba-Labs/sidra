#!/bin/zsh
# The site's clips, from the demo mode: the agent's turn, an iPad tour (herdr, Pipelines, SSH, new tab) and the voice assistant.
# Usage: tools/site-clips.sh [ipad-sim-id]   → $site/media/clip-agent.mp4, clip-tour.mp4, clip-voice.mp4, clip-voice.jpg, ipad-board.jpg (raw files in build/clips)
# The site lives outside this repository; SIDRA_SITE names its folder.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
site=$(cd "${SIDRA_SITE:-$root/../kunba/website/public/sidra}" 2>/dev/null && pwd) || { echo "no site folder (set SIDRA_SITE)" >&2; exit 1; }
[ -d "$site/media" ] || { echo "no media folder in $site" >&2; exit 1; }
cd "$root"
IPAD=${1:-$(xcrun simctl list devices available | grep -m1 'iPad Pro 13-inch' | grep -oE '[0-9A-F-]{36}')}
out=build/clips; mkdir -p $out/shots
xcrun simctl boot $IPAD 2>/dev/null || true
xcrun simctl status_bar $IPAD override --time 9:41 --batteryLevel 100 --batteryState charged --wifiBars 3
xc=(-project Sidra.xcodeproj -scheme Sidra -destination "id=$IPAD" -derivedDataPath build/sim -skipPackagePluginValidation -skipMacroValidation -quiet)
xcodebuild build-for-testing $xc

# rec <name> <command…>: records the simulator while the command runs.
# The recorder stops before a failed command ends the script: zsh runs no EXIT trap and no always block on set -e.
rec() {
  xcrun simctl io $IPAD recordVideo --codec h264 --force $out/$1.raw.mov >/dev/null 2>&1 & local pid=$! rc=0
  sleep 2; "${@:2}" || rc=$?
  kill -INT $pid; wait $pid 2>/dev/null || true
  return $rc
}

# A recording that starts in portrait keeps the portrait frame: transpose turns it. One that starts in landscape needs none.
enc=(-an -c:v libx264 -crf 27 -preset slow -pix_fmt yuv420p -movflags +faststart)

# The hero clip: the demo agent types a turn with Sidra's keyboard up, and the keyboard is down when the agent's question shows.
# The test plays the turn twice. The cut is the second pass up to the question (keyboard up), then the question of the
# first pass (keyboard down), with a short fade between them.
# ponytail: the times fit one recording (screen clears at 32.4 s, the question shows at 42.9 s, the first pass's question
# from 25.0 s). Re-time them after a new recording: the test's steps and the simulator's launch move them.
rec ipad-agent env TEST_RUNNER_SIDRA_CLIP=1 xcodebuild test-without-building $xc -only-testing:SidraUITests/StoreScreenshotsUITests/testAgentTurnClip
ffmpeg -v error -y -i $out/ipad-agent.raw.mov -filter_complex "[0:v]scale=1280:960,fps=30,split=2[x][y];[x]trim=32.4:43.3,setpts=PTS-STARTPTS[a];[y]trim=25.5:32.3,setpts=PTS-STARTPTS[b];[a][b]xfade=transition=fade:duration=0.3:offset=10.6[v]" \
  -map "[v]" $enc $site/media/clip-agent.mp4
ffmpeg -v error -y -ss 14 -i $site/media/clip-agent.mp4 -frames:v 1 -q:v 3 $site/media/clip-agent.jpg   # the poster: the whole turn

# The tour: the store-screenshot test, cut to herdr, Pipelines, SSH and the new-tab sheet.
rec ipad-tour env TEST_RUNNER_SIDRA_SHOT_DIR=$PWD/$out/shots xcodebuild test-without-building $xc -only-testing:SidraUITests/StoreScreenshotsUITests/testStoreScreenshots
ffmpeg -v error -y -i $out/ipad-tour.raw.mov -filter_complex "[0:v]transpose=2,scale=1280:960,split=2[a][b];[a]trim=24.5:31,setpts=PTS-STARTPTS[a1];[b]trim=45:62,setpts=PTS-STARTPTS[b1];[a1][b1]concat=n=2:v=1,setpts=PTS/1.3,fps=30[v]" \
  -map "[v]" $enc $site/media/clip-tour.mp4

voice() {
  xcrun simctl terminate $IPAD nl.kunba.sidra 2>/dev/null || true
  xcrun simctl launch $IPAD nl.kunba.sidra -sidra.demo -sidra.freshWorkspace -sidra.noAutoFocus -sidra.onboarded YES -sidra.assistantDemo talk >/dev/null
  sleep 12
}
rec ipad-voice voice
ffmpeg -v error -y -ss 4 -i $out/ipad-voice.raw.mov -vf "transpose=2,scale=1280:960,fps=30" $enc $site/media/clip-voice.mp4
ffmpeg -v error -y -ss 2 -i $site/media/clip-voice.mp4 -frames:v 1 -q:v 3 $site/media/clip-voice.jpg
# The activity board, for the hero: the page fades to it while the device grows.
xcrun simctl terminate $IPAD nl.kunba.sidra 2>/dev/null || true
xcrun simctl launch $IPAD nl.kunba.sidra -sidra.demo -sidra.freshWorkspace -sidra.noAutoFocus -sidra.onboarded YES -sidra.boardOpen YES >/dev/null
sleep 8; rec ipad-board sleep 12   # the card that needs you has a moving edge, and the agents at work turn
ffmpeg -v error -y -ss 2 -t 8 -i $out/ipad-board.raw.mov -vf scale=1280:960,fps=30 $enc $site/media/clip-board.mp4
ffmpeg -v error -y -ss 2 -i $out/ipad-board.raw.mov -frames:v 1 -vf scale=1600:1200 -q:v 3 $site/media/ipad-board.jpg   # its poster
ls -la $site/media/clip-* $site/media/ipad-board.jpg
