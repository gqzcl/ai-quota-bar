#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "==> Building AIQuotaBar (release)..."
swift build -c release

APP_NAME="AI Quota Bar"
APP_VERSION="${APP_VERSION:-0.1.0}"
APP_VERSION="${APP_VERSION#v}"
APP_BUNDLE="$ROOT_DIR/dist/${APP_NAME}.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

BIN_PATH="$(swift build -c release --show-bin-path)/AIQuotaBar"
cp "$BIN_PATH" "$MACOS_DIR/AIQuotaBar"
chmod +x "$MACOS_DIR/AIQuotaBar"

if [ -d "$ROOT_DIR/chrome-extension" ]; then
    cp -R "$ROOT_DIR/chrome-extension" "$RESOURCES_DIR/chrome-extension"
fi

cat > "$CONTENTS_DIR/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>AI Quota Bar</string>
    <key>CFBundleExecutable</key>
    <string>AIQuotaBar</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.aiquotabar</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>AI Quota Bar</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>用于通过 SSH 只读同步局域网内其他设备的 Codex 与 Antigravity Token 消耗统计。</string>
</dict>
</plist>
EOF

echo "==> Ad-hoc signing app bundle..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> Verifying signature..."
codesign --verify --verbose "$APP_BUNDLE"

if [ "${PACKAGE_ZIP:-0}" = "1" ]; then
    echo "==> Packaging release zip archives (v${APP_VERSION})..."
    APP_ZIP="$ROOT_DIR/dist/AI-Quota-Bar-v${APP_VERSION}-macos-arm64.zip"
    EXT_ZIP="$ROOT_DIR/dist/ai-quota-bar-chrome-extension-v${APP_VERSION}.zip"
    rm -f "$APP_ZIP" "$EXT_ZIP"
    ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$APP_ZIP"
    if [ -d "$ROOT_DIR/chrome-extension" ]; then
        ditto -c -k --keepParent "$ROOT_DIR/chrome-extension" "$EXT_ZIP"
    fi
    echo "    $APP_ZIP"
    echo "    $EXT_ZIP"
fi

echo "==> Done! App bundle created at:"
echo "    $APP_BUNDLE"
