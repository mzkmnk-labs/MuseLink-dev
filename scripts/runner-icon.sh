#!/usr/bin/env bash
# The test target's Info.plist belongs to the plug-in. Customize a local copy
# of the wrapper template before Xcode builds and signs the Runner.
set -euo pipefail
runner="${DERIVED_FILE_DIR:?}/MuseMouseRunner.app"
mkdir -p "$DERIVED_FILE_DIR"
rm -rf "$runner"
ditto "$PLATFORM_DIR/Developer/Library/Xcode/Agents/XCTRunner.app" "$runner"
plutil -replace CFBundleDisplayName -string MuseMouse "$runner/Info.plist"
plutil -replace CFBundleIcons -json '{"CFBundlePrimaryIcon":{"CFBundleIconFiles":["Cursor60"]}}' "$runner/Info.plist"
icon="$SRCROOT/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
for scale in 2 3; do
    size=$((60 * scale))
    sips -z "$size" "$size" "$icon" --out "$runner/Cursor60@${scale}x.png"
done
