# Terminal drive: CLI, IPC v1 and page routing

Status: implemented and verified (M1–M4). Target: `adby open` from any shell binds a project, brings the
app to the front and lands on a named page, optionally starting a tab in a given
directory with a given command.

Two constraints shape everything below:

1. **The terminal kernel is not part of this work.** Upgrading SwiftTerm to
   libghostty is a separate requirement, judged only on terminal behaviour
   (build, zsh, CJK/emoji, TUI compatibility). Nothing here may depend on which
   kernel is installed.
2. **Drive talks semantics, never terminal internals.** `LocalProcessTerminalView`,
   `ghostty_surface_t` and friends must not appear outside the kernel seam.

## 1. Layer boundaries

```
MyTermCLI (adby binary)        # arg parsing only, no app types
        │  NDJSON over unix socket
DriveServer (App)              # request queue, readiness, error mapping
        │
AdbyModel / TerminalWorkspace  # project switch, tabs, page routing
        │  TerminalBackend (protocol)
EmbeddedTerminal.swift         # ← the only file that knows the kernel
HookProcess.swift              # ← the only other file that knows the kernel
```

Rules, enforced by a grep in acceptance (§7):

- Kernel symbols allowed only in `Sources/Adby/EmbeddedTerminal.swift` and
  `Sources/Adby/HookProcess.swift`.
- `Drive*` sources import `AdbyCore` and `Foundation` only — no `SwiftTerm`,
  no `AppKit` terminal types, no `NSView` casts.
- Drive tests construct requests and assert on responses/state, never on a
  concrete terminal view type. The six existing `Terminal*Tests` files that
  cast `LocalProcessTerminalView` stay as they are and belong to the kernel
  requirement.

### 1.1 The seam protocol

Three requirements, all forced by "must survive a kernel swap":

```swift
@MainActor
protocol TerminalBackend: AnyObject {
    var state: TerminalState { get }        // idle / starting / running / exited(Int32)
    var pid: pid_t? { get }                 // shell pid, for job/focus checks
    var title: String { get }
    var currentDirectory: String { get }
    var hasForegroundJob: Bool { get }
    var hostView: NSView { get }            // opaque; never downcast by callers

    func start(_ launch: TerminalLaunch) throws
    func send(_ text: String)
    func focus()
    func resignFocus()
    func stop()
    func applyPreferences()

    var events: AsyncStream<TerminalEvent> { get }  // .title / .pwd / .exited
}

struct TerminalLaunch: Sendable {
    var cwd: String
    var argv: [String]          // empty = login shell ($SHELL -l, fallback /bin/zsh)
    var environment: [String: String]
    var shellIntegration: Bool  // false skips prompt/OSC wiring
}
```

`start(_:)` takes cwd, argv and env as **first-class arguments**. That is the
whole point: SwiftTerm maps it to
`startProcess(executable:args:environment:currentDirectory:)`, libghostty maps
it to `surface_config.command / working_directory / env_vars`. A design that
only offers `send("cd …\r")` is rejected — it is the one thing that would make
the later kernel swap expensive.

`hostView` is `NSView`, not a concrete view type, because SwiftUI still needs a
view to mount. Callers must treat it as opaque.

## 2. Page vocabulary

The route names mirror what the UI already has; no new pages are invented.

| `--page` | Applies |
|---|---|
| `terminal` | `WorkspaceLayout.mode = .terminal` |
| `changes` | `.changes` |
| `split` | `.split` (falls back to `lastExclusive` in a narrow window) |
| `logcat` | `terminal` + Logcat visible |
| `mirror` | `terminal` + mirror column visible |
| `inspect` | `mirror` + inspect mode (starts a review like ⌘R) |

Plus `--window agent|shortcuts` to raise a secondary window; v1 only needs
`agent`.

Two states currently live where a drive request cannot reach them, and must be
hoisted before M2:

- `logcatVisible` is `@AppStorage` in `AdbyView` (`AdbyView.swift:27`). Move it
  into `WorkspaceLayout`/`PanelState` in `AdbyCore` so UI and drive write the
  same value.
- `mirrorVisible` is `private(set)` on `AdbyModel` and only flips through
  `toggleMirrorPane()`. Expose an idempotent `setMirrorVisible(_:)`.

