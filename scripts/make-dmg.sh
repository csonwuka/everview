#!/bin/zsh
# Builds Everview for release and packs it into a .dmg for the website / GitHub Releases.
#
#   ./scripts/make-dmg.sh
#
# The release app talks to the Everview key server (EVERVIEW_SERVER_HOST in Config/Base.xcconfig)
# and is built WITHOUT API keys. The script stops if any key ends up in the app.
# The app is ad-hoc signed (no paid Apple Developer account), so users approve it once in
# System Settings → Privacy & Security → Open Anyway.
set -euo pipefail
cd "$(dirname "$0")/.."

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
VERSION=$(awk '/MARKETING_VERSION:/ {print $2; exit}' project.yml)
HOST=$(sed -nE 's/^[[:space:]]*EVERVIEW_SERVER_HOST[[:space:]]*=[[:space:]]*([^[:space:]]*).*/\1/p' Config/Base.xcconfig | head -1)
if [[ -z "$HOST" ]]; then
  echo "Set EVERVIEW_SERVER_HOST in Config/Base.xcconfig first (see server/README.md)." >&2
  exit 1
fi

echo "› Building Everview $VERSION (server: $HOST)…"
xcodegen generate >/dev/null
# generic/platform=macOS builds a universal app (Apple Silicon + Intel).
xcodebuild -project Everview.xcodeproj -scheme Everview -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath build/release \
  GEMINI_API_KEY= UNSPLASH_ACCESS_KEY= \
  build -quiet

APP=build/release/Build/Products/Release/Everview.app
PLIST="$APP/Contents/Info.plist"

echo "› Checking the app contains no API keys…"
for key in GeminiAPIKey UnsplashAccessKey; do
  value=$(/usr/libexec/PlistBuddy -c "Print :$key" "$PLIST" 2>/dev/null || true)
  if [[ -n "$value" ]]; then
    echo "ERROR: $key is set in the release app. Not packaging." >&2
    exit 1
  fi
done
if [[ "$(/usr/libexec/PlistBuddy -c 'Print :EverviewServerHost' "$PLIST")" != "$HOST" ]]; then
  echo "ERROR: the app doesn't point at $HOST." >&2
  exit 1
fi

ARCHS_BUILT=$(lipo -archs "$APP/Contents/MacOS/Everview")
if [[ "$ARCHS_BUILT" != *arm64* || "$ARCHS_BUILT" != *x86_64* ]]; then
  echo "ERROR: expected a universal app, got: $ARCHS_BUILT" >&2
  exit 1
fi

echo "› Packing the .dmg…"
STAGE=build/dmg-stage
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Everview" -srcfolder "$STAGE" -ov -format UDZO build/Everview.dmg >/dev/null
cp build/Everview.dmg "build/Everview-$VERSION.dmg"
rm -rf "$STAGE"

SIZE=$(du -m build/Everview.dmg | cut -f1)
echo "✓ build/Everview.dmg (and Everview-$VERSION.dmg), about ${SIZE} MB"
