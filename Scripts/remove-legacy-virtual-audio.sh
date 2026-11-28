#!/bin/zsh
set -euo pipefail

DRIVER="/Library/Audio/Plug-Ins/HAL/TNTGoVirtualAudio.driver"
if [[ ! -e "$DRIVER" ]]; then
    print "Legacy virtual audio driver is not installed."
    exit 0
fi

osascript <<APPLESCRIPT
do shell script "/bin/rm -rf '${DRIVER}' && /usr/bin/killall coreaudiod" with administrator privileges
APPLESCRIPT

print "Removed: $DRIVER"
