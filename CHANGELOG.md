# Changelog

All notable changes to this project are listed here. Versions before 1.0 may change the configuration format.

## [0.0.1-dev.2]

- Build universal macOS release ZIPs for Intel and Apple Silicon. Local builds and verification use the current Mac architecture by default.

- Release hidden Git diff content while keeping the selected file and hunk. Reopening loads current content.
- Keep the test window alive while verifying keyboard focus in Source Search.

## [0.0.1-dev.1]

The workbench starts a new version series. Earlier changelog entries below refer to the original companion app.

### Added
- Tagged dev builds publish GitHub prereleases with SHA-256 checksums. Stable tags prepare a draft for approval.
- Homebrew source installation for the workbench preview and a checksum-pinned cask generator for Apple Silicon releases. GitHub Actions compiles non-draft PRs and keeps tests and packaging manual.
- Checkout sidebar, task creation, command palette and recursive shell, Agent, history, verification and source panes.
- Read-only Git history with parent selection, arbitrary commit comparison and worktree creation from a revision.
- TapHound verification reports, explicit adb selection, Logcat-to-draft actions and mirror coexistence with Changes.
- ACP ordered delivery, capability checks, session pagination and interruptible auto-scroll. A device change now leaves terminal input untouched. Restart processes to adopt new device settings.

- Worktree creation now follows the one-branch-one-folder workflow:
  `examples/adby-worktree.zsh` provides shell helpers (`wtn`, `wtc`, `wtr`,
  `wtl`) that fetch and prune, base new branches on the newest remote
  release branch, and create folders under Adby's managed root with the
  same naming rule, so shell- and app-created worktrees are
  interchangeable; the app's worktree list refreshes periodically so they
  appear without pressing Refresh. The New Worktree sheet fetches remote
  refs in the background (soft-failing offline), preselects the newest
  remote release as the base, and remembers the last branch-name prefix
  (`feature/`, `bugfix/`…) for the next sheet. Removing a worktree still
  never deletes the branch; a stale-branch cleanup entry may come later.
  A New Worktree shortcut (default ⌘⇧N, customizable in Keyboard
  Shortcuts…) opens the sheet from anywhere. `docs/worktrees.md` documents
  the workflow.
- Device binding is now per checkout. The primary project and every linked
  worktree keep their own ADB device, the toolbar picker, Logcat, mirror,
  screenshots, inspector and build scripts follow the active terminal's
  checkout, and new worktrees inherit the primary device until rebound.
  Rebinding a device updates idle terminal shells in place (new
  `ADBY_DEVICE_SERIAL` / `ANDROID_SERIAL` exports and prompt) instead of
  restarting them; a shell running a command keeps its launch environment.
- The workspace is now organized around the active checkout instead of permanent
  sidebars. A **Terminal / Changes** view bar opens Changes as a side-by-side
  review: one scrolling column of changed files beside the terminal, with
  per-file collapse, jump, line stats and full screen. The same switch is a
  diff icon at the view bar's right end, next to the mirror button. Sections load
  their diff only near the viewport through a serial Git queue. The commit form
  appears below the column; narrow windows fall back to the exclusive diff.
  Layout mode, split ratio and file-list width are remembered per project.
  Build/Install snapshots the checkout, working directory and device at launch,
  and the task result row keeps that target even if the user switches worktrees or
  devices mid-build (only losing the target device stops it).
- The toolbar worktree menu replaces the terminal tree sidebar. It shows each
  worktree's branch, folder and change count, and opens **Manage Worktrees…**;
  session tabs appear only when a terminal has multiple shells. Terminal restart,
  `cd`, font/size, Finder and worktree actions moved into the view-bar menu, and
  the current directory moved to the status bar.
- The interface and terminal now use a Claude Code-inspired palette: Claude
  orange `#D77757` as the accent, periwinkle secondary, `#1F1E1D` dark canvas,
  official success/warning/error tokens and `#225C2B` / `#7A2936` diff line
  backgrounds. Selection uses `#264F78` in dark mode.
- Terminal tabs are now Git-worktree based. **New Worktree…** creates a managed
  checkout under Application Support, copies selected ignored local files, and
  opens a terminal in it. Tabs are bound to a checkout even when the shell `cd`s
  away, Changes follows that checkout, closing a tab keeps the worktree, and
  **Remove Worktree** refuses dirty/locked/running checkouts while always keeping
  the branch. The terminal limit defaults to 4 and is configurable from 1–8,
  with ⌘1–⌘8 shortcuts.
