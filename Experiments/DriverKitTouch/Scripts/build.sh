#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h}/.."
REPO="${ROOT}/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

ARCH="${ARCH:-$(uname -m)}"
CONFIGURATION="${1:-debug}"
DEXT_ID="dev.tntgo.mac.touchdriver"
APP_ID="dev.tntgo.mac.touchvalidation"
SDK=$(xcrun --sdk driverkit --show-sdk-path)
CLANG="$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang++"
IIG="$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain/usr/bin/iig"
BUILD="$ROOT/build/$CONFIGURATION"
DERIVED="$BUILD/DerivedSources"
DEXT="$REPO/dist/DriverKitTouch/TNT Touch Validation.app/Contents/Library/SystemExtensions/$DEXT_ID.dext"
APP="$REPO/dist/DriverKitTouch/TNT Touch Validation.app"

if [[ -z "${DISPLAY_UUID:-}" ]]; then
    # The touchscreen must be associated with the TNT go panel itself. It can be
    # either the main or a secondary display, so non-main is only a fallback.
    DISPLAY_UUID=$(xcrun swift "$ROOT/Scripts/display-uuid.swift" | tee /dev/stderr | awk -F '\t' '
        $5 == "RTK FHD" && !found { uuid=$2; found=1 }
        $4 == "0" && !fallback { fallback=$2 }
        END { if (found) print uuid; else if (fallback) print fallback; else exit 1 }
    ')
fi
if [[ ! "$DISPLAY_UUID" =~ '^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$' ]]; then
    print -u2 "Invalid or unavailable DISPLAY_UUID: $DISPLAY_UUID"
    exit 2
fi

mkdir -p "$DERIVED" "$BUILD/Objects" "$DEXT" "$APP/Contents/MacOS" "$APP/Contents/Resources"

"$IIG" \
    --def "$ROOT/Driver/TNTGoTouchDriver.iig" \
    --header "$DERIVED/TNTGoTouchDriver.h" \
    --impl "$DERIVED/TNTGoTouchDriver.iig.cpp" \
    --deployment-target 22.4 -- \
    -isysroot "$SDK" -x c++ -std=gnu++20 -D__IIG=1

"$IIG" \
    --def "$ROOT/Driver/TNTGoTouchDriverUserClient.iig" \
    --header "$DERIVED/TNTGoTouchDriverUserClient.h" \
    --impl "$DERIVED/TNTGoTouchDriverUserClient.iig.cpp" \
    --deployment-target 22.4 -- \
    -isysroot "$SDK" -x c++ -std=gnu++20 -D__IIG=1

COMMON_FLAGS=(
    -target "$ARCH-apple-driverkit22.4"
    -isysroot "$SDK"
    -std=gnu++20
    -fmodules -fno-cxx-modules -gmodules
    -fpascal-strings -fno-common -fvisibility-inlines-hidden
    -Werror=return-type -Wall -Wextra
    -I"$DERIVED"
    "-DTNTGO_DISPLAY_UUID=\"$DISPLAY_UUID\""
)
# Native direct touch is the normal driver mode. The filter-only build remains
# available as a compatibility fallback for the macOS Help Tag retention issue.
HOVER_FILTER_ONLY="${TNTGO_HOVER_FILTER_ONLY:-0}"
if [[ "$HOVER_FILTER_ONLY" == "1" ]]; then
    COMMON_FLAGS+=(-DTNTGO_HOVER_FILTER_ONLY=1)
fi
if [[ "$CONFIGURATION" == "release" ]]; then
    COMMON_FLAGS+=(-O2)
else
    COMMON_FLAGS+=(-O0 -g -DDEBUG=1)
fi

"$CLANG" "${COMMON_FLAGS[@]}" -c "$DERIVED/TNTGoTouchDriver.iig.cpp" -o "$BUILD/Objects/TNTGoTouchDriver.iig.o"
"$CLANG" "${COMMON_FLAGS[@]}" -c "$DERIVED/TNTGoTouchDriverUserClient.iig.cpp" -o "$BUILD/Objects/TNTGoTouchDriverUserClient.iig.o"
"$CLANG" "${COMMON_FLAGS[@]}" -c "$ROOT/Driver/TNTGoTouchDriver.cpp" -o "$BUILD/Objects/TNTGoTouchDriver.o"
"$CLANG" \
    -target "$ARCH-apple-driverkit22.4" -isysroot "$SDK" \
    -Xlinker -dead_strip -rdynamic \
    "$BUILD/Objects/TNTGoTouchDriver.iig.o" "$BUILD/Objects/TNTGoTouchDriver.o" \
    "$BUILD/Objects/TNTGoTouchDriverUserClient.iig.o" \
    -framework DriverKit -framework HIDDriverKit \
    -o "$DEXT/$DEXT_ID"

sed "s/__DISPLAY_UUID__/$DISPLAY_UUID/g" "$ROOT/Driver/Info.plist" > "$DEXT/Info.plist"
if [[ "$HOVER_FILTER_ONLY" == "1" ]]; then
    # A matching property is copied to the event service by Apple's superclass
    # before Start_Impl runs. Removing only the SetProperties call is therefore
    # insufficient: the generated personality must not contain displayUUID.
    plutil -remove \
        'IOKitPersonalities.TNT go 31CE:5101 Touch Screen.displayUUID' "$DEXT/Info.plist"
    plutil -remove \
        'IOKitPersonalities.TNT go 31CE:5101 Touch Screen.DisplayIntegrated' "$DEXT/Info.plist"
fi
cp "$ROOT/Host/Info.plist" "$APP/Contents/Info.plist"
plutil -lint "$DEXT/Info.plist" "$APP/Contents/Info.plist"

MACOS_SDK=$(xcrun --sdk macosx --show-sdk-path)
xcrun swiftc \
    -swift-version 5 -target "$ARCH-apple-macos27.0" -sdk "$MACOS_SDK" \
    "$ROOT/Host/main.swift" \
    -framework AppKit -framework CoreGraphics -framework Security -framework SystemExtensions \
    -o "$APP/Contents/MacOS/TNTTouchValidation"

SIGN_IDENTITY="${TNTGO_SIGN_IDENTITY:--}"
LOCAL_DEXT="${TNTGO_LOCAL_DEXT:-0}"
SIGN_OPTIONS=(--force --sign "$SIGN_IDENTITY")
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    SIGN_OPTIONS+=(--timestamp=none)
    if [[ "$LOCAL_DEXT" == "1" ]]; then
        print -u2 "WARNING: local Dext development build; requires SIP disabled and System Extension Developer Mode."
    else
        print -u2 "WARNING: ad-hoc signature is build validation only; macOS with SIP enabled will not activate this Dext."
    fi
fi
codesign "${SIGN_OPTIONS[@]}" --identifier "$DEXT_ID" \
    --entitlements "$ROOT/Driver/TNTGoTouchDriver.entitlements" "$DEXT"
if [[ "$SIGN_IDENTITY" == "-" && "$LOCAL_DEXT" != "1" ]]; then
    codesign "${SIGN_OPTIONS[@]}" --identifier "$APP_ID" "$APP"
else
    codesign "${SIGN_OPTIONS[@]}" --identifier "$APP_ID" \
        --entitlements "$ROOT/Host/Host.entitlements" "$APP"
fi
codesign --verify --strict "$DEXT"
codesign --verify --strict "$APP"

printf '\nBuilt: %s\n' "$APP"
if [[ "$HOVER_FILTER_ONLY" == "1" ]]; then
    printf 'Dext mode: hover-safe input filter (no displayUUID)\n'
else
    printf 'Dext mode: native direct touch\ndisplayUUID: %s\n' "$DISPLAY_UUID"
fi
printf 'Embedded extension: %s\n' "$DEXT"
