#!/bin/sh
# Builds dist/Hush.app, signed for use on this Mac.
set -eu
cd "$(dirname "$0")"
swift build -c release --product Hush
app=dist/Hush.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/Hush" "$app/Contents/MacOS/Hush"
cp Resources/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "Built $app"
