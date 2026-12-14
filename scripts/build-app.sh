#!/bin/sh
# Builds dist/Moco.app and dist/Moco-<version>-mac.zip from the Swift package.
# The app is signed ad hoc (no Apple Developer account): on another Mac, open it the first
# time with right-click > Open, or allow it under System Settings > Privacy & Security.
set -eu
cd "$(dirname "$0")/.."

swift build -c release --product Moco
BIN="$(swift build -c release --show-bin-path)/Moco"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Sources/MocoApp/Info.plist)"
APP="dist/Moco.app"

rm -rf dist
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Moco"
cp Sources/MocoApp/Info.plist "$APP/Contents/Info.plist"
cp Sources/MocoApp/Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
/usr/libexec/PlistBuddy -c 'Add :CFBundleIconFile string AppIcon' "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"

ditto -c -k --keepParent "$APP" "dist/Moco-$VERSION-mac.zip"
echo "Built $APP and dist/Moco-$VERSION-mac.zip"
