#!/bin/bash
# Builds the macOS installer disk image: build/DriveCloner-<version>.dmg
# Open the .dmg and drag DriveCloner onto the Applications folder.
set -euo pipefail
cd "$(dirname "$0")"

bash build_app.sh

APP="build/DriveCloner.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="build/DriveCloner-$VERSION.dmg"

# Stage the app and an Applications link in a temporary folder.
STAGE="$(mktemp -d)/dmg"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/DriveCloner.app"
ln -s /Applications "$STAGE/Applications"
# Remove Finder attributes so the app inside the disk image keeps a clean signature.
xattr -cr "$STAGE" 2>/dev/null || true

rm -f "$DMG"
hdiutil create -volname "Drive Cloner" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$(dirname "$STAGE")"

echo "Installer: $DMG"
echo "Open it, then drag DriveCloner onto Applications."
