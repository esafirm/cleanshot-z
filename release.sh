#!/bin/sh
# Builds a release of Cleanshot Z. See docs/releasing.md.
#
#   ./release.sh 0.2.0            Build the DMG and appcast into .build/release/. Info.plist is left as it was.
#   ./release.sh 0.2.0 --publish  Also lint, commit the version, tag v0.2.0, push, create the GitHub release
#                                 and update the Homebrew cask.
set -eu

cd "$(dirname "$0")"
repo="esafirm/cleanshot-z"
version=${1:-}
publish=0
[ "${2:-}" = --publish ] && publish=1

die() { printf '%s\n' "$*" >&2; exit 1; }

case $version in
    [0-9]*.[0-9]*.[0-9]*) ;;
    *) die "Usage: ./release.sh <major.minor.patch> [--publish]" ;;
esac
signing_dir="$HOME/Library/Application Support/Cleanshot Z/Signing"
update_key="$signing_dir/sparkle_private_key"
[ -f "$update_key" ] || die "No Sparkle key at $update_key. See docs/releasing.md."
if [ "$publish" = 1 ]; then
    [ "$(git branch --show-current)" = main ] || die "Publish from main."
    git diff --quiet && git diff --cached --quiet || die "Commit or stash your changes first."
    git rev-parse -q --verify "refs/tags/v$version" >/dev/null && die "Tag v$version already exists."
    ./lint.sh || die "Fix the lint findings first. ./format.sh fixes most of them."
fi

out=".build/release"
mkdir -p "$out"
cp Info.plist "$out/Info.plist.before"
# A dry run puts Info.plist back, so only a published release changes the version in git.
[ "$publish" = 1 ] || trap 'cp "$out/Info.plist.before" Info.plist' EXIT

build=$(($(plutil -extract CFBundleVersion raw Info.plist) + 1))
plutil -replace CFBundleShortVersionString -string "$version" Info.plist
plutil -replace CFBundleVersion -string "$build" Info.plist

CLEANSHOTZ_UNIVERSAL=1 CLEANSHOTZ_REQUIRE_SIGNING=1 ./build-app.sh

dmg_name="Cleanshot-Z-$version.dmg"
dmg="$out/$dmg_name"
stage="$out/dmg-$version"
mkdir -p "$stage"
ditto ".build/Cleanshot Z.app" "$stage/Cleanshot Z.app"
[ -L "$stage/Applications" ] || ln -s /Applications "$stage/Applications"
hdiutil create -volname "Cleanshot Z" -srcfolder "$stage" -format UDZO -ov "$dmg" >/dev/null

signature=$(.build/artifacts/sparkle/Sparkle/bin/sign_update --ed-key-file "$update_key" "$dmg")
cat > "$out/appcast.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
    <channel>
        <title>Cleanshot Z</title>
        <item>
            <title>Version $version</title>
            <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
            <sparkle:version>$build</sparkle:version>
            <sparkle:shortVersionString>$version</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>$(plutil -extract LSMinimumSystemVersion raw Info.plist)</sparkle:minimumSystemVersion>
            <sparkle:fullReleaseNotesLink>https://github.com/$repo/releases/tag/v$version</sparkle:fullReleaseNotesLink>
            <enclosure url="https://github.com/$repo/releases/download/v$version/$dmg_name" type="application/octet-stream" $signature />
        </item>
    </channel>
</rss>
EOF

if [ "$publish" = 0 ]; then
    printf 'Built %s (build %s):\n  %s\n  %s\n' "$version" "$build" "$PWD/$dmg" "$PWD/$out/appcast.xml"
    exit 0
fi

git add Info.plist
git commit -m "Release - $version"
git tag -a "v$version" -m "Cleanshot Z $version"
git push origin main "v$version"
gh release create "v$version" "$dmg" "$out/appcast.xml" --repo "$repo" --title "Cleanshot Z $version" --generate-notes

# Point the Homebrew cask at the new DMG. Installed copies update through Sparkle, so this is for new installs.
tap=".build/homebrew-tap"
if [ -d "$tap/.git" ]; then
    git -C "$tap" pull --quiet --ff-only
else
    git clone --quiet "git@github.com:esafirm/homebrew-tap.git" "$tap"
fi
sha=$(shasum -a 256 "$dmg" | awk '{print $1}')
sed -i '' -e "s/^  version \".*\"$/  version \"$version\"/" -e "s/^  sha256 \".*\"$/  sha256 \"$sha\"/" "$tap/Casks/cleanshot-z.rb"
git -C "$tap" commit --quiet -am "Cleanshot Z - Update to $version"
git -C "$tap" push --quiet
printf 'Released %s and updated the Homebrew cask.\n' "$version"
