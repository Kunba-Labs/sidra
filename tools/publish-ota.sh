#!/usr/bin/env bash
# Development-signed builds of HEAD as install links on one page, on this Mac's Tailscale name (port 8443).
# iPhone and iPad share one build; Apple Vision Pro has its own. Publishing one keeps the other on the page.
# Only devices registered on the team can install. A Vision Pro registers when it is paired with Xcode once
# (Vision Pro: Settings > General > Remote Devices; Mac: Xcode > Window > Devices). Tailscale must be on
# while a device downloads.
#
#   tools/publish-ota.sh             build for iPhone and iPad, then publish
#   tools/publish-ota.sh vision      build for Vision Pro, then publish
#   tools/publish-ota.sh --no-build  rebuild the page from the last builds
#
# The page also shows the keys a new device needs (OpenAI, GitLab, GitHub), read from this Mac when the page is
# made. They are in build/ only, which git ignores, and the page is served to the tailnet only.
set -euo pipefail
cd "$(dirname "$0")/.."

KEY_ID=${ASC_KEY_ID:-H9PLG58DB9}
ISSUER=${ASC_ISSUER_ID:-d5f5385b-5e34-4d70-925d-0debd3a3e090}
KEY=${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_${KEY_ID}.p8}
ROOT=${SIDRA_OTA_ROOT:-$PWD/build/ota}
SITE=$ROOT/site
LOCAL_PORT=18771
HTTPS_PORT=8443
TS=/Applications/Tailscale.app/Contents/MacOS/Tailscale

PLAT=ios; BUILD=1
for a in "$@"; do case $a in vision) PLAT=vision ;; ios) PLAT=ios ;; --no-build) BUILD=0 ;; esac; done

dd_of() { [[ $1 == vision ]] && echo "$ROOT/dd-vision" || echo "$ROOT/dd"; }
app_of() { [[ $1 == vision ]] && echo "$(dd_of vision)/Build/Products/Release-xros/Sidra.app" || echo "$(dd_of ios)/Build/Products/Release-iphoneos/Sidra.app"; }

HOST=$("$TS" status --json | python3 -c "import json,sys; print(json.load(sys.stdin)['Self']['DNSName'].rstrip('.'))")
BASE=https://$HOST:$HTTPS_PORT
mkdir -p "$SITE"

# A profile without the headset builds fine and then fails on it: no paired Vision Pro, no Vision Pro build.
if (( BUILD )) && [[ $PLAT == vision ]] && ! grep -q "Apple Vision Pro.*physical" <<<"$(xcrun devicectl list devices 2>/dev/null)"; then   # no pipe: grep -q ends early and pipefail then reads that as "none"
  echo "no Vision Pro paired with this Mac: pair it with Xcode first (Vision Pro: Settings > General > Remote Devices)"; exit 1
fi

if (( BUILD )); then
  dest='generic/platform=iOS'; [[ $PLAT == vision ]] && dest='generic/platform=visionOS'
  xcodegen generate >/dev/null
  echo "building $(git rev-parse --short HEAD) for ${PLAT}…"
  rm -rf "$(app_of $PLAT)"   # a new profile alone does not sign the app again: the old seal then fails on the device
  xcodebuild build -project Sidra.xcodeproj -scheme Sidra -configuration Release -destination "$dest" \
    -derivedDataPath "$(dd_of $PLAT)" -skipPackagePluginValidation -skipMacroValidation \
    CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD)" \
    -allowProvisioningUpdates -authenticationKeyPath "$KEY" -authenticationKeyID "$KEY_ID" -authenticationKeyIssuerID "$ISSUER" \
    > "$ROOT/build-$PLAT.log" 2>&1 || { grep -E "error:" "$ROOT/build-$PLAT.log" | sort -u | head -20; echo "build failed, log: $ROOT/build-$PLAT.log"; exit 1; }

  # Package: the page's folder for this platform gets its .ipa, manifest and the commit it was built from.
  APP=$(app_of $PLAT); OUT=$SITE/$PLAT; COMMIT=$(git rev-parse --short HEAD)
  codesign --verify --deep --strict "$APP" || { echo "the build's signature is not valid: not published"; exit 1; }
  rm -rf "$OUT" "$ROOT/payload"; mkdir -p "$OUT" "$ROOT/payload/Payload"
  cp -cR "$APP" "$ROOT/payload/Payload/"
  (cd "$ROOT/payload" && zip -qry -1 "$OUT/Sidra.ipa" Payload)
  rm -rf "$ROOT/payload"
  echo "$COMMIT" > "$OUT/commit"; date '+%-d %b %H:%M' > "$OUT/date"
  # The app icon, for the row of this build in Sidra's build note.
  sips -z 180 180 "$(cd "$(dirname "$0")/.." && pwd)/Sidra/Assets.xcassets/AppIcon.appiconset/icon-1024.png" --out "$OUT/icon.png" >/dev/null
  VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Info.plist")
  cat > "$OUT/manifest.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>items</key><array><dict>
