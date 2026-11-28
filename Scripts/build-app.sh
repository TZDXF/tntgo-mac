#!/bin/zsh
set -euo pipefail

cd "${0:A:h}/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

CONFIGURATION="${1:-release}"
APP="dist/TNT Go.app"
swift build -c "$CONFIGURATION" --product TNTGo
# The software-volume HAL driver is our own code (Audio/TNTGoSoftwareVolume).
# It rides inside the app bundle so the install action can copy it with
# administrator authorization; nothing here is a third-party driver.
Scripts/build-virtual-audio.sh

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp ".build/$CONFIGURATION/TNTGo" "$APP/Contents/MacOS/TNTGo"
cp -R "dist/TNTGoSoftwareVolume.driver" "$APP/Contents/Resources/TNTGoSoftwareVolume.driver"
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
    <key>CFBundleShortVersionString</key><string>0.9.0</string>
    <key>CFBundleVersion</key><string>12</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSBluetoothAlwaysUsageDescription</key><string>直接扫描并连接 Smartisan Pencil 蓝牙手写笔，读取电量、按键、压力与原始输入报告。</string>
    <key>NSBluetoothPeripheralUsageDescription</key><string>直接扫描并连接 Smartisan Pencil 蓝牙手写笔。</string>
    <key>NSInputMonitoringUsageDescription</key><string>读取并转发 TNT go 实体键盘与触控板报告，用于 Fn 快捷键和指针操作，不记录输入内容。</string>
    <key>NSAccessibilityUsageDescription</key><string>将 TNT go 键盘、触屏和触控板输入转换为 Mac 的按键、指针、点击、滚动与手势事件。</string>
    <key>NSCameraUsageDescription</key><string>仅在手动开启的音视频测试中预览 TNT go 摄像头，不保存或上传画面。</string>
    <key>NSMicrophoneUsageDescription</key><string>仅在手动开启的音频测试中检测 TNT go 麦克风电平。软件音量使用自有虚拟声卡的输出环，不读取麦克风。不保存或上传录音。</string>
    <key>NSAppleEventsUsageDescription</key><string>键盘 Fn 快捷键与三指轻扫手势需要通过 System Events 发送 Spotlight、截图、调度中心和切换桌面的系统快捷键。</string>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist"
SIGN_IDENTITY='-'
if [[ -n "${TNTGO_SIGN_IDENTITY:-}" ]]; then
    SIGN_IDENTITY="$TNTGO_SIGN_IDENTITY"
elif LOCAL_HASH="$(security find-identity login.keychain-db 2>/dev/null | sed -n 's/^ *[0-9]) \([A-F0-9]\{40\}\) "TNT go Local Development".*/\1/p' | head -1)"; [[ -n "$LOCAL_HASH" ]]; then
    SIGN_IDENTITY="$LOCAL_HASH"
else
    SIGN_IDENTITY='-'
fi

# Sign the embedded plug-in before the app, so the app's seal covers a
# verified nested bundle.
codesign --force --sign "$SIGN_IDENTITY" --identifier dev.tntgo.mac.softwarevolume \
    "$APP/Contents/Resources/TNTGoSoftwareVolume.driver"

if [[ "${TNTGO_NATIVE_TOUCH:-0}" == "1" ]]; then
    # An automatically discovered local self-signed certificate is useful for
    # preserving main-app TCC grants, but DriverKit developer mode expects the
    # same Sign to Run Locally / ad-hoc form used by the validated Dext.
    DEXT_SIGN_IDENTITY="-"
    if [[ -n "${TNTGO_SIGN_IDENTITY:-}" ]]; then
        DEXT_SIGN_IDENTITY="$SIGN_IDENTITY"
    fi
    TNTGO_LOCAL_DEXT=1 TNTGO_SIGN_IDENTITY="$DEXT_SIGN_IDENTITY" \
        Experiments/DriverKitTouch/Scripts/build.sh "$CONFIGURATION"
    DEXT_ID="dev.tntgo.mac.touchdriver"
    DEXT_SOURCE="dist/DriverKitTouch/TNT Touch Validation.app/Contents/Library/SystemExtensions/$DEXT_ID.dext"
    mkdir -p "$APP/Contents/Library/SystemExtensions"
    ditto "$DEXT_SOURCE" "$APP/Contents/Library/SystemExtensions/$DEXT_ID.dext"
    codesign --force --sign "$SIGN_IDENTITY" --identifier dev.tntgo.mac \
        --entitlements Experiments/DriverKitTouch/Host/Host.entitlements "$APP"
else
    codesign --force --sign "$SIGN_IDENTITY" --identifier dev.tntgo.mac "$APP"
fi
codesign --verify --deep --strict "$APP"
printf '\nBuilt: %s\n' "${PWD}/$APP"
