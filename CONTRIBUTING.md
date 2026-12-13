# Contributing

Issues and pull requests are welcome. This is a small developer tool, so keep changes focused.

## Build and run

Use Xcode 26+ (or matching Command Line Tools) with the macOS 26 SDK. Runtime availability checks retain the macOS 14 deployment target, but do not make the new SwiftUI APIs compile against an older SDK.

```bash
./run.sh            # release build, then launches the app
swift build         # debug build
swift test          # unit tests for AdbyCore
```

The first build fetches [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) from GitHub. Behind a proxy, export `https_proxy` first.

## Code layout

| Path | Contents |
|---|---|
| `Sources/AdbyCore` | Parsing and decision logic: `adb` output, Logcat queries, config, page-inspection helpers and design reviews; native macOS process/file watching. Covered by `swift test`. |
| `Sources/Adby` | SwiftUI/AppKit app: models that run `adb` and the bundled scrcpy-server, views, embedded terminal (`EmbeddedTerminal.swift` is the only file that touches SwiftTerm). |
| `Tests/AdbyCoreTests` | XCTest suites for `AdbyCore`. |
| `examples/` | Sample `.adby.json`. |
| `docs/` | Feature documentation. |

## Guidelines

- Put parsing and decision logic in `AdbyCore` with a unit test; keep the app target thin.
- Do not add runtime dependencies without discussion. `adb`, the bundled scrcpy-server and the project's own Gradle scripts stay external processes. The scrcpy-server version is pinned in `ScrcpyServer` (version and SHA-256); update both with the resource and keep the client protocol tests in step with that tag.
- Test fixtures must not contain real package names, device serials, paths or log lines from private apps. Use `com.example.*`.
- UI changes: run the checks in [docs/testing.md](docs/testing.md) on a real device. Keep screenshots and captures local; do not add them to the source tree.
- Update the docs and `CHANGELOG.md` when behavior changes.

## Public data and source hygiene

- Keep examples independent of any private or organization-specific project.
  Use synthetic packages (`com.example.*`), URLs (`example.com`), device
  identifiers, paths, and log messages.
- Never attach unreviewed screenshots, UI dumps, logs, terminal transcripts, or
  design review exports. Check image metadata as well as visible content.
- Do not add build caches, app bundles, release archives, signing material,
  local environment files, or personal IDE settings to the source tree. Keep
  `Package.resolved` so application dependency versions are reproducible.
- `Assets/icon-source.png` and `Assets/AppIcon.icns` are intentional application
  assets. Intermediate iconsets are generated and can be deleted.
- Before sharing a source snapshot, run `swift test` and `swift build`, then
  review the changed files again. A pattern scan is not proof that data is safe
  to distribute.
- Report vulnerabilities through the process in [SECURITY.md](SECURITY.md), not
  through a public channel containing sensitive details.
