#!/bin/zsh
set -euo pipefail

# Verifies the self-hosted virtual audio driver without touching
# /Library/Audio/Plug-Ins/HAL and without administrator authorization: it builds
# the bundle, then loads it in-process through the same CFPlugIn entry point
# coreaudiod uses and drives the AudioServerPlugIn interface directly.
#
# This is the check that can run in CI and on a developer Mac; whether
# coreaudiod accepts a *installed* copy of the bundle can only be observed after
# an administrator-authorized install (see README).
cd "${0:A:h}/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

Scripts/build-virtual-audio.sh

mkdir -p dist/tests
xcrun clang \
    -O1 -g -Wall \
    -mmacosx-version-min=13.0 \
    -arch "$(uname -m)" \
    -ISources/TNTGoRingC/include \
    Audio/TNTGoSoftwareVolume/Tests/DriverInterfaceTest.c \
    Sources/TNTGoRingC/TNTGoRingC.c \
    -framework CoreAudio -framework CoreFoundation \
    -o dist/tests/driver-interface-test

dist/tests/driver-interface-test "dist/TNTGoSoftwareVolume.driver"