- **New Worktree…** can now check out an existing local branch or start a new
  branch from any local or remote-tracking base. Branches already checked out
  in another worktree are labeled and cannot be chosen twice.
  Choosing a folder outside Git now prompts to initialize it (or choose another
  folder); choosing a subfolder inside a repository offers to use the repository
  root instead, so Changes, branches and worktrees never disagree with the
  toolbar. Restored non-Git or subfolder projects show the same warning and
  repair actions in the project menu and above the terminal.
- Source search follows the active checkout: with a linked-worktree terminal
  selected, ⌘O searches that worktree (with `sourceRoots` resolved against it)
  instead of the primary project. The window shows the current scope next to the
  result count, and results prefer the most specific root so nested extra roots
  keep short relative paths. The path-only manifest cache now keeps one entry per
  checkout instead of thrashing at four.
- The agent console points out a session that still lives on the main checkout
  while a worktree tab is active, and offers a one-click **Switch** that starts a
  new session in that worktree after confirming the transcript is cleared.
- The view bar has a **VS Code** button beside the terminal menu that opens the
  active checkout through Launch Services (regular or Insiders, no `code` on PATH
  required; disabled with a tooltip when not installed, icon-only in narrow
  windows). The project menu exposes the same action.
- Deterministic inspector tree oracles and tree diffs. Each captured page can be
  encoded as byte-stable JSON (identity-based node keys, no timestamps, no view
  hashes) and stored as a `*.tree.json` sidecar that the agent package copies
  verbatim. The inspector shows what changed since the previous capture of the
  same backend and page kind: added/removed nodes, moves and resizes beyond a
  pixel threshold, text and visibility changes, with ignore rules for noisy
  labels. See [docs/automation.md](docs/automation.md).
- Opt-in headless scenarios. `ADBY_AUTOMATION=<script.json>` runs a validated,
  closed set of steps (capture, dumpTree, tap, swipe, type, waitFor,
  assertExists, assertBounds), writes `result.json` plus evidence, and exits with
  a stable code. No shell, no network, file names only, and debug builds only
  unless explicitly allowed.
- Stable control identifiers and an in-process semantic tree. Automation-relevant
  controls register an identifier, role and label so tests can assert presence,
  order and enabled state without coordinates; the AppKit accessibility bridge
  stays empty until an AX client attaches.
- Named motion tokens that replace ad-hoc animation durations and honor Reduce
  Motion, plus a manifest/lock pinning test that trips when an external dependency
  starts floating again.
