# caikaidev Homebrew Tap

[Adby](https://github.com/caikaidev/Adby) is an Android development workbench for macOS.

## Source preview

Quit any running copy of Adby. This formula builds the workbench branch with Xcode 26 or matching Command Line Tools and the macOS 26 SDK. Existing preferences and sessions are shared.

```bash
brew install --HEAD --formula caikaidev/tap/adby-dev
brew test --HEAD caikaidev/tap/adby-dev
open "$(brew --prefix caikaidev/tap/adby-dev)/libexec/Adby.app"
```

If Homebrew asks for trust, review [the formula](Formula/adby-dev.rb) and run `brew trust --formula caikaidev/tap/adby-dev`. Device access requires an Android SDK with adb or `brew install --cask android-platform-tools`.

## Stable app

The Apple Silicon cask is available **only when `Casks/adby.rb` exists on main**. Before the first stable release, use the source preview. Quit and uninstall the preview with `brew uninstall --formula caikaidev/tap/adby-dev` before switching.

```bash
brew install --cask caikaidev/tap/adby
brew upgrade --cask caikaidev/tap/adby
```

## Maintenance

[Sync Adby cask](https://github.com/caikaidev/homebrew-tap/actions/workflows/sync-adby.yml) checks the latest public stable release hourly. Drafts and prereleases are ignored. A new version needs a matching Apple Silicon ZIP and SHA-256 sidecar. The job checks GitHub asset digests, the checksum, the app identifier and the bundle version. It only writes `Casks/adby.rb` from this repository's template. An existing version cannot be replaced or downgraded.

Use **Run workflow** on main to check immediately. It defaults to a dry run. Uncheck `dry_run` to commit verified changes. If GitHub pauses scheduled workflows due to repository inactivity, re-enable the schedule in Actions. No cross-repository write token is required.

Run `python3 -m unittest discover -s scripts` for offline tests.
