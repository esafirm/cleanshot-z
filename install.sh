#!/bin/sh
# Builds the app from this checkout and installs it on this Mac, replacing the installed copy, then opens it.
# Set CLEANSHOTZ_INSTALL_DIR to install somewhere other than /Applications.
set -eu

cd "$(dirname "$0")"
./build-app.sh
app=".build/Cleanshot Z.app"
dir="${CLEANSHOTZ_INSTALL_DIR:-/Applications}"
target="$dir/Cleanshot Z.app"
bundle_id=$(plutil -extract CFBundleIdentifier raw -o - Info.plist)
binary="$target/Contents/MacOS/CleanshotZ"

# Quit the installed copy so its files can be replaced. Quitting also ends its crash watcher.
if pgrep -f "^$binary" >/dev/null; then
    osascript -e "quit app id \"$bundle_id\"" >/dev/null
    tries=0
    while pgrep -f "^$binary" >/dev/null; do
        tries=$((tries + 1))
        if [ "$tries" -gt 50 ]; then
            printf '%s\n' "Cleanshot Z didn't quit. Quit it from the menu bar and run this again." >&2
            exit 1
        fi
        sleep 0.2
    done
fi

# ditto copies into the installed bundle and keeps Sparkle's symlinks. A Homebrew install stays listed
# as its cask version until the next brew upgrade or reinstall.
mkdir -p "$dir"
ditto "$app" "$target"
codesign --verify --strict "$target"
cmp -s "$app/Contents/MacOS/CleanshotZ" "$binary" || { printf '%s\n' "The installed app doesn't match the build." >&2; exit 1; }
open "$target"
printf 'Installed %s\n' "$target"
