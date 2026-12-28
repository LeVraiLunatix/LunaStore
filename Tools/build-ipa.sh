#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bundle="${1:-app.lunastore.lunastore}"
if ! [[ "$bundle" =~ ^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+\.lunastore$ ]]; then
    echo "Expected a reverse-DNS namespace followed by .lunastore" >&2
    exit 2
fi
root="$PWD/build"
plutil -lint Resources/*.lproj/*.strings
rustup target add aarch64-apple-ios
export IPHONEOS_DEPLOYMENT_TARGET=26.0
cargo build --locked --release --lib --features mobile --manifest-path Companion/windows/Cargo.toml --target aarch64-apple-ios
library="$PWD/Companion/windows/target/aarch64-apple-ios/release/libluna_mobile.a"
test -s "$library"
mkdir -p "$root"
stage="$(mktemp -d "$root/export.XXXXXXXX")"
mkdir -p "$stage/Payload"
xcodebuild -project LunaStore.xcodeproj -scheme LunaStore -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$root/Derived" \
    PRODUCT_BUNDLE_IDENTIFIER="$bundle" CODE_SIGNING_ALLOWED=NO CURRENT_PROJECT_VERSION="${GITHUB_RUN_NUMBER:-1}" \
    SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) LUNA_MOBILE' \
    OTHER_LDFLAGS="\$(inherited) \"$library\" -framework SystemConfiguration -framework Security -framework CoreFoundation -framework Foundation -lc++ -lz -liconv" build
ditto "$root/Derived/Build/Products/Release-iphoneos/LunaStore.app" "$stage/Payload/LunaStore.app"
(cd "$stage" && /usr/bin/zip -qr LunaStore.ipa Payload)
cp "$stage/LunaStore.ipa" "$root/LunaStore.ipa"
python3 - "$root/LunaStore.ipa" <<'PY'
import plistlib, struct, sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as archive:
    root = "Payload/LunaStore.app/"
    executable = archive.read(root + "LunaStore")
    assert struct.unpack_from("<II", executable) == (0xfeedfacf, 0x0100000c)
    assert all(value in executable for value in (b"mac-ani.jkcoxson.com", b"LunaStore.Development", b"RemotePairing"))
    fr = plistlib.loads(archive.read(root + "fr.lproj/Localizable.strings"))
    assert fr["Home"] == "Accueil" and fr["Sign on iPhone"] == "Signer sur l’iPhone"
    assert root + "LunaSeed.ipa" not in archive.namelist()
PY
shasum -a 256 "$root/LunaStore.ipa"
