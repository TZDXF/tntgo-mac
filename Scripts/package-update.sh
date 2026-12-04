#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."

app="dist/TNT Go.app"
plist="$app/Contents/Info.plist"
version="$(plutil -extract CFBundleShortVersionString raw "$plist")"
tag="v$version"
repo="https://github.com/TZDXF/tntgo-mac"
bins=(.build/artifacts/*/Sparkle/bin)
tools="$bins[1]"
sign_args=(--account dev.tntgo.mac)
if [[ -n "${SPARKLE_PRIVATE_KEY:-}" ]]; then
    sign_args=(--ed-key-file -)
else
    public_key="$("$tools/generate_keys" --account dev.tntgo.mac -p)"
    [[ "$public_key" == "$(plutil -extract SUPublicEDKey raw "$plist")" ]] || {
        print -u2 "钥匙串中的更新签名密钥与应用公钥不匹配。"
        exit 1
    }
fi
codesign --verify --deep --strict "$app"
stage="$(mktemp -d)"
trap 'rm -r "$stage"' EXIT
archive="TNTGo-$version.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/$archive"
"$tools/generate_appcast" "${sign_args[@]}" --maximum-deltas 0 \
    --download-url-prefix "$repo/releases/download/$tag/" \
    --link "$repo/releases/tag/$tag" "$stage" <<< "${SPARKLE_PRIVATE_KEY:-}"
xmllint --xpath '//enclosure/@*[local-name()="edSignature"]' "$stage/appcast.xml" >/dev/null
out="dist/releases/$tag"
mkdir -p "$out"
mv "$stage/$archive" "$stage/appcast.xml" "$out/"
print "GitHub Release $tag: $out/$archive, $out/appcast.xml"
