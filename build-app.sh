#!/bin/sh
# Builds .build/Cleanshot Z.app. Set CLEANSHOTZ_UNIVERSAL=1 for an Apple silicon and Intel build, as releases use.
set -eu

cd "$(dirname "$0")"
if [ "${CLEANSHOTZ_UNIVERSAL:-0}" = 1 ]; then
    set -- --configuration release --arch arm64 --arch x86_64
else
    set -- --configuration release
fi
swift build "$@"
binary_dir=$(swift build "$@" --show-bin-path)
app=".build/Cleanshot Z.app"
iconset=".build/AppIcon.iconset"

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks" "$iconset"
install -m 644 Info.plist "$app/Contents/Info.plist"
install -m 755 "$binary_dir/CleanshotZ" "$app/Contents/MacOS/CleanshotZ"
# Sparkle keeps its own signature. ditto keeps the framework's symlinks.
ditto "$binary_dir/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
for size in 16 32 128 256 512; do
    retina=$((size * 2))
    sips -z "$size" "$size" assets/AppIcon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$retina" "$retina" assets/AppIcon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"

signing_dir="$HOME/Library/Application Support/Cleanshot Z/Signing"
keychain="$signing_dir/local.keychain-db"
if [ -f "$keychain" ]; then
    identity=$(security find-certificate -c "Cleanshot Z Local Code Signing" -Z "$keychain" |
        awk '/^SHA-1 hash: / {print $3; exit}')
    if [ -z "$identity" ]; then
        printf '%s\n' 'Cleanshot Z certificate is missing from the local signing keychain.' >&2
        exit 1
    fi
    bundle_id=$(plutil -extract CFBundleIdentifier raw -o - Info.plist)
    security unlock-keychain -p "$(cat "$signing_dir/passphrase")" "$keychain"
    trap 'security lock-keychain "$keychain" >/dev/null 2>&1 || true' EXIT
    codesign --force --sign "$identity" --keychain "$keychain" --timestamp=none \
        --requirements "=designated => identifier \"$bundle_id\" and certificate leaf = H\"$identity\"" "$app"
else
    if [ "${CLEANSHOTZ_REQUIRE_SIGNING:-0}" = 1 ]; then
        printf '%s\n' "No signing keychain at $keychain. See docs/releasing.md." >&2
        exit 1
    fi
    codesign --force --sign - "$app"
fi

codesign --verify --strict "$app"
printf '%s\n' "$PWD/$app"
