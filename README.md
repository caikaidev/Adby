# caikaidev Homebrew Tap

[Adby](https://github.com/caikaidev/Adby) is an Android development workbench for macOS.

## Download the app

Choose one channel. Quit Adby before changing channels and uninstall the old one first. All builds share preferences, sessions and the `adby` command. Prebuilt ZIPs require macOS 14 or newer. Starting with v0.0.1-dev.2 the app runs on both Intel and Apple Silicon. The earlier dev.1 ZIP requires Apple Silicon. The developer build is ad-hoc signed and not notarized.

```bash
brew install --cask caikaidev/tap/adby@dev
open -a Adby
```

To update, run `brew upgrade --cask caikaidev/tap/adby@dev`. If Homebrew asks for trust, review [the cask](Casks/adby@dev.rb) before running `brew trust --cask caikaidev/tap/adby@dev`.

The stable channel uses `brew install --cask caikaidev/tap/adby` once `Casks/adby.rb` exists on main.

## Source preview

Quit any running copy of Adby. This formula builds the workbench branch with Xcode 26 or matching Command Line Tools and the macOS 26 SDK. Existing preferences and sessions are shared.

```bash
brew install --HEAD --formula caikaidev/tap/adby-dev
brew test --HEAD caikaidev/tap/adby-dev
open "$(brew --prefix caikaidev/tap/adby-dev)/libexec/Adby.app"
```

If Homebrew asks for trust, review [the formula](Formula/adby-dev.rb) and run `brew trust --formula caikaidev/tap/adby-dev`. Device access requires an Android SDK with adb or `brew install --cask android-platform-tools`.

## Maintenance

[Sync Adby cask](https://github.com/caikaidev/homebrew-tap/actions/workflows/sync-adby.yml) checks public releases hourly. Published vX.Y.Z-dev.N prereleases update adby@dev. Published vX.Y.Z stable releases update adby. Drafts are ignored. A new version needs a matching universal macOS ZIP and SHA-256 sidecar. The job checks GitHub asset digests, the checksum, the app identifier and the bundle version. It only writes `Casks/adby.rb` and `Casks/adby@dev.rb` from this repository's template. An existing version cannot be replaced or downgraded.

Use **Run workflow** on main to check immediately. It defaults to a dry run. Uncheck `dry_run` to commit verified changes. If GitHub pauses scheduled workflows due to repository inactivity, re-enable the schedule in Actions. No cross-repository write token is required.

Run `python3 -m unittest discover -s scripts` for offline tests.
