#!/bin/zsh
set -euo pipefail

cd "${0:A:h}/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

DRIVER="dist/TNTGoVirtualAudio.driver"
mkdir -p "$DRIVER/Contents/MacOS" "$DRIVER/Contents/Resources"
xcrun clang \
    -bundle -fPIC -O2 -mmacosx-version-min=13.0 \
    -arch arm64 -arch x86_64 \
    -DDEBUG=0 -Wno-format-extra-args -include Audio/TNTGoVirtualAudio/Config.h \
    Audio/TNTGoVirtualAudio/BlackHole.c \
    -framework CoreAudio -framework CoreFoundation -framework Accelerate \
    -o "$DRIVER/Contents/MacOS/TNTGoVirtualAudio"
cp Audio/TNTGoVirtualAudio/Info.plist "$DRIVER/Contents/Info.plist"
cp Audio/TNTGoVirtualAudio/LICENSE "$DRIVER/Contents/Resources/BlackHole-LICENSE"
plutil -lint "$DRIVER/Contents/Info.plist"
printf 'Built: %s\n' "${PWD}/$DRIVER"
