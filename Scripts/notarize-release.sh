#!/bin/zsh
# Run after build-app.sh, before package-update.sh.
set -euo pipefail
cd "${0:A:h}/.."
: "${TNTGO_SIGN_IDENTITY:?Specify the Developer ID Application identity}"
: "${TNTGO_APP_PROFILE:?Specify the host Developer ID provisioning profile path}"
: "${TNTGO_DEXT_PROFILE:?Specify the DriverKit Developer ID provisioning profile path}"
[[ "$TNTGO_SIGN_IDENTITY" == 'Developer ID Application: '* ]] || exit 2
app="dist/TNT Go.app"
dext="$app/Contents/Library/SystemExtensions/dev.tntgo.mac.touchdriver.dext"
tmp="$(mktemp -d)"
trap 'rm -r "$tmp"' EXIT
sign=(--force --options runtime --timestamp --sign "$TNTGO_SIGN_IDENTITY")
# Use the concrete identifiers authorized by each distribution profile.
sign_profiled_bundle() {
    local bundle="$1" profile="$2" template="$3" profile_dest="$4" identifier="$5"
    security cms -D -i "$profile" > "$tmp/profile.plist"
    local app_id team
    app_id="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.application-identifier' "$tmp/profile.plist")"
    team="$(/usr/libexec/PlistBuddy -c 'Print :TeamIdentifier:0' "$tmp/profile.plist")"
    [[ "$app_id" == *."$identifier" ]] || { print -u2 "Profile mismatch: $identifier"; return 1; }
    cp "$template" "$tmp/entitlements.plist"
    /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $app_id" "$tmp/entitlements.plist"
    /usr/libexec/PlistBuddy -c "Add :com.apple.developer.team-identifier string $team" "$tmp/entitlements.plist"
    cp "$profile" "$profile_dest"
    codesign "${sign[@]}" --identifier "$identifier" --entitlements "$tmp/entitlements.plist" "$bundle"
}

codesign "${sign[@]}" "$app/Contents/Resources/TNTGo.driver"
sign_profiled_bundle "$dext" "$TNTGO_DEXT_PROFILE" Experiments/DriverKitTouch/Driver/TNTGoTouchDriver.entitlements "$dext/embedded.provisionprofile" dev.tntgo.mac.touchdriver
sign_profiled_bundle "$app" "$TNTGO_APP_PROFILE" Experiments/DriverKitTouch/Host/Host.entitlements "$app/Contents/embedded.provisionprofile" dev.tntgo.mac
codesign --verify --deep --strict "$app"
ditto -c -k --keepParent "$app" "$tmp/submission.zip"
auth=(--keychain-profile "${TNTGO_NOTARY_PROFILE:-tntgo-mac}")
result="$tmp/submission.json"
if ! xcrun notarytool submit "$tmp/submission.zip" "${auth[@]}" --wait --output-format json > "$result" ||
   [[ "$(plutil -extract status raw "$result")" != Accepted ]]; then
    if id="$(plutil -extract id raw "$result")"; then
        xcrun notarytool log "$id" "${auth[@]}"
    fi
    exit 1
fi
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose "$app"
