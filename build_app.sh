#!/bin/bash
# Builds DriveCloner.app (universal: Apple silicon + Intel) in ./build
set -euo pipefail
cd "$(dirname "$0")"

echo "Building DriveCloner, clonehelper and qemulaunch (release)..."
swift build -c release
NATIVE_BIN="$(swift build -c release --show-bin-path)"

HOST_ARCH="$(uname -m)"
if [ "$HOST_ARCH" = "arm64" ]; then
    OTHER_TRIPLE="x86_64-apple-macosx13.0"
else
    OTHER_TRIPLE="arm64-apple-macosx13.0"
fi

OTHER_OK=0
OTHER_BIN=""
echo "Cross-building for $OTHER_TRIPLE (to make a universal app)..."
if swift build -c release --triple "$OTHER_TRIPLE" -Xswiftc -no-whole-module-optimization; then
    OTHER_BIN="$(swift build -c release --triple "$OTHER_TRIPLE" --show-bin-path)"
    if [ -f "$OTHER_BIN/DriveCloner" ] && [ -f "$OTHER_BIN/clonehelper" ] && [ -f "$OTHER_BIN/qemulaunch" ]; then
        OTHER_OK=1
    fi
fi
if [ "$OTHER_OK" != "1" ]; then
    echo "NOTE: cross-build failed. The app is built for $HOST_ARCH only."
    echo "      Run this script on a Mac with full Xcode to make a universal app."
fi

# Build and sign the app in a temporary folder. Some project folders (for
# example iCloud Drive) add Finder attributes that codesign rejects.
APP="build/DriveCloner.app"
STAGE="$(mktemp -d)/DriveCloner.app"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"

place() { # $1 = binary name, $2 = destination folder
    local name="$1" dest="$2"
    if [ "$OTHER_OK" = "1" ] && [ -f "$OTHER_BIN/$name" ]; then
        lipo -create "$NATIVE_BIN/$name" "$OTHER_BIN/$name" -output "$dest/$name"
    else
        cp "$NATIVE_BIN/$name" "$dest/$name"
    fi
    chmod +x "$dest/$name"
}

place DriveCloner "$STAGE/Contents/MacOS"
place clonehelper "$STAGE/Contents/Resources"
place qemulaunch "$STAGE/Contents/Resources"
# App icon (grey and neon green). Optional: a copy without the icon still builds.
if [ -f Resources/AppIcon.icns ]; then
    cp Resources/AppIcon.icns "$STAGE/Contents/Resources/AppIcon.icns"
fi

cat > "$STAGE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>DriveCloner</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.DriveCloner</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Drive Cloner</string>
    <key>CFBundleDisplayName</key>
    <string>Drive Cloner</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

# Ad-hoc signature so macOS will start the app on this Mac.
xattr -cr "$STAGE" 2>/dev/null || true
codesign --force --sign - "$STAGE/Contents/Resources/clonehelper" >/dev/null
codesign --force --sign - "$STAGE/Contents/Resources/qemulaunch" >/dev/null
codesign --force --sign - "$STAGE" >/dev/null

# Copy the signed app into ./build and remove the staging folder.
rm -rf "$APP"
mkdir -p build
ditto "$STAGE" "$APP"
rm -rf "$(dirname "$STAGE")"

echo "Built: $APP"
echo "Architectures (app):  $(lipo -archs "$APP/Contents/MacOS/DriveCloner")"
echo "Architectures (helper): $(lipo -archs "$APP/Contents/Resources/clonehelper")"
echo "Architectures (qemulaunch): $(lipo -archs "$APP/Contents/Resources/qemulaunch")"
echo "Run it with: open $APP"
