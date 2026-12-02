#!/usr/bin/env bash
# Archive, export and upload Sidra to TestFlight.
#
#   tools/testflight.sh            bump build number, archive, export, upload
#   tools/testflight.sh --no-bump  reuse the current CURRENT_PROJECT_VERSION
#   tools/testflight.sh --vision   the Apple Vision Pro build (same target, visionOS); combine with --no-bump
#                                  to ship the build number the iOS upload just used. Testers: internal group "Me".
#   tools/testflight.sh --build N  CI: build number N, with no change to project.yml (the workflow passes the commit count)
#
# Signing is automatic with the App Store Connect API key (no Apple ID in Xcode on this Mac).
set -euo pipefail
cd "$(dirname "$0")/.."

# Your App Store Connect API key: ASC_KEY_ID, ASC_ISSUER_ID, and the .p8 in ~/.appstoreconnect/private_keys/.
KEY_ID=${ASC_KEY_ID:?set ASC_KEY_ID}
ISSUER=${ASC_ISSUER_ID:?set ASC_ISSUER_ID}
KEY=${ASC_KEY_PATH:-~/.appstoreconnect/private_keys/AuthKey_${KEY_ID}.p8}
TEAM=${DEVELOPMENT_TEAM:-KF53B4S5HD}
OUT=build/testflight

PLATFORM=iOS; ALTOOL=ios; BUILD=
while (( $# )); do
  case $1 in
    --vision) PLATFORM=visionOS; ALTOOL=visionos; OUT=build/testflight-vision ;;
    --build) BUILD=$2; shift ;;
    --no-bump) BUILD=${BUILD:-keep} ;;
    *) echo "unknown argument $1"; exit 2 ;;
  esac
  shift
done
mkdir -p "$OUT"
NUMBER=(); if [[ $BUILD =~ ^[0-9]+$ ]]; then NUMBER=(CURRENT_PROJECT_VERSION="$BUILD"); fi

if [[ -z $BUILD ]]; then
  # The app's line is the first; the USB driver target keeps its own.
  line=$(grep -nE '^\s*CURRENT_PROJECT_VERSION:' project.yml | head -1 | cut -d: -f1)
  current=$(sed -n "${line}p" project.yml | awk '{print $2}')
  next=$((current + 1))
  sed -i "" "${line}s/^\([[:space:]]*CURRENT_PROJECT_VERSION:\) .*/\1 $next/" project.yml
  echo "build number $current -> $next"
fi
xcodegen generate >/dev/null

options() {   # <method>: writes the export options for it
  cat > "$OUT/$1.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>$1</string>
  <key>destination</key><string>export</string>
  <key>teamID</key><string>$TEAM</string>
  <key>signingStyle</key><string>automatic</string>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
EOF
}

# A failed step stops the script: the whole output goes to a log, its short lines to the screen.
run() {   # <log> <pattern> <command…>
  local log=$1 pattern=$2 rc=0; shift 2
  "$@" > "$log" 2>&1 || rc=$?
  grep -E "$pattern" "$log" | sort -u || true
  if (( rc != 0 )); then tail -30 "$log"; echo "failed, log: $log"; exit "$rc"; fi
}

AUTH=(-allowProvisioningUpdates -authenticationKeyPath "$KEY" -authenticationKeyID "$KEY_ID" -authenticationKeyIssuerID "$ISSUER")

echo "archiving…"
run "$OUT/archive.log" 'error:|warning: .*(Sidra/|Packages/Sidra)|ARCHIVE (SUCCEEDED|FAILED)' \
  xcodebuild archive -project Sidra.xcodeproj -scheme Sidra -configuration Release \
  -destination "generic/platform=$PLATFORM" -archivePath "$OUT/Sidra.xcarchive" \
  -skipPackagePluginValidation -skipMacroValidation "${AUTH[@]}" ${NUMBER[@]+"${NUMBER[@]}"}

export_() {   # <method> <folder>
  options "$1"; rm -rf "$2"
  run "$OUT/export-$1.log" 'error:|EXPORT (SUCCEEDED|FAILED)|Exported' \
    xcodebuild -exportArchive -archivePath "$OUT/Sidra.xcarchive" -exportOptionsPlist "$OUT/$1.plist" -exportPath "$2" "${AUTH[@]}"
}

echo "exporting…"
export_ app-store-connect "$OUT/export"
IPA=$(ls "$OUT"/export/*.ipa | head -1)
echo "uploading ${IPA}…"
run "$OUT/upload.log" 'UPLOAD|error|Error|successfully' \
  xcrun altool --upload-app -f "$IPA" -t $ALTOOL --apple-id "${ASC_APP_ID:-6840424047}" --apiKey "$KEY_ID" --apiIssuer "$ISSUER"
echo "done. Build appears in App Store Connect after processing (5 to 15 minutes)."
