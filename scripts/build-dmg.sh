#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$SCRIPT_DIR"

BUILD_SCRATCH="/tmp/chargeplan-dmg-build"
DIST_DIR="$SCRIPT_DIR/dist"
STAGING_DIR="/tmp/chargeplan-dmg-staging"
APP_BUNDLE="$STAGING_DIR/ChargePlan.app"
DMG_PATH="$DIST_DIR/ChargePlan.dmg"

echo "🔨 Building Apple Silicon (arm64) CLI & Menu Bar App..."
swift build -c release --build-system native --scratch-path "$BUILD_SCRATCH" --arch arm64

mkdir -p "$SCRIPT_DIR/bin" "$DIST_DIR"
rm -rf "$STAGING_DIR"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

echo "📦 Packaging native arm64 binaries..."
cp "$BUILD_SCRATCH/arm64-apple-macosx/release/chargeplan" "$SCRIPT_DIR/bin/chargeplan"
strip -x "$SCRIPT_DIR/bin/chargeplan"
codesign --force --sign - "$SCRIPT_DIR/bin/chargeplan"

cp "$BUILD_SCRATCH/arm64-apple-macosx/release/ChargePlanApp" "$APP_BUNDLE/Contents/MacOS/ChargePlanApp"
strip -x "$APP_BUNDLE/Contents/MacOS/ChargePlanApp"
codesign --force --sign - "$APP_BUNDLE/Contents/MacOS/ChargePlanApp"

cp "$SCRIPT_DIR/bin/chargeplan" "$APP_BUNDLE/Contents/Resources/chargeplan"
if [[ -f "$SCRIPT_DIR/assets/AppIcon.icns" ]]; then
    cp "$SCRIPT_DIR/assets/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi
chmod 755 "$APP_BUNDLE/Contents/MacOS/ChargePlanApp" "$APP_BUNDLE/Contents/Resources/chargeplan"

VERSION="$(grep 'public let ChargePlanVersion =' Sources/ChargePlanCore/UpdateChecker.swift | cut -d '"' -f2)"

cat > "$APP_BUNDLE/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>ChargePlanApp</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>io.github.wixe.chargeplan.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>ChargePlan</string>
    <key>CFBundleDisplayName</key>
    <string>ChargePlan</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$VERSION</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

echo -n "APPL????" > "$APP_BUNDLE/Contents/PkgInfo"

codesign --force --deep --sign - "$APP_BUNDLE"

# Create /Applications symlink for Drag-and-Drop DMG
ln -s /Applications "$STAGING_DIR/Applications"

echo "💿 Packaging Drag-and-Drop DMG ($DMG_PATH)..."
rm -f "$DMG_PATH"
hdiutil create \
    -volname "ChargePlan" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

# Safely copy ChargePlan.app into /Applications on this Mac as well
if [[ -w "/Applications" ]]; then
    TRASH_OLD="/tmp/ChargePlan-build-old-$RANDOM.app"
    mv /Applications/ChargePlan.app "$TRASH_OLD" 2>/dev/null || true
    cp -R "$APP_BUNDLE" /Applications/ChargePlan.app 2>/dev/null || true
    rm -rf "$TRASH_OLD" 2>/dev/null || true
fi

rm -rf "$BUILD_SCRATCH" "$STAGING_DIR"

echo "✅ Built $DMG_PATH and installed /Applications/ChargePlan.app"
ls -lh "$DMG_PATH"