<key>assets</key><array><dict><key>kind</key><string>software-package</string><key>url</key><string>$BASE/$PLAT/Sidra.ipa?$(date +%s)</string></dict><dict><key>kind</key><string>display-image</string><key>url</key><string>$BASE/icon.png</string></dict><dict><key>kind</key><string>full-size-image</string><key>url</key><string>$BASE/icon-1024.png</string></dict></array>
<key>metadata</key><dict><key>bundle-identifier</key><string>nl.kunba.sidra</string><key>bundle-version</key><string>$VERSION</string><key>kind</key><string>software</string><key>title</key><string>Sidra</string></dict>
</dict></array></dict></plist>
PLIST
fi

# The page: one card per build that exists.
cp design/icon/icon-180.png "$SITE/icon.png"
cp design/icon/icon-1024.png "$SITE/icon-1024.png"
card() {   # <folder> <title> <devices>
  [[ -f "$SITE/$1/Sidra.ipa" ]] || return 0
  local size; size=$(du -m "$SITE/$1/Sidra.ipa" | cut -f1)
  cat <<CARD
<section style="background:#12151a;border:1px solid rgba(255,255,255,.065);border-radius:14px;padding:20px 22px;margin:12px 0;text-align:left;display:flex;align-items:center;gap:16px">
<div style="flex:1"><h2 style="font-size:19px;margin:0 0 4px">$2</h2><p style="color:#828b98;margin:0;font-size:14px">$3. Build $(cat "$SITE/$1/commit"), $(cat "$SITE/$1/date"), $size MB</p></div>
<a style="background:#5ad6a0;color:#0c0e12;padding:12px 22px;border-radius:10px;font-weight:700;text-decoration:none" href="itms-services://?action=download-manifest&url=$BASE/$1/manifest.plist">Install</a></section>
CARD
}
key_row() {   # <label> <value>: nothing when this Mac has no value
  [[ -n ${2:-} ]] || return 0
  local v; v=$(printf %s "$2" | python3 -c 'import html,sys; sys.stdout.write(html.escape(sys.stdin.read()))')
  cat <<ROW
<div style="display:flex;align-items:center;gap:10px;padding:10px 0;border-top:1px solid rgba(255,255,255,.065)"><div style="flex:1;min-width:0"><div style="color:#828b98;font-size:13px">$1</div><code style="font:13px ui-monospace,monospace;word-break:break-all">$v</code></div>
<button aria-label="Copy $1" onclick="navigator.clipboard.writeText(this.previousElementSibling.lastElementChild.textContent);this.style.color='#5ad6a0'" style="background:none;border:0;color:#828b98;padding:10px;cursor:pointer"><svg width=18 height=18 viewBox="0 0 24 24" fill=none stroke=currentColor stroke-width=2><rect x=9 y=9 width=12 height=12 rx=2/><path d="M5 15V5a2 2 0 0 1 2-2h10"/></svg></button></div>
ROW
}
keys() {
  local host rows; host=$(glab config get host 2>/dev/null || true)
  rows=$(key_row "OpenAI key" "${OPENAI_API_KEY:-}"
         [[ -z $host ]] || { key_row "GitLab URL" "https://$host"; key_row "GitLab token" "$(glab config get token --host "$host" 2>/dev/null || true)"; }
         key_row "GitHub token" "$(gh auth token 2>/dev/null || true)")
  [[ -n $rows ]] || return 0
  cat <<KEYS
<details style="background:#12151a;border:1px solid rgba(255,255,255,.065);border-radius:14px;padding:14px 22px;margin:12px 0;text-align:left"><summary style="cursor:pointer;font-weight:600">Keys for a new device</summary><div style="margin-top:12px">$rows</div></details>
KEYS
}
{
  cat <<HEAD
<!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1"><title>Install Sidra</title><link rel=apple-touch-icon href=icon.png><link rel=icon href=icon.png>
<body style="background:#0c0e12;color:#d9dde3;font:17px -apple-system,sans-serif;margin:0;display:grid;place-items:center;min-height:100vh">
<main style="width:min(560px,92vw);text-align:center"><img src="icon.png" width=96 height=96 alt="" style="border-radius:22px;display:block;margin:0 auto 12px"><h1 style="font-size:28px;margin:0 0 6px">Sidra</h1><p style="color:#828b98;margin:0 0 8px">Private builds. Install the one for this device.</p>
HEAD
  card ios "iPhone and iPad" "One build for both"
  card vision "Apple Vision Pro" "visionOS"
  keys
  cat <<FOOT
<p style="color:#828b98;font-size:14px">Keep Tailscale on until the install finishes. Delete a TestFlight copy of Sidra first.</p></main>
FOOT
} > "$SITE/index.html"

# The iPad-only layout kept its build at the root; those links are gone now.
rm -f "$SITE/Sidra.ipa" "$SITE/manifest.plist"

pkill -f "http.server $LOCAL_PORT" 2>/dev/null || true
nohup python3 -m http.server "$LOCAL_PORT" --bind 127.0.0.1 --directory "$SITE" >"$ROOT/site.log" 2>&1 </dev/null &
disown
"$TS" serve --bg --https="$HTTPS_PORT" "http://127.0.0.1:$LOCAL_PORT" >/dev/null
echo "$BASE/"
