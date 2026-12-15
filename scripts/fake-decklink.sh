#!/bin/zsh
# Builds a pretend Blackmagic DeckLink driver (Tests/FakeDeckLink) into OUT_DIR/DeckLinkAPI.framework,
# for testing Spotter's direct DeckLink connection on a Mac with no card:
#   scripts/fake-decklink.sh /tmp/fake
#   SPOTTER_DECKLINK_FRAMEWORK=/tmp/fake/DeckLinkAPI.framework swift run spotter-sim feed-input "DeckLink Fake (1)" 6
set -e
out="${1:?usage: fake-decklink.sh OUT_DIR}"
root="${0:A:h:h}"
fw="$out/DeckLinkAPI.framework"
mkdir -p "$fw"
xcrun clang++ -std=c++17 -dynamiclib -fvisibility=hidden -I "$root/Sources/DeckLinkBridge/sdk" \
  -framework CoreFoundation -o "$fw/DeckLinkAPI" "$root/Tests/FakeDeckLink/FakeDeckLink.cpp"
cat > "$fw/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>DeckLinkAPI</string>
<key>CFBundleIdentifier</key><string>co.surface-collective.spotter.fake-decklink</string>
<key>CFBundlePackageType</key><string>FMWK</string>
</dict></plist>
PLIST
echo "$fw"
