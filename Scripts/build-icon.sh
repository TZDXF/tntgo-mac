#!/bin/zsh
set -euo pipefail

cd "${0:A:h}/.."

SOURCE="Resources/Icon/AppIcon.png"
ICONSET="Resources/Icon/AppIcon.iconset"
OUTPUT="Resources/Icon/AppIcon.icns"

if [[ ! -f "$SOURCE" ]]; then
    print -u2 "Missing $SOURCE; render AppIcon.svg at 1024 × 1024 first."
    exit 1
fi

rm -rf "$ICONSET"
mkdir -p "$ICONSET"
trap 'rm -rf "$ICONSET"' EXIT

for size in 16 32 128 256 512; do
    retina=$((size * 2))
    sips -z "$size" "$size" "$SOURCE" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z "$retina" "$retina" "$SOURCE" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done

iconutil -c icns "$ICONSET" -o "$OUTPUT"
printf 'Built: %s\n' "${PWD}/$OUTPUT"
