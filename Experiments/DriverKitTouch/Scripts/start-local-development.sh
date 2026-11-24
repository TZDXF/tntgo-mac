#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h}/.."

if csrutil status | grep -q 'status: enabled'; then
    print -u2 'SIP is still enabled. Disable it from macOS Recovery, reboot, and run this script again.'
    exit 2
fi

print 'Enabling System Extension Developer Mode (administrator approval required)...'
sudo /usr/bin/systemextensionsctl developer on

print '\nBuilding the Host and Dext with local development entitlements...'
TNTGO_LOCAL_DEXT=1 "$ROOT/Scripts/build.sh" debug

APP="$ROOT/../../dist/DriverKitTouch/TNT Touch Validation.app"
open -n "$APP"
print '\nHost opened. Use Install / Update Dext, approve the extension if prompted, then reconnect TNT go.'
