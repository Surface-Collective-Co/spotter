#!/bin/bash
# Makes a Spotter release: signed with your Developer ID, notarized by Apple, zipped, signed for
# the updater, plus the update feed. Everything lands in dist/release/.
# Needs: Xcode signed in to your Apple developer team, the update signing key
# (~/.config/spotter/update-signing-key, made once with `swift scripts/update-tool.swift keygen`),
# and your release settings in ~/.config/spotter/release.env (see scripts/release.env.example).
set -euo pipefail
cd "$(dirname "$0")/.."

CONF="${SPOTTER_RELEASE_ENV:-$HOME/.config/spotter/release.env}"
# shellcheck source=/dev/null
[ -f "$CONF" ] && source "$CONF"
TEAM="${SPOTTER_TEAM:?Set SPOTTER_TEAM (your Apple team ID) in $CONF}"
BASE_URL="${SPOTTER_UPDATE_URL:?Set SPOTTER_UPDATE_URL (where the update files are served) in $CONF}"
PUBLIC_KEY="${SPOTTER_UPDATE_PUBLIC_KEY:?Set SPOTTER_UPDATE_PUBLIC_KEY (the public half of the update key) in $CONF}"
WORK=.build/release-work
OUT=dist/release
rm -rf .build/release-work dist/release
mkdir -p "$WORK" "$OUT"

# Every release gets a bigger build number than the last: the number of commits on main, plus 200
# because the public history starts fresh after builds up to 132 were already out.
BUILD="${SPOTTER_BUILD:-$(( $(git rev-list --count HEAD) + 200 ))}"
COMMIT=$(git rev-parse HEAD)

echo "== Building (build $BUILD)"
xcodegen generate >/dev/null
xcodebuild -project Spotter.xcodeproj -scheme Spotter -configuration Release \
  -archivePath "$WORK/Spotter.xcarchive" -derivedDataPath .build/archive archive \
  CURRENT_PROJECT_VERSION="$BUILD" CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM=$TEAM \
  SPOTTER_FEED_URL="$BASE_URL/appcast.xml" SPOTTER_UPDATE_PUBLIC_KEY="$PUBLIC_KEY" \
  CODE_SIGN_IDENTITY="Apple Development" -allowProvisioningUpdates -quiet
APP_IN_ARCHIVE="$WORK/Spotter.xcarchive/Products/Applications/Spotter.app"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP_IN_ARCHIVE/Contents/Info.plist")
FEED_IN_APP=$(/usr/libexec/PlistBuddy -c 'Print SUFeedURL' "$APP_IN_ARCHIVE/Contents/Info.plist")
[ "$FEED_IN_APP" = "$BASE_URL/appcast.xml" ] || { echo "The release has the wrong update feed: '$FEED_IN_APP'"; exit 1; }

echo "== Signing with Developer ID and sending to Apple for notarization"
cat >"$WORK/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>developer-id</string>
<key>teamID</key><string>$TEAM</string>
<key>signingStyle</key><string>automatic</string>
<key>destination</key><string>upload</string>
</dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$WORK/Spotter.xcarchive" -exportOptionsPlist "$WORK/export.plist" \
  -exportPath "$WORK/export" -allowProvisioningUpdates >"$WORK/export.log" 2>&1 \
  || { tail -20 "$WORK/export.log"; exit 1; }

echo "== Waiting for Apple's notarization (usually a few minutes)"
for i in $(seq 1 90); do
  if xcodebuild -exportNotarizedApp -archivePath "$WORK/Spotter.xcarchive" -exportPath "$WORK/notarized" \
    >"$WORK/notarized.log" 2>&1; then
    break
  fi
  if [ "$i" = 90 ]; then
    echo "Apple hasn't finished notarizing after 30 minutes:"
    tail -5 "$WORK/notarized.log"
    exit 1
  fi
  sleep 20
done
APP="$WORK/notarized/Spotter.app"
spctl -a -t exec "$APP"
xcrun stapler validate "$APP" >/dev/null

echo "== Packaging"
ZIP="Spotter-$VERSION-$BUILD.zip"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/$ZIP"
cp "$OUT/$ZIP" "$OUT/Spotter.zip" # always the newest, for first installs
swift scripts/update-tool.swift appcast "$OUT/$ZIP" "$VERSION" "$BUILD" "$BASE_URL/$ZIP" "$OUT/appcast.xml"
printf '{"commit": "%s", "version": "%s", "build": %s}\n' "$COMMIT" "$VERSION" "$BUILD" >"$OUT/version.json"
echo "Release ready in $OUT: Spotter $VERSION (build $BUILD)"
