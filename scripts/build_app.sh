#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
MACOS_DIR="$ROOT_DIR/macos"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/TypelessLocal.app"

echo "==> Building TypelessLocal (release)..."
swift build --disable-sandbox --package-path "$MACOS_DIR" -c release

BIN_PATH="$MACOS_DIR/.build/release/TypelessLocal"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: compiled binary not found at $BIN_PATH"
  exit 1
fi

echo "==> Generating AppIcon.icns..."
TMP_ICON_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_ICON_DIR"' EXIT
swift "$ROOT_DIR/scripts/make_icon.swift" "$TMP_ICON_DIR/AppIcon.icns"

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/TypelessLocal"
chmod +x "$APP_BUNDLE/Contents/MacOS/TypelessLocal"
cp "$TMP_ICON_DIR/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

# Link local MLX Python engine directory into app Resources
ln -sfn "$ROOT_DIR/engine" "$APP_BUNDLE/Contents/Resources/engine"

cat > "$APP_BUNDLE/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>Typeless Local</string>
    <key>CFBundleExecutable</key>
    <string>TypelessLocal</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.TypelessLocal</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Typeless Local</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <false/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Typeless Local 需要使用麦克风进行本地离线中英语音转写，音频数据不会上传到任何服务器。</string>
</dict>
</plist>
EOF

echo "==> Ad-hoc signing app bundle..."
codesign --force --sign - "$APP_BUNDLE"

echo "==> Done! App bundle ready at:"
echo "    $APP_BUNDLE"
