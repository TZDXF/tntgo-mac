#!/bin/zsh
set -euo pipefail

# Removes the retired BlackHole-based virtual audio driver from an earlier
# installation. The current driver (TNTGoSoftwareVolume.driver) is a different
# bundle with a different UID and is left alone; use the app or
# Scripts/build-virtual-audio.sh plus an administrator-authorized install to
# manage that one.
#
# The previous device exposed an input stream, so leaving it installed could
# keep offering a virtual microphone. Removal needs administrator authorization.

LEGACY_DRIVER="/Library/Audio/Plug-Ins/HAL/TNTGoVirtualAudio.driver"
if [[ ! -e "$LEGACY_DRIVER" ]]; then
    print "Legacy virtual audio driver is not installed."
    exit 0
fi

osascript <<APPLESCRIPT
do shell script "/bin/rm -rf '${LEGACY_DRIVER}' && /usr/bin/killall coreaudiod" with administrator privileges
APPLESCRIPT

print "Removed: $LEGACY_DRIVER"
print "The physical TNT go USB speaker and microphone are used again after coreaudiod restarts."
