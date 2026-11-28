#!/bin/zsh
set -euo pipefail

# End-to-end check of the software-volume route against real hardware: a stand-in
# producer fills the shared ring the way the HAL plug-in's WriteMix stage does,
# and the app's HAL output unit plays it to the physical TNT go USB speaker.
#
# Unlike Scripts/test-virtual-audio.sh this one needs the TNT go connected and
# audible for a couple of seconds (it plays a quiet 440 Hz tone). It needs no
# administrator authorization and does not install anything: it exercises the
# app-side half of the route only. Whether an *installed* driver is accepted by
# coreaudiod still requires the authorized install.
cd "${0:A:h}/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

mkdir -p dist/tests
xcrun clang \
    -O1 -g -Wall \
    -mmacosx-version-min=13.0 \
    -arch "$(uname -m)" \
    -ISources/TNTGoRingC/include \
    Audio/TNTGoSoftwareVolume/Tests/RouteHarness.c \
    Sources/TNTGoRingC/TNTGoRingC.c \
    Sources/TNTGoRingC/TNTGoAudioOutput.c \
    -framework CoreAudio -framework CoreFoundation \
    -framework AudioToolbox -framework AudioUnit \
    -o dist/tests/route-harness

exit_code=0
# A quoted "${1-}" still expands to a zero-length argument in zsh, which the
# harness would treat as a prefix matching any output device. Invoke it with no
# argument at all when the user gave none, so the built-in TNT go prefix applies.
if (( $# > 0 )); then
    dist/tests/route-harness "$1" || exit_code=$?
else
    dist/tests/route-harness || exit_code=$?
fi

if [[ $exit_code -eq 77 ]]; then
    print "SKIP TNT go USB speaker not connected"
    exit 0
fi
exit $exit_code
