#!/bin/zsh
# Build the installer disk image: app, Applications shortcut, background artwork
# and a Finder window laid out by Scripts/make-dmg-background.swift.
#
# Usage: Scripts/make-dmg.sh [app] [output.dmg]
#
# The image produced here is unsigned for developer releases. If a Developer ID
# workflow is restored, Scripts/notarize-release.sh can sign and notarize it.
# Set TNTGO_SKIP_DMG_LAYOUT=1 to produce a plain image without the Finder window
# layout (for headless machines without a logged-in GUI session).
set -euo pipefail
cd "${0:A:h}/.."

app="${1:-dist/TNT Go.app}"
[[ -d "$app" ]] || { print -u2 "App not found: $app"; exit 2 }

version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
output="${2:-dist/releases/v$version/TNTGo-$version.dmg}"
volname="TNT Go $version"
app_name="${app:t}"

# Window geometry. WINDOW_WIDTH/HEIGHT describe the Finder content area and
# must match the canvas in make-dmg-background.swift. TITLE_BAR_HEIGHT is the
# part of the window bounds that the title bar takes away from the content
# area, so the artwork is neither stretched nor cropped.
WINDOW_WIDTH=660
WINDOW_HEIGHT=400
TITLE_BAR_HEIGHT=28
APP_ICON_POSITION='{170, 185}'
APPLICATIONS_ICON_POSITION='{490, 185}'
ICON_SIZE=104

tmp="$(mktemp -d)"
trap 'rm -r "$tmp"' EXIT
stage="$tmp/stage"
mkdir "$stage" "$stage/.background"
ditto "$app" "$stage/$app_name"
ln -s /Applications "$stage/Applications"
swift Scripts/make-dmg-background.swift "$stage/.background/background.png" 1
swift Scripts/make-dmg-background.swift "$stage/.background/background@2x.png" 2

size_mb=$(( $(du -sm "$stage" | cut -f1) + 24 ))
rw="$tmp/rw.dmg"
hdiutil create -quiet -srcfolder "$stage" -volname "$volname" -fs HFS+ \
    -format UDRW -size "${size_mb}m" "$rw"

mount_point="/Volumes/$volname"
if ! hdiutil attach -quiet "$rw" -mountpoint "$mount_point" -nobrowse; then
    print -u2 "Unable to mount $rw"
    exit 1
fi
detach() { hdiutil detach -quiet "$mount_point" 2>/dev/null || hdiutil detach -force -quiet "$mount_point"; }
trap 'detach; rm -r "$tmp"' EXIT

# Give the mounted volume itself the app icon.
cp "Resources/Icon/AppIcon.icns" "$mount_point/.VolumeIcon.icns"
SetFile -a C "$mount_point"

if [[ "${TNTGO_SKIP_DMG_LAYOUT:-}" == 1 ]]; then
    print "Skipping Finder layout (TNTGO_SKIP_DMG_LAYOUT=1)"
else
    script="$tmp/layout.applescript"
    cat > "$script" <<APPLESCRIPT
tell application "Finder"
    tell disk "$volname"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 200, $((200 + WINDOW_WIDTH)), $((200 + WINDOW_HEIGHT + TITLE_BAR_HEIGHT))}
        set theViewOptions to the icon view options of container window
        set arrangement of theViewOptions to not arranged
        set icon size of theViewOptions to $ICON_SIZE
        set shows item info of theViewOptions to false
        set background picture of theViewOptions to file ".background:background.png"
        set position of item "$app_name" of container window to $APP_ICON_POSITION
        set position of item "Applications" of container window to $APPLICATIONS_ICON_POSITION
        update without registering applications
        delay 2
        close
    end tell
end tell
APPLESCRIPT
    if ! osascript "$script"; then
        print -u2 "Finder layout failed. Grant the terminal Automation access to Finder,"
        print -u2 "or rerun with TNTGO_SKIP_DMG_LAYOUT=1 for an unstyled image."
        exit 1
    fi
fi

hdiutil detach -quiet "$mount_point"
trap 'rm -r "$tmp"' EXIT
mkdir -p "${output:h}"
hdiutil convert -quiet "$rw" -format UDZO -imagekey zlib-level=9 -o "$tmp/final.dmg"
mv "$tmp/final.dmg" "$output"
print "Disk image: $output"