- Interactive local Git hooks in the Changes panel. When the selected repository has an executable hook, commit and push run in a private PTY and stream the hook's review into a native panel. A confirmed `pre-push` opens the panel immediately; commit hooks open it only when they ask for input or fail. Detected Y/N prompts become **Allow (Y)** / **Reject (N)**, with a free-text answer and **Stop**; closing the panel keeps the hook running. Detection reads only the selected repository (an external `core.hooksPath` is treated conservatively as "may exist" without inspecting it). Output is ANSI/CR cleaned, URL redacted, bounded, kept out of diagnostics, and never used to collect passwords or SSH host approvals.
- Embedded, controllable mirror column at the right edge of the main window. It bundles the unmodified scrcpy 4.1 server (Apache-2.0, with LICENSE and NOTICE, SHA-256 pinned and checked before use) and decodes its H.264 stream with VideoToolbox. Mouse drags become touches, scrolling and keys are forwarded, ASCII text is typed and other text (including input methods) is pasted through the device clipboard, and right-click is Back. The width is draggable and remembered; disconnects and reconnects stop and resume it.
- Inspect mode inside the mirror column: **Inspect** (⌘R) swaps the live video for the lossless screenshot and opens the inspector sidebar beside it, widening the column. Esc or **Exit Inspect** saves the open annotation and returns to the live view without reconnecting.
- One-click native full-screen diff viewing and restore (Control-Command-F), with shared file/hunk selection, arrow navigation, and cleanup on Escape, hiding or project changes.
- Up/Down file navigation inside the diff sheet, in sidebar order within the selected repository, with non-wrapping boundaries and modified-arrow text selection preserved.
- Compact, repository-scoped commit composer with file checkboxes and Select All. Commit automatically stages all current changes in selected files, including untracked files, while preserving unchecked staged contents. Checkboxes synchronize across staged/unstaged rows; failed commits retain drafts/selections without undoing automatic staging. Commit hooks run normally. Separate confirmed Push targets the configured upstream without force/mirror/tag propagation, with an explicit one-shot `--no-verify` option for the local pre-push hook.
- First-class, initially collapsed Changes panel: read-only staged/unstaged/untracked Git diffs, aligned old/new lines, inline highlights, change navigation and source preview. Conflict/binary/oversized input is reported explicitly.
- Workspace activity rail with persistent Changes/Logcat visibility, left/right/bottom Logcat docking and draggable panel sizes. Docking preserves the mounted terminal and Logcat state.
- Drag files and folders into the embedded terminal to paste shell-quoted paths without executing a command or changing the clipboard.
- Unified Git-aware source scope, debounced filename/literal content search, read-only XML/Kotlin/Java preview with line numbers and Find, and configurable ⌘O with legacy shortcut migration. After a search completes, plain Up/Down moves the highlighted result in display order, loads its preview, and keeps the row visible.
- Evidence-labelled XML/include and Compose source candidates that retain module/variant ambiguity, plus argument-array external editor configuration.
- Per-user instance locking prevents duplicate launches from creating extra device monitors and terminal shells.
- Project-scoped design review storage with stable project IDs, explicit relocation, compatible optional capture metadata, save-state feedback, and session-local undo for annotation additions/deletions.
- Logcat text-size controls (9–28 pt, persisted independently of the terminal) and ⌘F to focus and select the Logcat query.
- Android Studio-style single-panel Logcat: native query completion and persistent history/favorites, a virtualized Standard/Compact table with configurable columns and Soft-Wrap, full-result copy/export, row context filters, lifecycle events, and configurable 2,000/10,000/50,000-entry buffers.
- Device-wide Logcat package/process metadata and a unified filter pipeline. Historical PID attribution survives app switches and restarts, shared UIDs use process-name disambiguation, and `age:` uses the device log timestamp.
- `name:` query labels, explicit valid/incomplete/error query states, and compact inline filtering status.
- `package.sh` builds a locally signed macOS app and ZIP, including localization resources and the bundled scrcpy-server, without bundling adb. A missing adb shows an installation hint at runtime.
- Liquid Glass window chrome on macOS 26: glass toolbar, status bar and floating cards; toolbar buttons are plain text/icons; the low-contrast palette remains as the content colors. Older macOS versions are unchanged.
- English and Simplified Chinese UI. The language follows macOS by default and can be changed in the status bar or the app menu; switching applies immediately. Exported design reviews use the current language. Diagnostic logs are always English.
- The Logcat package follows the selected project. Without a `package` in `.adby.json`, the literal `applicationId` of the app module is used, and an installed `<applicationId>.<suffix>` variant (such as `.debug`) is preferred over a missing base id.
- The embedded terminal restarts in the new project root when you switch projects, unless the shell has a command or job running.
- Design reviews can be sent to the ACP agent from the review panel or one annotation at a time. The app writes a disposable copy (`review.md`, `review.json`, `images/`) under `Application Support/Adby/AgentOutbox`, previews what leaves the machine, and places the Markdown plus up to six annotation crops and both files in the agent composer; nothing is sent until you submit it there. The ACP session is shared with the agent window, survives closing it, and stays attached to the current project.
- **Verify Fixes** re-captures the page shown on the device, locates every annotation's view again, compares measurable acceptance values such as text size and spacing, shows pass/fail/not-found/manual results with fresh crops, and writes `verified` and an agent note only for the results you confirm. The re-check summary can be sent back to the same agent session without resending the review.
- Image import and **Send to Agent** can target a terminal tab's working directory when it belongs to another repository. The chooser only appears when a running tab is outside the selected project; project subdirectories collapse to the project root. Sending a review to another directory starts a new ACP session there while the agent process and previous conversation remain available.
- Page inspection now reports the captured page type (XML, Compose semantics, Compose host only, mixed, or unconfirmed) and whether each rectangle is a layout box or an accessibility box. Overlapping measurements show the intersection instead of four values that look like spacing; edge offsets remain available on demand. Accessibility and unknown rectangles are excluded from automatic fix verification, and screenshots that do not match the reported display size are flagged.
- Compose accessibility boxes can be tightened to the visible screenshot content (on by default, switchable). The estimate excludes pixels belonging to adjacent reported nodes, is labelled as a screenshot estimate rather than a layout value, and never enters automatic verification. When gaps are too small for individual labels, their values are folded into the selected size label and the label is anchored above the selection/target union.
- Page captures take a second frame after reading the layout and compare it with the first. When the page changed during capture, the inspector says so and fix verification falls back to manual instead of reporting a possibly offset pass. The effective system font scale is recorded with the capture.
- When several visible targets overlap the click point, clicking the same point again (or using the arrows in the size card) cycles through them instead of always picking the smallest/highest node.
- `adby` command-line driving. `adby open <path|alias> [--page …] [--tab new] [--cwd …] [--command …]` binds a project, opens a tab, runs a command and lands on Terminal, Changes, Split, Logcat, Mirror or Inspect; `adby bind/unbind/list` keep named projects in `Application Support/Adby/cli.json`. The app listens on `drive.v1.sock` (protocol v1, NDJSON), serialises requests, deduplicates retries for 60 s (pass `--id` to retry a specific request), and the CLI launches the app when it is not running. Exit codes are stable (`0` ok, `2` usage, `3` bad request, `4` no project or not a Git repository, `5` timeout, `6` unreachable, `7` unsupported, `8` terminal limit) and never carry the commanded process's status — that goes in `--json` as `commandExitCode`. A tab started with `--command` keeps its final screen instead of closing, and a non-Git project still opens for read-only pages with `warning: needsGit`.

