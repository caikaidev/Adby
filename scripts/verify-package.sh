#!/bin/bash
# Verify the actual ZIP that will be handed to testers or uploaded to a draft.
set -euo pipefail
version="${1:?Expected version}"
[[ "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-dev\.[1-9][0-9]*)?$ ]]
arch="${2:-$(uname -m)}"
case "$arch" in
    arm64|x86_64) required=("$arch") ;;
    universal) required=(arm64 x86_64) ;;
    *) echo "Unsupported package architecture: $arch" >&2; exit 2 ;;
esac
archive="adby-$version-macos-$arch.zip"
check="$(mktemp -d)"
trap 'rm -rf "$check"' EXIT
ditto -x -k "dist/$archive" "$check"
app="$check/Adby.app"
codesign --verify --deep --strict "$app"
lipo "$app/Contents/MacOS/Adby" -verify_arch "${required[@]}"
[[ "$(plutil -extract AdbyReleaseVersion raw "$app/Contents/Info.plist")" == "$version" ]]
"$app/Contents/MacOS/Adby" --version | grep -F 'adby drive protocol'
server="$(find "$app/Contents/Resources" -path '*/scrcpy/scrcpy-server' -type f -print)"
cmp "$server" Sources/Adby/Resources/scrcpy/scrcpy-server
(cd dist && shasum -a 256 "$archive" > "$archive.sha256" && shasum -a 256 -c "$archive.sha256")