`inspect` is not just a toggle: `openPageInspector()` starts a review, can
fail, and may show a retained draft. **Decision:** the request is ready when
inspect mode is up — mirror column visible, review session started,
`openingInspector == false` — and does **not** wait for
`captureInspectorPage()`. Page routing must not block or fail on device/adb
availability. Capture is opt-in with `--wait capture`, which reports
`capture: {ok, backend, nodeCount}`; a failed capture still returns `ok: true`
with `capture.ok: false`, because the page did open. A blocked or failed
review start maps to `inspectorFailed`, not `timeout`.

## 3. Wire protocol v1

Transport: Unix domain socket at
`~/Library/Application Support/Adby/drive.v1.sock` (mode 0600), one request per
connection, NDJSON, socket closed after the response. Rationale: works today
with the bundle-less SwiftPM binary, no Info.plist registration needed, and a
URL scheme can later be added as an adapter that decodes into the same
`DriveRequest`.

Why not a URL scheme first: the app is currently launched as a bare executable;
`package.sh` produces `local.adby` but the scheme would only work for bundled
installs, and it still needs the same request model.

Why not a second app process: `SingleInstanceLock`
(`Sources/AdbyCore/SingleInstanceLock.swift`) already declares a single owner;
the CLI is a short-lived client that either finds the socket or launches the app
and retries.

Request:

```json
{"v":1,"id":"0f3c…","method":"open","params":{
  "project":{"path":"/Users/me/App"},
  "route":{"page":"changes"},
  "terminal":{"cwd":"/Users/me/App","argv":[],"env":{},"tab":"reuse"},
  "focus":true
}}
```

Response:

```json
{"v":1,"id":"0f3c…","ok":true,"result":{
  "project":"/Users/me/App","repository":"/Users/me/App",
  "page":"changes","pageApplied":"changes",
  "tab":{"created":false,"pid":4711,"state":"running"}
}}
```

Failure:

```json
{"v":1,"id":"0f3c…","ok":false,"error":{"code":"needsGit","message":"…"}}
```

Error codes (stable, do not rename): `badRequest`, `busy`, `noProject`,
`needsGit`, `limitReached`, `inspectorFailed`, `timeout`, `unsupported`,
`internal`.

Rules:

- `v` mismatch → `unsupported`, connection closed.
- Same `id` within 60 s returns the cached result (scripts retry).
- Requests are serialised on the main actor. A second request arriving while
  one is in flight waits (no reordering); a request arriving while a modal
  alert or sheet is up returns `busy` rather than queueing forever.
- `pageApplied` reports what the window actually shows (e.g. `split` requested
  in a narrow window returns `pageApplied: "terminal"`).

## 4. CLI contract

```
adby open <path|alias> [--page <page>] [--window <name>]
          [--tab reuse|new] [--cwd <dir>] [--command <line>]
          [--wait ready|started|exit|capture] [--timeout <s>]
          [--id <request-id>] [--json]
adby bind <alias> <path>
adby unbind <alias>
adby list [--json]
```