### Changed
- The ACP transport launches the agent directly again: the Rust `adby-acp-bridge` route, its build/bundle steps and the header badge are removed. `docs/tech-eval-rune.md` records that the AdbyRune pilot is discontinued. The `ACPMessageTransport` seam and the public `ACPAgentClient(transport:)` initializer stay, so a future transport can plug in without touching call sites.
- The status bar is trimmed to what changes during work: the device message,
  the active directory and icon-only keyboard, diagnostics, appearance and
  language menus. Package name, PIDs and routine config notices are removed
  from it; only a config parse failure still appears, and other config text
  stays in the tooltip. Appearance and language use icons and show their
  current value in the menu.
- The mirror column and the Changes diff take turns in the right-hand region instead of being usable at the same time: showing the mirror returns to Terminal and choosing Changes hides and stops the mirror. A **Changes / Mirror** strip above the mirror column and a phone button in the view bar switch either way in one click.
- The external scrcpy window, its right-edge docking option and the separate Page Inspector window are removed. scrcpy no longer needs to be installed; the toolbar **Mirror** button and the activity rail show or hide the mirror column, and **Page Inspector** is now **Inspect**.
- Page Inspector starts a fresh walkthrough on every launch, with Review History and Markdown copy accessible from any inspector tab. Annotation status controls and agent write-back instructions are removed; old JSON metadata is retained.
- Filename-only source search results show the filename first and the parent folder below it. Content matches still show the path, line number and snippet.
- Source search now ranks filename matches before content, ignores the extension while matching, keeps one row per name-matched file even when its content also matches (use ⌘F in the preview for occurrences), groups results under **File names** and **Content**, keeps the previous rows dimmed instead of flashing empty while a new query runs, highlights the query in rows, and marks preview occurrences.
- The Changes commit editor reserves five lines, follows short file lists with a 36 pt gap, and stays visible at the bottom when the list scrolls. Long paths truncate from the left to keep filenames visible.
- Minimum runtime is now macOS 14. Logcat defaults to a smaller bottom panel; hiding it does not stop capture.
- Source content search avoids per-line work for nonmatching files, reuses incrementally invalidated Git-aware file manifests, and shows cancellable progressive result batches without caching source contents.
- Review thumbnails are decoded at display resolution and use a 32 MiB LRU cache; history uses lightweight summaries and keeps at most eight editable sessions in memory. Eviction drops session-local undo, not saved evidence. Exports still use original-resolution screenshots.
- Quick screenshots now open an in-memory preview with explicit Copy Image and Save actions instead of automatically saving files and replacing the clipboard. Closing the preview discards the snapshot.
- Simplified annotation editing to one multiline description with save/cancel/delete actions. Type, severity, property, status and expected-value inputs are removed; existing metadata and collected evidence are preserved.
- Copied/exported design review Markdown now includes visible Fragment nesting, tags and root View details, with explicit unknown-ownership notes. Fragment metadata is saved independently of source-search matches and late results fill annotation ownership.
- Design reviews now share one application-level repository across inspector windows. Title edits are debounced and flushed before transitions or quitting. Clipboard Markdown uses a separate local export, not the editable `session.json`.
- Unified the app, Swift modules, packaging, and documentation under **Adby** (repository: `adby`). Project configuration is `.adby.json`, script variables use `ADBY_*`, and preferences and local data use the Adby namespace. Previous names and settings are not migrated.
- Logcat keeps all filtered entries available to the table, copy, and export (the former 600-row display cap is removed), while retaining 250 ms batching and bounded memory. Pause now provides a stable snapshot with a new-entry count.

