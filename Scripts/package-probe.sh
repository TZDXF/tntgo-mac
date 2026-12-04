#!/bin/zsh
set -euo pipefail

cd "${0:A:h}/.."
APP="dist/TNT Go Probe.app"
BINARY="tntgo-probe"

swift build --product "$BINARY"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "Resources/Icon/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp ".build/debug/$BINARY" "$APP/Contents/MacOS/$BINARY"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
    <key>CFBundleExecutable</key><string>tntgo-probe</string>
    <key>CFBundleIdentifier</key><string>dev.tntgo.mac.probe</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>TNT Go Probe</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSUIElement</key><true/>
    <key>NSInputMonitoringUsageDescription</key><string>读取 TNT go 触控板的 HID 输入，以提供指针和点击功能。</string>
    <key>NSAccessibilityUsageDescription</key><string>将 TNT go 触摸输入转换为 Mac 的指针、点击和滚动事件。</string>
</dict>
</plist>
PLIST
codesign --force --sign - --identifier dev.tntgo.mac.probe "$APP"
printf '%s\n' "${PWD}/$APP"
