#!/bin/bash
# Bootstrap the verified Adby preview from a Mac with the owner's GitHub CLI.
set -euo pipefail
publish=false
case "${1:-}" in
    "") ;;
    --publish) publish=true ;;
    *) echo 'Usage: bash verify-publish-tap.sh [--publish]' >&2; exit 2 ;;
esac
[[ $# -le 1 ]] || { echo 'Too many arguments' >&2; exit 2; }
[[ "$(uname -s)" == Darwin ]] || { echo 'macOS is required.' >&2; exit 1; }
case "$(uname -m)" in
    x86_64|arm64) ;;
    *) echo "Unknown Mac architecture: $(uname -m)" >&2; exit 1 ;;
esac
for tool in git swift xcrun; do
    command -v "$tool" >/dev/null || { echo "Missing $tool" >&2; exit 1; }
done
sdk="$(xcrun --sdk macosx --show-sdk-version)"
swift_version="$(swift --version | head -n 1)"
echo "Mac $(uname -m) · macOS SDK $sdk · $swift_version"
if [[ "${sdk%%.*}" -lt 26 ]]; then
    echo "This build needs macOS SDK 26 or newer. Check xcode-select -p and the active Xcode or Command Line Tools." >&2
    exit 1
fi
if [[ "$swift_version" =~ Swift[[:space:]]version[[:space:]]([0-9]+)\.([0-9]+) ]]; then
    if (( BASH_REMATCH[1] < 6 || (BASH_REMATCH[1] == 6 && BASH_REMATCH[2] < 2) )); then
        echo "SwiftTerm requires Swift 6.2 or newer. Check the active developer tools." >&2
        exit 1
    fi
fi
app=caikaidev/Adby
tap=caikaidev/homebrew-tap
app_sha=0eacca78e603f72610c78a746ad415f40a19c5f2
tap_sha=690edbabd1bf65fd33472f518cc82ed1f7cb5451
package_run=49125943263
package_sha=8800bd5a165bee3820759eeadb41a40977359d6a
validation_run=49124646723
validation_sha=27b3ce57550c0c33920f3757a4e7c91e727a25b2
version=0.0.1-dev.2
tag="v$version"
check_run() {
    local result
    result="$(gh api "repos/$app/actions/runs/$1" --jq '[.head_sha,.conclusion] | join(" ")')"
    [[ "$result" == "$2 success" ]] || { echo "Verification incomplete for $1: $result" >&2; exit 1; }
}
check_ci() {
    check_run "$validation_run" "$validation_sha"
    check_run "$package_run" "$package_sha"
}
if "$publish"; then
    export GH_HOST=github.com
    for tool in gh python3; do
        command -v "$tool" >/dev/null || { echo "Missing $tool" >&2; exit 1; }
    done
    [[ "$(gh api user --jq .login)" == caikaidev ]] || { echo 'Expected caikaidev on github.com.' >&2; exit 1; }
    check_ci
    if gh repo view "$tap" --json name >/dev/null 2>&1; then
        echo "$tap already exists. Nothing changed." >&2
        exit 1
    fi
fi
work="$(mktemp -d "${TMPDIR:-/tmp}/adby-validation.XXXXXXXX")"
echo "Verification directory: $work"
cd "$work"
git clone --single-branch --branch codex/adby-2-workbench "https://github.com/$app.git" app
[[ "$(git -C app rev-parse HEAD)" == "$app_sha" ]]
[[ "$(cat app/VERSION)" == "$version" ]]
(
  cd app
  ./package.sh
  ./scripts/verify-package.sh "$version"
  git diff --exit-code
)
echo "Verified application: $work/app/dist/Adby.app"
if ! "$publish"; then
    echo "Local verification only. Run: open \"$work/app/dist/Adby.app\""
    exit 0
fi
git clone --single-branch --branch codex/homebrew-tap "https://github.com/$app.git" tap
[[ "$(git -C tap rev-parse HEAD)" == "$tap_sha" ]]
(
  cd tap
  python3 -m unittest discover -s scripts
  python3 scripts/sync_adby.py
  test -z "$(git status --porcelain)"
  git branch -m main
)
check_ci
existing_tag="$(git -C app ls-remote origin "refs/tags/$tag")"
[[ -z "$existing_tag" ]] || { echo "$tag already exists." >&2; exit 1; }
echo "Checks passed. Creating public $tap and publishing $tag as a prerelease."
gh repo create "$tap" --public --description 'Homebrew tap for caikaidev apps and tools'
git -C app -c credential.helper= -c credential.helper="!gh auth git-credential" push origin "$app_sha:refs/tags/$tag"
echo "Waiting for https://github.com/$app/releases/tag/$tag"
for attempt in {1..65}; do
    if gh release view "$tag" --repo "$app" --json isDraft,isPrerelease --jq '(.isDraft == false) and .isPrerelease' 2>/dev/null | grep -qx true; then
        break
    fi
    sleep 30
done
gh release view "$tag" --repo "$app" --json isDraft,isPrerelease --jq '(.isDraft == false) and .isPrerelease' | grep -qx true
cd tap
python3 scripts/sync_adby.py
grep -Fx "  version \"$version\"" Casks/adby@dev.rb
git add -- Casks/adby@dev.rb
git diff --cached --check
git -c user.name=caikaidev -c user.email=caikaidev@users.noreply.github.com commit -m "Publish verified Adby $tag cask"
git remote add published "https://github.com/$tap.git"
git -c credential.helper= -c credential.helper="!gh auth git-credential" push published HEAD:main
[[ "$(gh api "repos/$tap/commits/main" --jq .sha)" == "$(git rev-parse HEAD)" ]]
echo "Published https://github.com/$tap"
