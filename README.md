# Adby

**[v0.0.1-dev.2](https://github.com/caikaidev/Adby/releases/tag/v0.0.1-dev.2) · Intel and Apple Silicon preview** · [Acceptance guide in Chinese](docs/workbench-acceptance.zh-CN.md). Press ⇧⌘P for actions, ⇧⌘N for a task, ⇧⌘A for the embedded agent, and ⌘D or ⇧⌘D to split the active pane.

Lightweight Android Debugging Companion for macOS

[English](README.md) | [简体中文](README.zh-CN.md)

A lightweight macOS app for manual Android verification and agent-driven development. One window holds the device picker, a live, controllable device mirror, an embedded terminal, Logcat, your project's build scripts and a page inspector, without opening Android Studio.

## Features

- **Image resource import:** drop an image, choose a module and drawable density directory, rename it, then confirm. Targets the module's `src/main/res`, preserves image bytes and prevents overwrites. [Details](docs/image-resources.md)

- **Changes and workspace layout:** switch between Terminal and Changes from the view bar. Changes is the side-by-side review: the terminal stays on the left and one scrolling column on the right lists every changed file with its diff, with per-file collapse, jump and full screen. Read-only unified diffs, source jumps, an on-demand commit form that stages only the checked files, and a separate confirmed Push. Unchecked staged files stay untouched. Push optionally skips the local pre-push hook for one attempt. Interactive local hooks show their review and Y/N prompt in a native panel, with output kept out of the terminal. Logcat and the mirror column keep their own docks; layout choices persist per project. [Details](docs/changes.md)

- **Devices:** event-driven tracking with `adb track-devices`; the device is bound per checkout (primary project or worktree), sticky, and never silently swapped for another one. [Details](docs/workspace.md#device-tracking)
- **Mirror:** a column on the right of the main window shows the device screen. Click, drag, scroll and type (including Chinese input methods) to control it. It uses the [scrcpy](https://github.com/Genymobile/scrcpy) 4.1 server, which is bundled with Adby, so you don't need to install scrcpy. [Details](docs/workspace.md#mirror)
- **Embedded terminal:** worktree-bound login shells with `ANDROID_SERIAL`, `ADBY_*` and branch variables set, for running coding agents against that worktree's device. Restart terminals and agents to adopt a different device binding. Switch checkouts from the toolbar worktree menu; session tabs appear only when more than one terminal exists. [Details](docs/workspace.md#embedded-terminal)
- **Command-line driving:** `adby open` binds a project, opens a tab, runs a command and lands on Terminal, Changes, Split, Logcat, Mirror or Inspect from any shell, with `--json`, stable exit codes and safe retries. No separate CLI to install: it is the app binary. [Details](docs/terminal-drive.md)
- **Logcat:** per-app, multi-process filtering, Android Studio compatible query syntax, saved Base Rules and freeze mode, with bounded memory on busy devices. [Details](docs/logcat.md)
- **Project actions:** toolbar buttons that run your own Build, Install or Restart scripts, with a live output drawer. [Details](docs/configuration.md)
- **Custom shortcuts:** use Adby → Keyboard Shortcuts… (⌘,) or the status-bar keyboard button to bind Build, Build & Install, custom project actions, screenshots, inspection, mirror column toggle, device refresh and script cancellation. Record Command + a letter/number with optional modifiers, clear bindings or restore defaults. Bindings persist by action ID across projects and only respond while Adby has focus. Screenshot defaults to ⇧⌘S and Source Search to ⌘O; other actions start unbound.
- **Quick screenshot:** ⇧⌘S opens an in-memory preview; copy the image or save a lossless PNG when needed. [Details](docs/workspace.md#quick-screenshot)
- **Source search:** ⌘O searches file names and content together across the project and extra source roots, with Git ignore rules and deduplicated results. Content search starts at 5 characters. Preview XML/Kotlin/Java in a read-only viewer with line numbers, copy, hit-line jumps and ⌘F. [Details](docs/sources.md)
- **Page inspector:** click **Inspect** and the mirror column switches to a lossless screenshot with a details sidebar. Click a control to see its size and position in dp/px, colors matched to your color resources, spacing to another control, image resources and evidence-labelled source candidates. [Details](docs/page-inspector.md)
- **Design review:** annotate screenshots and export a fix list (Markdown + JSON) that an AI agent can work through. [Details](docs/page-inspector.md#design-review-annotations)
- **Diagnostic logs:** local logs and script transcripts, exportable as a zip. Nothing is uploaded. [Details](docs/diagnostics.md)
- **Two languages:** the interface follows the macOS language order, with a manual switch (System Language / English / 简体中文) in the status bar and the app menu. [Details](docs/workspace.md#language)

## Requirements

- macOS 14 or newer (Apple Silicon or Intel)
- To build from source: Xcode 26+ (or matching Command Line Tools) with the macOS 26 SDK. The deployment target is macOS 14; the manifest's Swift tools version is not the app's SDK requirement.
- `adb` on `PATH` (the scrcpy server is bundled; no scrcpy install is needed)
- An Android device with USB debugging (or ADB over TCP/IP)
- Git (Apple Command Line Tools) for source-file discovery, including projects without a Git repository
- Optional: [Android CLI](https://developer.android.com/tools/agents/android-cli) for multi-window layout capture

```bash
brew install --cask android-platform-tools
```

## Homebrew preview

Quit any running copy of Adby first. This [formula](Formula/adby-dev.rb) builds the current workbench branch on your Mac using Xcode 26 or matching command line tools and the macOS 26 SDK. The app and existing installations share preferences and sessions.

```bash
brew tap caikaidev/adby https://github.com/caikaidev/Adby.git
git -C "$(brew --repository caikaidev/adby)" switch codex/adby-2-workbench
HOMEBREW_NO_AUTO_UPDATE=1 brew install --HEAD --formula caikaidev/adby/adby-dev
adby --version
open "$(brew --prefix caikaidev/adby/adby-dev)/libexec/Adby.app"
```

If Homebrew requests trust, review the formula and run `brew trust --formula caikaidev/adby/adby-dev`, then retry the install. See the release page for the prebuilt ZIP. [Update, uninstall and release instructions (Chinese)](docs/homebrew.zh-CN.md).

## Run

Open the source folder in a terminal and run:

```bash
./run.sh
```

`run.sh` builds in release mode with Swift Package Manager and launches the app. The first build fetches [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) from GitHub; behind a proxy, export `https_proxy` first. You can also open `Package.swift` in Xcode.

## Package as a macOS app

```bash
./package.sh
# Optional version and a new output directory:
./package.sh "$(cat VERSION)" ./dist-local
```

Creates `dist/Adby.app` and a ZIP for the current Mac. Use `./scripts/verify-package.sh "$(cat VERSION)"` to verify the native ZIP. For a universal ZIP, run `./package.sh --universal` in a clean build directory, followed by `./scripts/verify-package.sh "$(cat VERSION)" universal`. The dev.1 prebuilt ZIP only runs on Apple Silicon.
Double-click the app or drag it into Applications. Existing output is never overwritten;
choose a new output directory for another build. The default version comes from `VERSION`.

Packaging requires the Swift toolchain, but **does not require or bundle adb**.
SwiftPM resources are included: Chinese translations and `scrcpy-server` 4.1 (with its
Apache-2.0 LICENSE and NOTICE), which Adby pushes to the device to mirror it. At runtime,
missing adb shows an installation hint in the status bar. Homebrew's standard paths are
searched even when opened from Finder.
Recipients do not need Xcode to run the packaged app.

The script uses ad-hoc signing, without an Apple account. This is not Developer ID signing
or notarization; downloaded copies may be blocked by Gatekeeper. For normal public
distribution, use Developer ID signing and notarization with a paid developer membership.

## Quick start

1. Click **Choose Project…** and choose the folder that contains `gradlew`.
2. Pick the device in the toolbar.
3. Click **Mirror** to show the device in the right-hand column.
4. In Logcat, check that the App dropdown shows your app and click ▶.
5. Click **Build & Install** (or your own action). Output appears in the **Task Output** drawer.

To set the package, custom actions or extra source folders, add a `.adby.json` to the project root. See [docs/configuration.md](docs/configuration.md) and [examples/](examples/.adby.json).

## Command-line driving

`adby` is the app's own binary, so it runs as a short-lived client: it finds the
running app (or starts it), applies the request and exits. Link it once to get
the name on `PATH`:

```sh
ln -s /Applications/Adby.app/Contents/MacOS/Adby /usr/local/bin/adby
```

```sh
adby bind app ~/AndroidProjects/App            # name a project
adby open app                                   # front the app on its Terminal
adby open app --page changes --json             # land on Changes
adby open app --page inspect --wait capture --json
adby open app --tab new --cwd app/core \
          --command "claude" --wait exit --json
adby list --json                                # aliases and whether they still exist
```

- Pages: `terminal`, `changes`, `split`, `logcat`, `mirror`, `inspect`;
  `--window agent` also raises the agent window.
- `--command` runs `$SHELL -lc '<line>'` in a new tab. The tab keeps its final
  screen when the command exits; **Restart** gives a fresh login shell.
- Requests are applied in order and safe to retry: resending the same `--id`
  within 60 seconds returns the first result instead of opening another tab.
- Exit codes describe the request, never the commanded process:
  `0` ok · `2` usage · `3` bad request · `4` no project or not a Git
  repository · `5` timeout · `6` app unreachable · `7` unsupported ·
  `8` terminal limit. The command's own status is `commandExitCode` in `--json`.
- A non-Git folder still opens for read-only pages and reports
  `warning: needsGit`; asking for a tab there fails.
- Aliases live in `Application Support/Adby/cli.json`. Dead entries stay listed
  with `exists: false` instead of disappearing.

Protocol v1 (Unix socket, NDJSON), readiness and acceptance are documented in
[docs/terminal-drive.md](docs/terminal-drive.md).

## Documentation

| Topic | Page |
|---|---|
| Project config, package detection, script variables | [docs/configuration.md](docs/configuration.md) |
| Devices, mirror, terminal, scripts, screenshots | [docs/workspace.md](docs/workspace.md) |
| `adby` CLI, drive protocol and acceptance | [docs/terminal-drive.md](docs/terminal-drive.md) |
| Logcat filtering and query syntax | [docs/logcat.md](docs/logcat.md) |
| Page inspector and design review | [docs/page-inspector.md](docs/page-inspector.md) |
| Diagnostic logs | [docs/diagnostics.md](docs/diagnostics.md) |
| Tree oracles, diffs and headless scenarios | [docs/automation.md](docs/automation.md) |
| Rune evaluation and borrowed ideas | [docs/tech-eval-rune.md](docs/tech-eval-rune.md) |
| Agent protocol configuration | [docs/acp.md](docs/acp.md) |
| Tests and manual checklists | [docs/testing.md](docs/testing.md) |

## How it works

Adby orchestrates mature tools instead of reimplementing them:

- The unmodified [scrcpy](https://github.com/Genymobile/scrcpy) **4.1** server (`scrcpy-server`, Apache-2.0, bundled with its LICENSE and NOTICE) runs on the device for video capture and input injection. Adby implements the client side: it reads the H.264 stream, decodes it with VideoToolbox, and sends scrcpy control messages.
- Android SDK **platform-tools (`adb`)** owns device discovery, package and process queries, Logcat transport and installs.
- **Gradle** runs through the project's own scripts; no plugin is injected.
- [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) renders the terminal.
- [adbcat](https://github.com/mr-ceo7/adbcat) and [logcat-viewer](https://github.com/ghraibeh/logcat-viewer) were references for PID/package correlation and log filtering UX; no code is bundled.

The Swift code is UI, config, bounded buffers, command orchestration and the package/process mapping a native macOS UI needs.

## Not included

Android Studio integration, audio forwarding, a Git diff editor and Gradle project-model parsing are out of scope. Adby never requires Android Studio at runtime.

## Security note

Actions in `.adby.json` run as shell commands with your user rights. Do not open projects you do not trust. Exported screenshots and design reviews are not redacted.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md), [SECURITY.md](SECURITY.md), and [CHANGELOG.md](CHANGELOG.md).

## License

[MIT](LICENSE). The bundled `scrcpy-server` is © Genymobile and Romain Vimont, licensed under the Apache License 2.0; see `Sources/Adby/Resources/scrcpy/LICENSE` and `NOTICE`.
