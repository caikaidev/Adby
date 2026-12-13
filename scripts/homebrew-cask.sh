#!/bin/bash
# Print a cask for an existing, verified release ZIP. No publishing or network I/O.
set -euo pipefail

if [[ $# -ne 1 || ! -f "$1" ]]; then
    echo "Usage: $0 path/to/adby-X.Y.Z-macos-arm64.zip" >&2
    exit 2
fi
archive="$1"
if [[ ! "$(basename "$archive")" =~ ^adby-([0-9]+\.[0-9]+\.[0-9]+(-dev\.[1-9][0-9]*)?)-macos-arm64\.zip$ ]]; then
    echo "Expected adby-X.Y.Z-macos-arm64.zip" >&2
    exit 2
fi
version="${BASH_REMATCH[1]}"
token=adby
if [[ "$version" == *-dev.* ]]; then token=adby@dev; fi
unzip -tq "$archive" >/dev/null
unzip -Z1 "$archive" | grep -Fx 'Adby.app/Contents/MacOS/Adby' >/dev/null
checksum="$(shasum -a 256 < "$archive" | awk '{print $1}')"
[[ "$checksum" =~ ^[0-9a-f]{64}$ ]]

cat <<RUBY
cask "$token" do
  version "$version"
  sha256 "$checksum"

  url "https://github.com/caikaidev/Adby/releases/download/v#{version}/adby-#{version}-macos-arm64.zip"
  name "Adby"
  desc "Android development workbench with device mirroring, Logcat and agent sessions"
  homepage "https://github.com/caikaidev/Adby"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Adby.app"
  binary "#{appdir}/Adby.app/Contents/MacOS/Adby", target: "adby"

  caveats do
    <<~EOS
      For device access, use an existing Android SDK or install adb:
        brew install --cask android-platform-tools
    EOS
  end
end
RUBY
