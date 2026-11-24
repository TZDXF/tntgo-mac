#!/bin/zsh
set -euo pipefail

print '=== Displays and touch capabilities ==='
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
    xcrun swift "${0:A:h}/display-uuid.swift"

print '\n=== Installed system extensions ==='
systemextensionsctl list || true

print '\n=== TNT go HID event service properties ==='
python3 "${0:A:h}/inspect-registry.py"

print '\n=== Relevant recent WindowServer and driver logs ==='
/usr/bin/log show --last 24h --style compact --predicate \
    '(process == "WindowServer" AND composedMessage CONTAINS[c] "digitizer") OR composedMessage CONTAINS[c] "TNTGoTouch"' 2>/dev/null | \
    rg 'digitizer attached|handle_digitizer_added|ignoring digitizer event|TNTGoTouch:' | tail -80 || true