- `--command` runs `$SHELL -lc '<line>'` in the tab (login shell, so PATH and
  the user's rc apply). **Decision:** when the command exits, the tab stays
  open, keeps the final screen, and is marked `exited(code)`; the existing
  **Restart Terminal** button gives a fresh login shell in that tab. The tab is
  not automatically repopulated with a shell, because `EmbeddedTerminalController.start`
  builds a new terminal view and the command's scrollback would be destroyed —
  the last screen is the evidence the caller asked for. `--close-on-exit` is
  deliberately deferred rather than implemented now.
- `--wait` values: `ready` (default, §5), `started` (project and page applied;
  the tab may still be spawning), `exit` (waits for the commanded process;
  requires `--command`), `capture` (only valid with `--page inspect`).
  `--timeout` (default 15 s) bounds the request; with `--wait exit` the command
  itself has no bound unless `--timeout` is given.
- The CLI exit code never carries the commanded process's status. `--wait exit`
  returns `0` once the request was applied and the command ran, and reports the
  outcome in the result: `commandExitCode: 7`, or `commandExitCode: null` plus
  `signal: "TERM"`. Human mode prints one line (`command exited 7`). This keeps
  `2`–`8` unambiguous for the calling shell.
- `--json` prints exactly one object; human mode prints one line plus errors on
  stderr. New user-visible strings need `zh-Hans` entries in
  `Sources/AdbyCore/Resources/zh-Hans.lproj/Localizable.strings`.
- Aliases live in `~/Library/Application Support/Adby/cli.json` as
  `alias → {path, addedAt}`, not in `UserDefaults`, so they survive reinstalls
  and are readable without the app running. **Decision:** entries are never
  pruned automatically. `list` shows each entry with `exists`, including dead
  ones. Opening a dead alias exits `4` with a message naming the missing path
  and suggesting `adby bind <alias> <new-path>`. Re-binding an existing alias
  overwrites it without a prompt (it is a CLI) and logs the old and new paths.
  `list --prune` is deferred.

Exit codes: `0` ok · `2` usage · `3` bad request · `4` no project/needs git ·
`5` timeout · `6` app unreachable or failed to launch · `7` unsupported ·
`8` limit reached.

Launch mechanics when no socket exists: try `open -g -a Adby --args …` if the
bundle is installed, else exec the sibling binary in the background; then poll
the socket up to `--timeout`. `-g` keeps the launching terminal focused until
the request is applied, `focus:true` then activates the app.

## 5. Readiness

`ready` means all of:

1. `projectPath` equals the canonical requested path
   (`ReviewProject.normalizedPath`, symlinks resolved).
2. `switchProject(to:)` returned `true` — note it returns `false` when
   `switchingProject` or `openingInspector` is in flight; map that to `busy`,
   never to success.
3. Git detection settled. A non-Git folder still **opens** (matching the UI,
   which shows the project and disables terminals) and returns
   `terminals: false` plus `warning: "needsGit"`. It only fails when the request
   itself needs a terminal (`--tab`, `--command`, `--cwd`): then `needsGit`,
   exit 4. There is no `--no-git` flag; terminals always require Git.
4. The tab exists and, when `argv`/`--command` was given, `state == .running`
   (process started). For the idle login shell, `ready` means the shell is
   running.
5. The page is applied and `NSApp` is active.

`--wait started` drops 4 and 5: it returns once the project switch and page
decision are done. `--wait exit` additionally waits for the command and returns
its `exited(code)` state; `--wait capture` follows §2's inspect rule.

If a step fails, state is rolled back to what it was before the request when
that is cheap (page, focus); project switches are not rolled back.

## 6. Non-goals (v1)

URL scheme, MCP entry point, multi-window routing, session persistence beyond
what already restores today, headless/daemon surfaces, driving the mirror or
page inspector beyond `page=inspect`, reading terminal contents back
(`block.capture`).

## 7. Acceptance

Implementation is done when all of these hold, run against a debug build.
`./drive-acceptance.sh` runs A, B, C, D, E, F, G, H, I, J, L, M and N against an
isolated `HOME`, so it never touches a running Adby instance. It additionally
smoke-checks the `logcat` and `mirror` routes, the documented symlinked
invocation, and that the real `Adby` preferences were not modified (the
acceptance build runs as `AdbyAcceptance`, so it owns a separate defaults
domain):

- A. `adby open ~/proj --page changes --json` → app front, Changes visible,
  exit 0, JSON `pageApplied` is `"split"` (Changes beside the terminal) in a
  wide window or `"changes"` when the window is too narrow for split.
- B. `adby open ~/proj --tab new --cwd ~/proj/app --command "sleep 120" --json`
  → new tab, pid differs from the previous tab, `state == "running"`.
- C. Repeating B with the same request `id` inside 60 s returns the cached
  result without creating a third tab.
- D. With the app closed, A launches it and still exits 0 within `--timeout`.
- E. `adby open /nope` exits 4 and leaves the current project unchanged.
- F. With the session limit reached, `--tab new` exits 8 and creates no tab.
- G. `adby open ~/proj --page sideways` exits 3 with `code == "badRequest"`.
- H. Non-Git folder without `--tab`/`--command` → exit 0, `terminals == false`,
  `warning == "needsGit"`, project opened and page applied. Adding `--tab new`
  → exit 4 with `code == "needsGit"` and no tab created.
- I. Seam guard:
  `rg -n "SwiftTerm|LocalProcess" Sources --glob '!EmbeddedTerminal.swift' --glob '!HookProcess.swift'`
  prints nothing and exits 1. (Already true today; the point is that M1–M4
  keep it true.)
- J. Drive sources name no concrete terminal view type
  (`rg "LocalProcessTerminalView|SwiftTerm|LocalProcess" Sources/Adby/Drive*.swift
  Sources/Adby/TerminalBackend.swift Sources/AdbyCore/Drive*.swift` is empty), and
  the six existing `Terminal*Tests` files still pass unchanged.
- K. `swift test` and `swift build -c release` clean; no new strings missing
  `zh-Hans`.
- L. `adby open ~/proj --tab new --command "sh -c 'exit 7'" --wait exit --json`
  exits 0, reports `commandExitCode == 7`, and leaves the tab in `exited` state
  showing the final screen; **Restart Terminal** is available on it.
- M. With no device connected, `adby open ~/proj --page inspect --json` exits 0
  with `pageApplied == "inspect"` and no `capture` field; the same command with
  `--wait capture` returns `capture.ok == false` instead of timing out.
- N. `adby bind tmp /nope; adby open tmp` exits 4 and the message names
  `/nope`; `adby list --json` still lists `tmp` with `exists == false`.

## 8. Order of work

1. **M1 (3–5 d)** — `TerminalBackend` extraction behind
   `EmbeddedTerminalController`, including `TerminalLaunch`; no behaviour
   change. Seam guard I/J turn green here.
2. **M2 (3–5 d)** — `DriveServer` + NDJSON + `adby open/list/bind`; hoist
   `logcatVisible` and add `setMirrorVisible(_:)`; project switch mapped to
   readiness/`busy`.
3. **M3 (2–3 d)** — page routing incl. `logcat`/`mirror`/`inspect`, tab
   creation with cwd/command, focus, idempotency cache, exit codes.
4. **M4 (2–3 d)** — acceptance A–N, docs in `docs/workspace.md`, and an
   `ADBY_AUTOMATION` scenario that reproduces A and B as a regression test.

## 9. Decisions (v1)

1. **A command tab outlives its command.** It stays open, keeps the final
   screen, and reports `exited(code)`; **Restart Terminal** is the way back to a
   shell. Auto-returning to a shell would erase the output, because
   `EmbeddedTerminalController.start` builds a new view. `--close-on-exit` is
   deferred.
2. **`inspect` is ready before capture.** Page routing must not depend on a
   device; capture is opt-in (`--wait capture`) and its failure is reported, not
   fatal.
3. **Aliases are never pruned silently.** Dead entries stay visible with
   `exists: false`; opening one fails with `4` and a fix suggestion; `bind`
   overwrites without a prompt. `list --prune` is deferred.
4. **A non-Git project opens; only terminal requests fail.** Read-only routes
   succeed with `terminals: false, warning: "needsGit"`. Terminals keep
   requiring Git, matching the UI.

Acceptance evidence: `./drive-acceptance.sh` → 20 checks passed against a debug
build, plus `swift test` (559 tests) and `swift build -c release`.

Deferred on purpose, revisit when the kernel upgrade lands or a caller asks:
`--close-on-exit`, `list --prune`, URL scheme, MCP entry point.

## 10. Implementation map

| Piece | File |
|---|---|
| Wire model, aliases, exit codes, client | `Sources/AdbyCore/DriveProtocol.swift`, `Sources/AdbyCore/DriveCLI.swift` |
| Kernel seam (`TerminalBackend`, `TerminalLaunch`, exit policy) | `Sources/Adby/TerminalBackend.swift`, `Sources/Adby/EmbeddedTerminal.swift` |
| Socket server, serialisation, tab/page routing | `Sources/Adby/DriveServer.swift` |
| CLI runner and app launcher | `Sources/Adby/DriveCommandRunner.swift` |
| Shared panel state | `Sources/Adby/WorkspacePanels.swift` |
| Tests | `Tests/AdbyCoreTests/DriveProtocolTests.swift`, `Tests/AdbyUITests/DriveEntrypointTests.swift` |

Behaviour worth knowing when changing this code:

- The server logs in to `DiagnosticLog` under `drive`; socket I/O runs off the
  main actor, every request handler runs on it and is serialised.
- A `--command` tab is started as `$SHELL -lc <line>` with `shellIntegration`
  off and `exitPolicy = .keepTab`; a login-shell tab keeps `.closeTab`, so an
  interactive `exit` still closes it when other tabs remain.
- `page=split` reports `pageApplied` as the fallback view when the window is
  narrower than `WorkspaceFrames.minimumSplitContentWidth`.
- `page=terminal|changes|split|logcat` leaves inspect mode untouched; only
  `page=inspect` starts a review.
