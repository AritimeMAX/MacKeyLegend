#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="MacKeyLegend"
BUNDLE_ID="com.local.MacKeyLegend"
VERSION="1.2.0"

MODE="local"
for arg in "$@"; do
    case "$arg" in
        --install) MODE="install" ;;
        --release) MODE="release" ;;
        *)
            echo "Usage: $0 [--install | --release]"
            exit 1
            ;;
    esac
done

if [ "$MODE" = "install" ]; then
    APP_BUNDLE="/Applications/$APP_NAME.app"
else
    mkdir -p "$DIR/build"
    APP_BUNDLE="$DIR/build/$APP_NAME.app"
fi

CONTENTS="$APP_BUNDLE/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS" "$RESOURCES"

if [ -f "$DIR/Resources/AppIcon.icns" ]; then
    cp "$DIR/Resources/AppIcon.icns" "$RESOURCES/AppIcon.icns"
fi

cat > "$CONTENTS/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>用于全屏冻结选区截图、OCR 识别与贴图功能</string>
</dict>
</plist>
EOF

swiftc -O \
    -framework Cocoa \
    -framework SwiftUI \
    -framework Carbon \
    -framework ScreenCaptureKit \
    -framework Vision \
    -Xlinker -weak_framework -Xlinker Translation \
    -framework CoreImage \
    "$DIR"/Sources/*.swift \
    -o "$MACOS/$APP_NAME"

if security find-identity -p codesigning 2>/dev/null | grep -q "MacKeyLegend Local Signer"; then
    codesign --force --deep --sign "MacKeyLegend Local Signer" --identifier "$BUNDLE_ID" "$APP_BUNDLE"
else
    codesign --force --deep --sign - --identifier "$BUNDLE_ID" "$APP_BUNDLE"
fi

echo "Built: $APP_BUNDLE"

if [ "$MODE" = "release" ]; then
    ZIP_PATH="$DIR/build/${APP_NAME}-${VERSION}-macOS.zip"
    rm -f "$ZIP_PATH"
    ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
    echo "Packaged: $ZIP_PATH"
fi
