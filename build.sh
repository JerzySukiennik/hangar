#!/bin/zsh
# Hangar - builds Hangar.app (Swift shell + launcher page + bundled catalog and covers) and installs it to /Applications.
set -e
cd "$(dirname "$0")"
APP="build/Hangar.app"
RES="$APP/Contents/Resources"
ARCH="$(uname -m)"
LABS="../gzowo-labs/site"

rm -rf build && mkdir -p "$APP/Contents/MacOS" "$RES/web/covers" build/icon.iconset
nice -n 10 swiftc -O -swift-version 5 -target "$ARCH-apple-macosx14.0" Sources/*.swift -o "$APP/Contents/MacOS/Hangar"

cp -R web/. "$RES/web/"
if ! curl -fsS --max-time 15 https://gzowo.fun/data/projects.json -o "$RES/web/catalog.json"; then
  cp "$LABS/data/projects.json" "$RES/web/catalog.json"
fi
[ -d "$LABS/project-images" ] && cp "$LABS/project-images/"*.webp "$RES/web/covers/" 2>/dev/null || true

cp Info.plist "$APP/Contents/Info.plist"
swift icon/make_icon.swift build/icon.png
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon.png --out "build/icon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s * 2)) $((s * 2)) build/icon.png --out "build/icon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns build/icon.iconset -o "$RES/AppIcon.icns"

SIGN_ID="$(security find-identity -p codesigning 2>/dev/null | grep -o '"[^"]*Local Signing"' | head -1 | tr -d '"')"
codesign -s "${SIGN_ID:--}" --force --identifier fun.gzowo.hangar "$APP"

if [ "${NO_INSTALL:-}" = "" ]; then
  DEST="/Applications"
  [ -w "$DEST" ] || DEST="$HOME/Applications"
  mkdir -p "$DEST"
  WAS_OPEN=""
  if pgrep -x Hangar >/dev/null; then
    WAS_OPEN=1
    osascript -e 'tell application "Hangar" to quit' >/dev/null 2>&1 || true
    for i in $(seq 1 30); do pgrep -x Hangar >/dev/null || break; sleep 0.2; done
    pkill -x Hangar 2>/dev/null || true
    sleep 0.5
  fi
  rm -rf "$DEST/Hangar.app"
  ditto "$APP" "$DEST/Hangar.app"
  echo "installed: $DEST/Hangar.app"
  [ -n "$WAS_OPEN" ] && open -a "$DEST/Hangar.app" && echo "reopened"
else
  echo "built: $APP"
fi
