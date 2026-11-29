#!/bin/zsh
set -euo pipefail

cd "${0:A:h}/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

DRIVER="dist/TNTGo.driver"
rm -rf "$DRIVER"
mkdir -p "$DRIVER/Contents/MacOS" "$DRIVER/Contents/Resources"

# The linker's Mach-O UUID changes on every build, so executable bytes cannot
# tell the app whether a semantically older driver is installed. Hash every
# compiled input and this build script instead; the value is deterministic when
# the driver has not changed and is written into the bundled Info.plist below.
DRIVER_SOURCE_HASH="$(shasum -a 256     Audio/TNTGoBlackHole/BlackHole.c     Audio/TNTGoBlackHole/Config.h     Audio/TNTGoBlackHole/Info.plist     Sources/TNTGoRingC/TNTGoRingC.c     Sources/TNTGoRingC/include/TNTGoRingC.h     Sources/TNTGoRingC/TNTGoRingLayout.h     Scripts/build-blackhole.sh     | shasum -a 256 | awk '{print $1}')"

# BlackHole v0.7.1, built from the included GPLv3 source with product-specific
# compile-time names. Do not run codesign here: the linker's arm64 signature is
# accepted by the Core Audio host, while replacing it also replaces the flags.
xcrun clang \
    -bundle -fPIC -O2 -Wall -Wno-format-extra-args \
    -mmacosx-version-min=27.0 \
    -arch arm64 -arch x86_64 \
    -DDEBUG=0 -include Audio/TNTGoBlackHole/Config.h \
    -ISources/TNTGoRingC/include \
    Audio/TNTGoBlackHole/BlackHole.c \
    Sources/TNTGoRingC/TNTGoRingC.c \
    -framework CoreAudio -framework CoreFoundation -framework Accelerate \
    -o "$DRIVER/Contents/MacOS/TNTGo"

cp Audio/TNTGoBlackHole/Info.plist "$DRIVER/Contents/Info.plist"
cp Audio/TNTGoBlackHole/LICENSE "$DRIVER/Contents/Resources/LICENSE"
/usr/libexec/PlistBuddy -c "Add :TNTGoSourceHash string $DRIVER_SOURCE_HASH" \
    "$DRIVER/Contents/Info.plist"
plutil -lint "$DRIVER/Contents/Info.plist"

printf 'Built: %s\n' "${PWD}/$DRIVER"