### Fixed
- The continuous Changes review keeps its file sections at the top when the diffs
  are collapsed or short. It pinned only the content width, so the scroller let
  short content float and left blank space above the first section.
- The commit message is an inline field at the bottom of the Changes pane again, in Terminal and Changes alike. It was a popover that inherited `disabled` from its anchor while a refresh ran, so it could not be typed into, and the compact/split layout had no commit entry point at all.
- ACP agents now launch with the same augmented PATH as scripts and the terminal, so a Finder launch no longer hides Homebrew tools and the agent's Bash/sandbox no longer reports a missing ripgrep.
- The inspector's labeled Copy Review button prepares images off the main thread. Background title saves and source or Fragment lookups no longer disable the inspector or interrupt text composition.
- Opening Source Search focuses its input immediately, including when reusing the search window, when another window was key, or before the hosted text field has mounted.
- Inspector/source-window closure and project switching cancel capture, socket reads, source mapping and preview work without cancelling annotation persistence or unrelated device workflows.
- Normal quit also stops managed mirrors, scripts and their process groups. Command timeouts and cancellation escalate to SIGKILL after a short grace period, with bounded captured output.
- Rapid inspector selections cancel obsolete source searches and serialize replacements instead of starting overlapping scans.
- The Logcat metadata limit now evicts a complete old PID history, keeping the index within 4,096 PIDs even when each PID has multiple snapshots.
- Normal quit now stops and reaps the ADB device monitor, cancels fallback polling and pending reconnects, and ignores late device refresh results so repeated launches do not accumulate orphaned `adb track-devices` processes.
- Annotation popover presentation and teardown now leave the SwiftUI update before changing native window focus. Key-window refreshes are coalesced and stale presentations cancelled, avoiding recursive show calls during tooltip/responder lookup.
- Annotation hints no longer overlap the first typed or IME-composed characters. Switching apps or fullscreen Spaces no longer commits/dismisses the annotation editor; clicking elsewhere in the same inspector still saves, with failures keeping the editor open.
- Failed review saves retain editor input and block project changes; quitting waits for in-flight saves. Screenshot/session writes no longer discard evidence before committing, corrupt history is reported instead of treated as empty, and source backfill preserves concurrent annotation edits.
- The embedded terminal no longer intermittently turns light in Dark mode. Native colors and the padding layer resolve against the terminal's effective appearance before conversion to RGB, including asynchronous color callbacks and appearance changes.
- Accepting native Logcat completion with Enter/Tab no longer immediately reopens its suggestion popup.
- Pressing Delete while the Logcat suggestion list is open now closes the list and deletes one character in the same press. Previously AppKit interpreted the first press only as "cancel completion", so nothing was deleted, and a dismissed list could leave completion stuck until the field lost focus.
- Logcat completion suggestions are field-scoped and come from the rows currently shown (most frequent first), falling back to recent device lines. Typing `tag:age:1h` no longer offers an unrelated `age:` preset, and `pid:`/`package:`/`process:` offer values that actually appear in the window.
- Non-selected apps can be matched by `package:` and `process:` when App Only is off; incomplete queries no longer silently disable filtering.
- Logcat Soft-Wrap sizes the message column to the available viewport, and existing table headers refresh when the interface language changes.
- The appearance preference is applied before the windows appear, so the embedded terminal starts with the right colors when the app appearance differs from the system.

## [0.5.0]

### Added
- Embedded terminal (SwiftTerm login shell) next to Logcat, with a draggable, remembered divider and the same `ANDROID_SERIAL` / `ADBY_*` variables as scripts.
- Collapsible task output drawer under the terminal.
- Quick device screenshot (⇧⌘S) to PNG plus clipboard.
- Page inspector window: control size and position in dp/px, color picking with color resource matching, spacing measurement, image resources, source search and read-only JDWP View-tree properties for debuggable apps.
- Design review annotations exported as Markdown/JSON for AI agents.
- Android Studio compatible Logcat query syntax, saved Base Rules and freeze mode.
- scrcpy window docking to the right screen edge.
- Local diagnostic logs and a diagnostic bundle export.
- Soft light/dark theme.

## [0.4.0]

### Added
- Event-driven device tracking with `adb track-devices -l` and an 8-second fallback.
- Sticky device selection: scripts, installs and Logcat never fail over to another device.
- Resume of Logcat and scrcpy sessions when the same device reconnects.
- Multi-process Logcat filtering by UID and process name; bounded, throttled log rendering.
