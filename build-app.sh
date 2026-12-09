#!/bin/sh
set -eu

cd "$(dirname "$0")"
swift build --configuration release
binary_dir=$(swift build --configuration release --show-bin-path)
app=".build/Cleanshot Z.app"
iconset=".build/AppIcon.iconset"

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$iconset"
install -m 644 Info.plist "$app/Contents/Info.plist"
install -m 755 "$binary_dir/CleanshotZ" "$app/Contents/MacOS/CleanshotZ"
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
    codesign --force --sign - "$app"
fi

codesign --verify --strict "$app"
printf '%s\n' "$PWD/$app"
