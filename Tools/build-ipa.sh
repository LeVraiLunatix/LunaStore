#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bundle="${1:-app.lunastore.lunastore}"
if ! [[ "$bundle" =~ ^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+\.lunastore$ ]]; then
    echo "Expected a reverse-DNS namespace followed by .lunastore" >&2
    exit 2
fi
root="$PWD/build"
mkdir -p "$root"
stage="$(mktemp -d "$root/export.XXXXXXXX")"
mkdir -p "$stage/Payload"
xcodebuild -project LunaStore.xcodeproj -scheme LunaStore -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$root/Derived" \
    PRODUCT_BUNDLE_IDENTIFIER="$bundle" CODE_SIGNING_ALLOWED=NO build
ditto "$root/Derived/Build/Products/Release-iphoneos/LunaStore.app" "$stage/Payload/LunaStore.app"
(cd "$stage" && /usr/bin/zip -qr LunaStore.ipa Payload)
cp "$stage/LunaStore.ipa" "$root/LunaStore.ipa"
shasum -a 256 "$root/LunaStore.ipa"
