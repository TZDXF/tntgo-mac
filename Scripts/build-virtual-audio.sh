#!/bin/zsh
set -euo pipefail

cd "${0:A:h}/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

# Builds the self-hosted HAL driver that backs the TNT go software volume
# feature. The driver is written in this repository (Audio/TNTGoSoftwareVolume)
# together with the shared-memory ring it uses (Sources/TNTGoRingC); no third
# party driver source or binary is involved. See THIRD_PARTY_NOTICES.md.
DRIVER="dist/TNTGoSoftwareVolume.driver"
IDENTIFIER="dev.tntgo.mac.softwarevolume"

rm -rf "$DRIVER"
mkdir -p "$DRIVER/Contents/MacOS" "$DRIVER/Contents/Resources"

# Universal so the driver loads on both Apple silicon and Intel Macs.
xcrun clang \
    -bundle -fPIC -O2 -Wall \
    -mmacosx-version-min=13.0 \
    -arch arm64 -arch x86_64 \
    -ISources/TNTGoRingC/include \
    Audio/TNTGoSoftwareVolume/TNTGoSoftwareVolume.c \
    Sources/TNTGoRingC/TNTGoRingC.c \
    -framework CoreAudio -framework CoreFoundation \
    -o "$DRIVER/Contents/MacOS/TNTGoSoftwareVolume"

cp Audio/TNTGoSoftwareVolume/Info.plist "$DRIVER/Contents/Info.plist"
plutil -lint "$DRIVER/Contents/Info.plist"

# Ad-hoc signing keeps local builds usable; a distribution build should pass
# TNTGO_SIGN_IDENTITY (see Scripts/build-app.sh) so Gatekeeper accepts the
# bundle on another Mac.
SIGN_IDENTITY="${TNTGO_SIGN_IDENTITY:--}"
codesign --force --sign "$SIGN_IDENTITY" --identifier "$IDENTIFIER" "$DRIVER"
codesign --verify --strict "$DRIVER"

printf 'Built: %s\n' "${PWD}/$DRIVER"
