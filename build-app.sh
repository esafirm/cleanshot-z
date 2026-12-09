#!/bin/sh
set -eu

cd "$(dirname "$0")"
swift build --configuration release
binary_dir=$(swift build --configuration release --show-bin-path)
app=".build/Cleanshot Z.app"

mkdir -p "$app/Contents/MacOS"
install -m 644 Info.plist "$app/Contents/Info.plist"
install -m 755 "$binary_dir/CleanshotZ" "$app/Contents/MacOS/CleanshotZ"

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
