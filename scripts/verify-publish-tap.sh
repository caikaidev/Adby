#!/bin/bash
# Bootstrap the verified Adby preview from a Mac with the owner's GitHub CLI.
set -euo pipefail
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || {
    echo 'Use an Apple Silicon Mac with Xcode 26 or matching command line tools.' >&2
    exit 1
}
for tool in git gh swift python3 xcrun; do
    command -v "$tool" >/dev/null || { echo "Missing $tool" >&2; exit 1; }
done
export GH_HOST=github.com
[[ "$(gh api user --jq .login)" == caikaidev ]] || { echo 'Expected caikaidev on github.com.' >&2; exit 1; }
app=caikaidev/Adby
tap=caikaidev/homebrew-tap
app_sha=cda1cf62a4a558f76e7d0cecac2a4314a29bb42f
tap_sha=efc540133dcb5cf5d43a72ab9efddb20070c5d48
validation_run=49124646723
validation_sha=27b3ce57550c0c33920f3757a4e7c91e727a25b2
version=0.0.1-dev.2
tag="v$version"
check_ci() {
    local result
    result="$(gh api "repos/$app/actions/runs/$validation_run" --jq '[.head_sha,.conclusion] | join(" ")')"
    [[ "$result" == "$validation_sha success" ]] || { echo "Verification incomplete: $result" >&2; exit 1; }
}
check_ci
if gh repo view "$tap" --json name >/dev/null 2>&1; then
    echo "$tap already exists. Nothing changed." >&2
    exit 1
fi
work="$(mktemp -d "${TMPDIR:-/tmp}/adby-validation.XXXXXXXX")"
echo "Verification directory: $work"
cd "$work"
git clone --single-branch --branch codex/adby-2-workbench "https://github.com/$app.git" app
git clone --single-branch --branch codex/homebrew-tap "https://github.com/$app.git" tap
[[ "$(git -C app rev-parse HEAD)" == "$app_sha" ]]
[[ "$(git -C tap rev-parse HEAD)" == "$tap_sha" ]]
[[ "$(cat app/VERSION)" == "$version" ]]
(
  cd app
  ./package.sh
  ./scripts/verify-package.sh "$version"
  git diff --exit-code
)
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
    sleep 20
done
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
