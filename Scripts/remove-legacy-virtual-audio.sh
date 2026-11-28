#!/bin/zsh
set -euo pipefail

# Removes retired in-house drivers and the replaced stock BlackHole bundle.
# The current source-built TNTGo.driver is deliberately left untouched.
DRIVERS=(
  /Library/Audio/Plug-Ins/HAL/TNTGoVirtualAudio.driver
  /Library/Audio/Plug-Ins/HAL/TNTGoSoftwareVolume.driver
  /Library/Audio/Plug-Ins/HAL/BlackHole2ch.driver
)
EXISTING=()
for driver in "${DRIVERS[@]}"; do
    [[ -e "$driver" ]] && EXISTING+=("$driver")
done
if (( ${#EXISTING[@]} == 0 )); then
    print "No legacy TNT go virtual audio driver is installed."
    exit 0
fi

REMOVE_COMMAND=""
for driver in "${EXISTING[@]}"; do
    REMOVE_COMMAND+="/bin/rm -rf '$driver' && "
done
REMOVE_COMMAND+="/usr/bin/killall coreaudiod"

osascript <<APPLESCRIPT
do shell script "$REMOVE_COMMAND" with administrator privileges
APPLESCRIPT

print "Removed retired audio drivers; the current TNTGo.driver was left untouched."
