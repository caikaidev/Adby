#!/bin/bash
# Local, ad-hoc signed package. No Apple account or Android tools required.
set -euo pipefail
cd "$(dirname "$0")"

if [[ "${1:-}" == "--help" ]]; then
    printf 'Usage: ./package.sh [version] [output-directory]\nDefaults: version from VERSION, output ./dist. Builds the current Mac architecture.\nExisting output files are never overwritten.\n'
    exit 0
fi
[[ $# -le 2 ]] || { echo "Too many arguments; use --help." >&2; exit 1; }
VERSION="${1:-$(cat VERSION)}"
[[ "$VERSION" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-dev\.[1-9][0-9]*)?$ ]] || {
    echo "Version must be X.Y.Z or X.Y.Z-dev.N." >&2
    exit 1
}
SHORT_VERSION="${VERSION%%-*}"
BUILD_VERSION="$SHORT_VERSION"
if [[ "$VERSION" == *-dev.* ]]; then
    sequence="${VERSION##*.}"
    [[ "$sequence" -le 255 ]] || { echo "Development build number must be 1–255." >&2; exit 1; }
    BUILD_VERSION="${SHORT_VERSION}d$sequence"
fi
[[ "$(uname -s)" == Darwin ]] || { echo "macOS is required." >&2; exit 1; }
OUTPUT="${2:-$PWD/dist}"
mkdir -p "$OUTPUT"
OUTPUT="$(cd "$OUTPUT" && pwd)"
NAME=Adby
APP="$OUTPUT/$NAME.app"
ZIP="$OUTPUT/adby-$VERSION-macos-$(uname -m).zip"
for path in "$APP" "$ZIP"; do
    [[ ! -e "$path" && ! -L "$path" ]] || { echo "Output exists: $path. Choose a new output directory." >&2; exit 1; }
done
ICON="Assets/AppIcon.icns"
[[ -f "$ICON" ]] || { echo "Missing $ICON. Generate it with: python3 Assets/make_icon.py" >&2; exit 1; }

SWIFT_ARGS=(-c release)
if [[ -n "${HOMEBREW_FORMULA_PREFIX:-}" ]]; then
    # Match Homebrew's std_swift_args on macOS. The formula build is already sandboxed.
    SWIFT_ARGS+=(--disable-sandbox --disable-automatic-resolution)
fi
swift build "${SWIFT_ARGS[@]}" --product "$NAME"
BIN="$(swift build "${SWIFT_ARGS[@]}" --show-bin-path)"
STAGING="$(mktemp -d "$OUTPUT/.package.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
BUNDLE="$STAGING/$NAME.app"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
cp "$BIN/$NAME" "$BUNDLE/Contents/MacOS/$NAME"
cp "$ICON" "$BUNDLE/Contents/Resources/AppIcon.icns"

# Localization checks Contents/Resources before SwiftPM's development fallback.
shopt -s nullglob
# Only this package's resources; the build directory can contain stale bundles.
RESOURCES=("$BIN/${NAME}_"*.bundle)
[[ ${#RESOURCES[@]} -gt 0 ]] || { echo "Missing SwiftPM resource bundles." >&2; exit 1; }
for resource in "${RESOURCES[@]}"; do
    name="$(basename "$resource")"
    /usr/bin/ditto "$resource" "$BUNDLE/Contents/Resources/$name"
done

# The app launches the ACP agent directly; the transport seam inside
# AdbyAgentKit stays open for future transports.

cat > "$BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>$NAME</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIdentifier</key><string>local.adby</string>
<key>CFBundleName</key><string>$NAME</string>
<key>CFBundleDisplayName</key><string>Adby</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$SHORT_VERSION</string>
<key>CFBundleVersion</key><string>$BUILD_VERSION</string>
<key>AdbyReleaseVersion</key><string>$VERSION</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
/usr/bin/plutil -lint "$BUNDLE/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$BUNDLE"
/usr/bin/codesign --verify --deep --strict "$BUNDLE"
/usr/bin/ditto -c -k --keepParent "$BUNDLE" "$STAGING/app.zip"
mv "$BUNDLE" "$APP"
mv "$STAGING/app.zip" "$ZIP"
printf '\nApp: %s\nZIP: %s\nLocal ad-hoc signature only; not notarized. adb is a runtime dependency; scrcpy-server 4.1 is bundled.\n' "$APP" "$ZIP"
