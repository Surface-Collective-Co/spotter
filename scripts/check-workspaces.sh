#!/bin/bash
# Run after a Debug app build with -derivedDataPath .build/xcode and swift build.
# Link the actual app model without the app entry point, updater or normal settings.
set -euo pipefail
cd "$(dirname "$0")/.."
build="$PWD/.build/xcode/Build"
prod="$build/Products/Debug"
obj="$build/Intermediates.noindex/Spotter.build/Debug/Spotter.build/Objects-normal/$(uname -m)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
objects=()
for file in "$obj"/*.o; do
    [[ "$file" = */SpotterApp.o ]] || objects+=("$file")
done
xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macos14.0" \
    -I "$prod" -F "$prod" -Xcc -fmodule-map-file="$build/Intermediates.noindex/GeneratedModuleMaps/DeckLinkBridge.modulemap" \
    -Xlinker -rpath -Xlinker "$prod" scripts/check-workspaces.swift \
    "$prod/SpotterCore.o" "$prod/DeckLinkBridge.o" "${objects[@]}" -lc++ -o "$work/check"
SPOTTER_SETTINGS="$work/settings.json" "$work/check"
