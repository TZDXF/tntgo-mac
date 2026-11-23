#!/bin/zsh
set -euo pipefail

cd "${0:A:h}/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

CONFIGURATION="${1:-release}"
APP="dist/TNT Go.app"
swift build -c "$CONFIGURATION" --product TNTGo

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp ".build/$CONFIGURATION/TNTGo" "$APP/Contents/MacOS/TNTGo"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
    <key>CFBundleDisplayName</key><string>TNT go</string>
    <key>CFBundleExecutable</key><string>TNTGo</string>
    <key>CFBundleIdentifier</key><string>dev.tntgo.mac</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>TNT go</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.3.0</string>
    <key>CFBundleVersion</key><string>4</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSInputMonitoringUsageDescription</key><string>读取与键盘共用 HID 接口的 TNT go 触控板报告，仅处理触控板和鼠标报告，不记录键盘输入。</string>
    <key>NSAccessibilityUsageDescription</key><string>将 TNT go 触屏和触控板输入转换为 Mac 的指针、点击、滚动与手势事件。</string>
    <key>NSCameraUsageDescription</key><string>仅在手动开启的音视频测试中预览 TNT go 摄像头，不保存或上传画面。</string>
    <key>NSMicrophoneUsageDescription</key><string>仅在手动开启的音视频测试中检测 TNT go 麦克风电平，不保存或上传录音。</string>
    <key>NSAppleEventsUsageDescription</key><string>三指轻扫手势需要通过 System Events 发送调度中心、应用窗口和切换桌面的系统快捷键。</string>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist"
if [[ -n "${TNTGO_SIGN_IDENTITY:-}" ]]; then
    SIGN_IDENTITY="$TNTGO_SIGN_IDENTITY"
elif LOCAL_HASH="$(security find-identity login.keychain-db 2>/dev/null | sed -n 's/^ *[0-9]) \([A-F0-9]\{40\}\) "TNT go Local Development".*/\1/p' | head -1)"; [[ -n "$LOCAL_HASH" ]]; then
    SIGN_IDENTITY="$LOCAL_HASH"
else
    SIGN_IDENTITY='-'
fi
codesign --force --sign "$SIGN_IDENTITY" --identifier dev.tntgo.mac "$APP"
printf '\nBuilt: %s\n' "${PWD}/$APP"
