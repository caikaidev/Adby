# Testing

## Compose capture and measurement

`swift test --filter 'ComposeCaptureModelTests|ComposeNavigationTests|ScreenshotContentBoundsTests|ScreenshotMotionDetectorTests|ReviewVerificationTests|DesignReviewTests|LocalizationTests'`
covers page classification (XML, Compose semantics, host only, mixed, unconfirmed),
bounds provenance, overlap/containment geometry, candidate hit order, screenshot
content estimation (including neighbour exclusion and PNG orientation), coarse
motion detection, compact labels, manual verification for accessibility/estimated
bounds, target metadata round-trips, and full zh-Hans coverage.

Compose pages do not expose layout padding/font/color data. The inspector labels
accessibility boxes and screenshot estimates and excludes them from automatic
verification. Native Views on mixed pages keep their JDWP properties.

Pure XML measurement, dialogs, clipping, font scaling, external displays and
Inspector timeout still need device checks. `./run.sh` followed by a capture is still required for any
interaction, export, or fix-verification claim.

### Compose to mixed navigation

Use a debuggable app with two Activities. The first shows a Compose card with
five child targets. The second shows the same card in a ComposeView between
two native labels. Run these steps in portrait and landscape.

1. Capture the first Activity with system bars visible. Expect **Compose semantics**
   and six selectable targets, including the card.
2. Keep that Activity on the back stack and open the second. Expect **Mixed XML
   and Compose**. Select both labels and the host using layout bounds. Check
   that all six accessibility targets belong to the foreground host. Cycle
   candidates where bounds overlap.
3. Go back and repeat twice without stopping the process. Check the page kind
   and targets after each transition. Compare with a cold start of the second
   Activity in the same orientation. All nine target rectangles should match.
4. From the first Activity, open three instances of the second without going
   back. Capture each one. Check that the six targets appear only under the
   visible host even when earlier instances share its title and bounds.

## Inspector spacing evidence

`swift test --filter 'SpacingEvidenceTests|ViewHierarchyDumpTests|PageInspectionTests|LocalizationTests'`
covers runtime margin versus padding, parent edge measurements, missing versus
zero properties, partial properties, signed overflow and accessibility-only nodes.
The inspector lists selected/target View properties separately from measured gaps,
including parent padding. It does not infer causality from matching values or
interpret Compose host View properties as modifier metadata. The copied summary
includes the same provenance warning. Box model `0` means zero; `?` means unknown.
Compose modifier inspection and automatic gap decomposition are not supported.

## Changes and workspace layout

Run `swift test --filter 'GitChangesTests|GitWorktreesTests|GitActionsTests|GitHooksTests|TerminalOutputDecoderTests|HookPromptDetectorTests|HookProcessTests|GitActionModelTests|ChangesWorkspaceTests|LocalizationTests'`
for the read-only Git reader, explicit commit/push actions, native Changes panel
and persistent workspace. Push tests use local disposable bare repositories,
including failing pre-push/pre-receive hooks; they never contact a hosted remote.
Missing-upstream coverage verifies same-name branch confirmation, cancellation
without writes, setting tracking only after successful push, and rejection of
ambiguous or changed targets. The default is `origin`, or the sole configured
remote. Multiple remotes without `origin` still require explicit terminal setup.
Fixture repositories isolate personal hooks and push options without overriding
the configured Git identity. The focused suite above passed all 40 tests after
this upstream change; no hosted push or full-app manual validation was performed.
`GitHooksTests` covers repository-scoped detection, non-executable hooks,
`/dev/null`, external `core.hooksPath` returning unknown without inspection,
external hook symlinks and linked worktrees. `TerminalOutputDecoderTests` and
`HookPromptDetectorTests` cover ANSI/OSC/CRLF, split UTF-8, authenticated URL
redaction, truncation, Y/N and credential prompts. `HookProcessTests` runs real
`pre-push`/`pre-commit` hooks in a PTY against local bare remotes: approval,
decline, stop, timeout and redaction. `GitActionModelTests` verifies the review
opens for a confirmed `pre-push`, approves in-app, sets upstream on a first push,
opens on demand for an external `core.hooksPath` without inspecting it, and keeps
the draft and selection when a commit hook is declined. `HookReviewViewTests`
hosts the native sheet while a real fixture hook waits for Y/N, asserts the
answer controls are enabled, and can capture `ADBY_HOOK_SCREENSHOT` for layout
review.
Geometry coverage includes terminal/changes/split modes, all Logcat dock and
visibility combinations, narrow/wide windows, split fallback and out-of-range
stored sizes. Per-project preferences restore the mode, split ratio and file-list
width without touching another project. The native pane test switches modes and
docking repeatedly and asserts pane identity survives. Inline-diff tests cover
per-checkout file/hunk restore, keyboard-adjacent navigation, the narrowed commit
scope and the full-screen transition. `BuildContextTests` verifies module mapping
into linked worktrees, missing-module fallback and the task target snapshot.
Selected-commit tests cover automatic staging of working-tree/untracked changes,
preservation of unchecked staged contents, unborn HEAD, deletion, literal
filenames, and safe file/directory replacement. Model tests cover synchronized
checkboxes and failure/retry; native mouse events click the actual SwiftUI
checkbox without opening the adjacent diff.
Full-screen diff tests dispatch the toolbar shortcut and native arrow/Escape
events, verify expanded content sizing without resizing the workspace, and cover
restore, failed entry, repeated requests, hiding and project-switch cleanup.
They substitute only the native Space transition to avoid changing the user's
desktop. Actual macOS full-screen animations and multi-display Spaces remain
manual acceptance items.

The full debug suite after this change ran 279 tests: 278 passed, one opt-in
Android-device test skipped, zero failures. Debug/release builds also passed.
Remaining manual checks are documented in [changes.md](changes.md). Live-device
Logcat, macOS 14/15 and manual mouse-drag/focus acceptance are not claimed.

## Unit and integration tests

```bash
swift test
swift build
```

Inside a sandboxed agent shell SwiftPM's manifest sandbox fails (`sandbox_apply:
Operation not permitted`); add `--disable-sandbox` to both commands there. Some
window-server and process-reaping tests are also environment-sensitive and stay
red in that shell; they are not evidence about the app.

Automation and determinism suites:

```bash
swift test --disable-sandbox --filter 'ManifestPinTests|MotionTests|SemanticIdentityTests|SnapshotOracleTests|SnapshotDiffTests|AppSemanticTreeTests|PageInspectorDiffTests|AutomationScriptTests|AutomationRunnerTests|ReviewAgentPackagerTests'
```

`SnapshotOracleTests` asserts byte-identical encoding across capture metadata and
identity-based keys; `SnapshotDiffTests` covers movement/resize thresholds, text
and visibility changes, hidden nodes, window matching and ignore rules;
`AutomationScriptTests` rejects unknown fields, unsafe output names, non-ASCII
typing and incomplete assertions; `AutomationRunnerTests` runs a scenario against
a fake driver and checks evidence files, stop-on-failure and exit codes;
`ManifestPinTests` keeps the resolved lock pinned to the manifest. A real-device
scenario also passed end to end (capture, two oracle exports, assertions, tap,
ASCII text, re-capture); see the note at the end of
[automation.md](automation.md). UI tests that click fixed coordinates and tests
that write a pasteboard are environment-sensitive: both fail in a sandboxed agent
shell while the same code path is covered elsewhere.

Drive CLI:

```bash
swift test --disable-sandbox --filter Drive     # parser, aliases, wire, client, entrypoint
./drive-acceptance.sh                           # live A–N against an isolated HOME
```

`DriveProtocolTests` covers parser rejections, alias persistence, the on-the-wire
byte shape, the 60-second result cache and a real socket round trip against a
fake server. `DriveEntrypointTests` keeps a mistyped subcommand from launching
the GUI. `drive-acceptance.sh` copies the debug build to `/tmp/adby-accept/AdbyAcceptance`
and starts it with `HOME` and `CFFIXED_USER_HOME` under `/tmp/adby-accept`, so a
running Adby instance, its socket and its `UserDefaults` domain are untouched
(a separate process name gives the acceptance build its own domain, and the
script fails if `adby-accept` strings appear in the real `Adby` domain). It
checks pages, tabs, `--wait exit`/`capture`, idempotent retries, exit codes,
logcat/mirror routes, the symlinked invocation and auto-launch. Cases that need
a shell cannot run in the sandboxed agent shell: `fork` fails with `EPERM` there.

## Inspect mode review workflow

`swift test --filter 'DesignReviewTests|ReviewRepositoryTests|ReviewEditorInteractionTests|ReviewImageMemoryTests|LocalizationTests|KeyboardShortcutsTests'`
checks the inspect-mode launch path with isolated preferences and storage, including that
inspect mode only closes once the open annotation is saved.
Repeated launches start distinct blank reviews without adding history entries.
Tests switch to an earlier review and back, copy to a private pasteboard with
real PNG exports, and verify that a failed save retains the draft for retry.
Markdown keeps verification instructions but omits statuses and write-back;
legacy fields still round-trip in JSON. The workflow tests do not require a device.
Native component tests click **Copy Review** in a 380 pt sidebar and hold a
source-evidence save open while committing marked text in the editor. The title
test changes the input while an earlier debounced save is in flight.
In a six-page, 1440 × 3200 px clipboard fixture, the observed longest main-actor
gap fell from 667 ms to 10 ms; total export time stayed around 0.66 s.
This measures event-loop responsiveness, not macOS full-screen compositing.
`swift test --filter InspectorAnnotationRefreshTests` clicks **Refresh Page** in
a native fixture backed by a fake ADB. It checks that the first draft is saved,
the annotation mode and review are retained, and both pages copy together.

## Source search, preview and mapping acceptance

See [source search](sources.md) for scope, limits and editor configuration.

```bash
swift test --filter 'ProjectSourcesTests|SourceSearchPerformanceTests|SourceBrowserTests|SourcePreviewTests|KeyboardShortcutsTests|ResourceLifecycleTests|LocalizationTests'
swift build -c release
swift test -c release --filter 'ProjectSourcesTests|SourceSearchPerformanceTests|SourceBrowserTests|SourcePreviewTests|KeyboardShortcutsTests|ResourceLifecycleTests|LocalizationTests'
# Opt in only with a device you intend to inspect. This reads its current page.
ADBY_SOURCE_DEVICE='<adb serial>' swift test --filter SourceDeviceTests
```

Added coverage includes:

- Old shortcut migration, intentionally cleared bindings, persistence and ⌘O conflicts.
- Four/five-character content threshold, literal punctuation, short internal
  lookup and unrestricted filename search.
- Native key events reach the search field without a click on first open, on an
  explicit search request from the preview and after close/reopen. Opening a source
  preview does not steal focus. A narrow-list fixture shows filename and content
  matches together to verify that only filename results change layout.
- Git and non-Git projects, tracked/untracked files, nested ignore negation,
  ignore changes, same-size source edits, nested repositories, extra roots,
  additions/deletions/renames, and Unicode/space/colon/newline paths.
- Fast matching compared directly with the original split/Character algorithm:
  canonical Unicode equivalents, combining marks, emoji graphemes, CRLF,
  multiline/empty queries, repeated hits, preview length and result-cap boundaries.
- Actual macOS filesystem-event invalidation and manifest reuse, literal Git
  pathspecs, separate Git metadata, external config includes and global ignores
  (in a child process with isolated Git settings). Lost-event flags require a
  full scan; cancellation during a refresh leaves the next request recoverable.
  Root symlink retargeting and external ignore edits that preserve file size,
  inode and modification time also invalidate the manifest.
- Ordered cumulative batches and cancellation inside the batch callback. Native
  windows exercise partial results before completion, then a short/new query,
  project change, close/reopen and protection against late batches after completion.
- XML ids across modules/variants, multiline includes, code references, Compose
  text/string-resource/tag/entry/function candidates and insufficient clues.
- Binary/symlink rejection, the exact 1 MiB boundary, pathological line/line-count
  guards, UTF-16 hit-line selection, and the 256 KiB highlight boundary.
- Real, background native source windows: rapid close/reopen, repeated searches,
  project changes, stale-result isolation, read-only selection, native copy to a
  private pasteboard, line rulers and the native Find bar. These are component
  tests with synthetic source files, not an end-to-end launch of the application.
- Actual cancellation of a blocked local JDWP socket and the existing managed
  process/exit/owner-isolation tests. Capture cancellation leaves annotation
  persistence independent.

Connected-device validation on an Android 16 device used the production
inspector model: cancel a capture, immediately recapture, assert screenshot and
layout, and compare ADB forwards before/after cleanup. The observed backend was
**JDWP View tree**, with **301 visible nodes** in the latest full runs. Device screenshots were kept only
in memory/temporary test storage, not added to the repository. This validates
real capture and cleanup, **not** source-mapping accuracy for that installed app:
its source was not the temporary test project.

The installed Adby was already running and was not stopped or replaced.
Full-app keyboard dispatch and the combined actual-window/device-to-source
workflow therefore remain manual acceptance items. Live accessibility fallback,
external editor line positioning, light/dark appearance and older macOS versions
were not verified end to end. Default `swift test` skips the opt-in device test;
the explicit device-enabled run does not skip it.

Validation on arm64 macOS: **236 tests passed in both debug and release** with
the device test explicitly enabled, and the release build passed. A
fresh-process native-view probe measured roughly
0.33 s for the first 1 MiB preview and 0.12 s for the 256 KiB, 32,768-token
highlighted preview; latest release-suite measurements were 0.13 s and 0.08 s.
These are fixture observations, not a whole-application latency guarantee.

The native source-window component test renders **synthetic code and a
disposable `/tmp` project**; it is not a device screenshot or full-app
acceptance. Set a path to save its component render:

```bash
ADBY_SOURCE_PREVIEW_SCREENSHOT="/tmp/source-preview.png" \
  swift test --filter SourceBrowserTests.testNativePreviewReadOnlySelectionJumpFindAndCopy
```

### Search performance checks

Paired standalone probes linked against the original and delivered release
`AdbyCore` ran on the same Android project, **6,996 files** in every final sample.
Each query used three fresh processes per version; each optimized process also
ran two subsequent queries with the shared manifest. OS filesystem caches were
not cleared. The table shows medians and **excludes the unchanged 250 ms debounce,
window rendering and build time**. First-query numbers include manifest setup.

| Query | Before | After, first query | After, subsequent queries |
|---|---:|---:|---:|
| Absent literal, full scan | 2.178 s | 1.000 s | 0.642 s |
| `android`, 300-hit cap | 0.312 s | 0.283 s | 0.0125 s |

The absent-literal runs skipped the same 840 files. Their observed before/first/
subsequent ranges were 2.117–2.668 s, 0.899–1.087 s and 0.584–0.707 s. For
`android`, the corresponding ranges were 0.310–0.316 s, 0.2825–0.2849 s and
0.0123–0.0131 s. Its first worker batch arrived at medians of 0.271 s initially
and 0.00073 s with a reusable manifest; these are **not** on-screen latencies.
File/ignore changes require event synchronization and partial/full refreshes,
so repeated-query timings are not a fixed latency guarantee.

After timing each process, an independent original split/Character matcher
checked final hit paths, line numbers, previews, skips and truncation. Every
comparison agreed. Source contents were read again for every query; only paths
and policy metadata were cached. Public fixtures/logs contain no project source
or private project path.

The progressive-results test uses only synthetic Kotlin in a disposable `/tmp`
root and writes a component render when a path is supplied:

```bash
ADBY_SOURCE_PROGRESS_SCREENSHOT="/tmp/source-progress.png" \
  swift test -c release --filter SourceBrowserTests.testProgressiveResultsThenNewQueryProjectChangeAndClose
```

Manual checklist:

1. ⌘O opens/focuses one source window. Clear/rebind it and restart; the clear persists.
2. Search four then five characters in the unified search; search a one-character
   filename. Verify filename-only, content-only and overlapping matches, with no
   duplicate filename entry when content matches. Modify an ignore rule,
   add/rename/delete a source, then Refresh.
3. Click source/color/layout hits in the inspector; confirm the correct file and
   line, copy selection/path, use ⌘F for one character and reveal in Finder.
4. Configure an installed editor's argument array and verify its actual line
   positioning. Remove the configuration and confirm generic opening makes no
   line-position promise.
5. Rapidly close/reopen during capture/search/load, switch projects and quit.
   Confirm no old results return, no owned forward remains, and annotation saves,
   Logcat, mirroring and scripts retain their independent lifecycles.
6. On matching XML and Compose sample apps, compare candidate evidence to their
   real source. Duplicate resource names must retain module/variant ambiguity;
   an unavailable Compose tag/definition must not become a confirmed mapping.

`AdbyCore` isolates parsing and decision logic, with native macOS process and filesystem-event support. Tests cover device/package/UID parsing, device-wide PID attribution, shared UIDs, PID reuse and app restart fixtures, Logcat timestamps, the unified filter pipeline, query parsing and Base Rules, bounded UTF-8 stream buffering, page-inspection parsers, design review export, localization, and diagnostics.

The Logcat query suite includes table-driven official-style examples for implicit AND/OR, explicit precedence, negation, regex, exact matching, `level`, `age`, `is`, `name`, Unicode, incomplete input, and malformed input. Integration fixtures verify non-selected package/process matching with App Only off, main/child processes, shared-UID disambiguation, and App/level/query/Base Rule stacking.

`AdbyUITests` covers AppKit table width calculations across viewport sizes, existing column-title localization, and isolated history/favorite persistence, deletion, deduplication, ordering, and capacity. Completion tests cover preview/final insertion, cancellation of queued reopening, subsequent typing, explicit completion, and Enter submission sequencing. Font tests exercise every supported size (9–28 pt), regular/system-event cells, row heights, wrapped-height cache invalidation, preference persistence, and invalid settings. Focus tests verify full selection on a new request without stealing selection on ordinary updates. These component tests do not replace end-to-end keyboard or scrolling checks.

## Device monitor lifecycle

`swift test --filter DeviceMonitorLifecycleTests` uses a local `adb` executable (and skips
when unavailable). It checks repeated/idempotent shutdown, the application termination
notification, shutdown during the reconnect delay, and the eight-second polling boundary.
It identifies only device monitors parented by the test runner and cleans those up even
when an assertion fails. It does not stop the shared ADB server or other applications' clients.
The shutdown check requires the monitor to be reaped before returning, not merely signalled.
These tests cover normal quit, not forced termination or crashes, and do not validate
macOS-managed AutoFill XPC service lifetimes.

## Resource lifecycle and cache regression

`ManagedProcessTests`, `LatestWorkQueueTests`, and `ResourceLifecycleTests`
cover TERM-resistant commands, inherited output pipes after a parent exits,
output limits, process-owner isolation, script-child cleanup on shutdown,
lock release/reacquisition, superseded/pending searches, and 100 rapid node
selections through the real inspector search path. They use synthetic commands
and temporary project roots, not device-side scripts.

`ReviewImageMemoryTests` covers LRU eviction, twelve 1440×3200 screenshot
annotations, thumbnails no larger than 168×128 pixels, crop coordinates,
original-resolution PNG export, and a synthetic SwiftUI review-list render.
The decoded thumbnail cache has a 32 MiB budget. `ReviewRepositoryTests`
checks the eight-session cache, lightweight history summaries, and rejection of
stale writers after eviction/reopen. Eviction discards only in-memory undo;
saved sessions and screenshots remain on disk. `LogcatPipelineTests` fills
4,096 PIDs with 32 snapshots each before adding new PIDs and checks the PID cap.

Validation on arm64 macOS: **207 tests passed**, zero failures; release build
passed. Fresh-process probes using the same twelve synthetic screenshots
measured 27 MiB initial RSS, 33 MiB highest sampled RSS and 33 MiB retained RSS,
versus 27/495/459 MiB before the thumbnail fix. Thumbnails were 58×128 pixels
instead of 1440×3200. A TERM-ignoring command with a 0.1-second deadline returned
in 0.38 seconds including launch/cleanup (previously 2.08 seconds), with timeout
status 124. A 16 MiB script-output probe retained a 100,000-character console
and stayed at 13 MiB RSS, unchanged from the baseline.

An isolated-home release-app smoke test verified sequential and simultaneous
duplicate launches leave one app, one monitor and one terminal shell. Normal
quit reaped all recorded children; a forced-death/restart test reacquired the
instance lock. Forced-death fixture children were cleaned explicitly by the
test, not by the dead app. Idle physical footprint was 50.9 MiB (51.6 MiB peak);
this is not the same metric as RSS and is not a whole-app memory guarantee.

Limits: normal shutdown cannot run after SIGKILL or a crash, independently
daemonized process groups are not owned, and old builds without the instance
lock can still coexist. The shared ADB server and other apps' processes are
not cleanup targets. Live mirror/Logcat device workflows, system AutoFill and
ThemeWidget lifetimes, and sustained high-load UI performance still require
separate manual acceptance. The installed `/Applications/Adby.app` was not
replaced during validation.

## Logcat acceptance checklist

1. Start Logcat and confirm rows appear in Standard format. Switch Compact, toggle each optional column, and verify the settings survive relaunch.
2. Type a query and use **Ctrl+Space**. Complete a field, level, `package:mine`, discovered package/process/tag, a PID from the visible rows, and a history query using arrows and Tab/Enter; dismiss with Escape. Confirm suggestions follow the field (`tag:` lists tags only) and come from the rows on screen. Type e.g. `tag:`, open the list, and press **Delete**: the list closes and exactly one character disappears without the list reopening; retyping reopens it.
3. Submit queries with Enter. Star one, restart Adby, and confirm favorites sort first and persist. Delete another. Verify `name:Network` changes only its history title. Confirm Base Rules remain separate.
4. Type `tag:` and then an invalid regex. Both states must retain the last valid result and show an inline warning/error. Clear the query without losing editor focus.
5. Toggle App Only off and query `package:` / `process:` for a non-selected app. Check main/child process filtering and `level:W` combined with a query and Base Rules.
6. Stop and restart the selected app. Confirm `PROCESS ENDED` and `PROCESS STARTED`, new PID discovery, and unchanged attribution of old rows.
7. Select a row and scroll up while logs arrive. The viewport must stay put. Click **Scroll to Bottom** to resume following.
8. Pause a busy stream. Edit filters against the stable snapshot, check the new-entry count, then Resume. Restart Logcat and Clear independently.
9. Right-click rows to copy line/message/all results and add/exclude Tag, Package, and PID. Export and verify the file contains all filtered rows.
10. Enable Soft-Wrap with long Unicode/multiline messages, check dynamic heights and horizontal scrolling with wrap off, and repeat in Light/Dark and English/简体中文.
11. Change Font Size in table settings, verify regular/system-event rows and wrapping at both bounds, relaunch, and restore the default. Terminal text size must remain independent.
12. From the terminal, table, and query field, press **⌘F**. Verify the query receives focus and its entire text is selected; normal log updates must not move focus.

## Performance and bounded-memory check

Use the 50,000-entry synthetic fixture/test to exercise filtering and confirm there is no 600-row cap. Then select the 50,000 buffer on a real high-load device:

- measure query typing, filter updates, scrolling, selection, and Soft-Wrap while ADB is active;
- verify only visible table row views are created and memory remains bounded by the configured buffer;
- pause while scrolled upward and verify incoming entries do not change the position;
- check the 250 ms batch update behavior and the high-volume dropped counter;
- type into the query field with completion open and verify suggestions stay responsive: they are built on demand from at most the last 500 visible rows, and the device-wide fallback vocabulary is rebuilt once per 250 ms batch from the last 2,000 lines;
- copy/export a result larger than 600 rows.

Adby is not a lossless archive. Use direct `adb logcat` capture when every device line must be retained.

## General regression checklist

### Custom keyboard shortcuts

`KeyboardShortcutsTests` covers persistence, clearing/defaults, duplicate/reserved bindings,
corrupt settings, recording/cancellation, active-app and key-window guards, modal blocking,
repeat suppression, disabled/missing actions, focus-loss notification cancellation and
inactive-app rejection through an installed AppKit local-event monitor. Active dispatch
uses explicit simulated focus state; the SwiftPM test host does not activate a real app.

Manual checks: open Adby → Keyboard Shortcuts… (⌘,), record Build, Build & Install,
Screenshot, Inspect and Mirror bindings. Trigger each from the terminal and Logcat;
check device/project availability and running-action guards. Switch focus to another
application and confirm no Adby action runs. Return to Adby, rebind and clear a
shortcut, then relaunch to verify persistence. Check English/Chinese and recording cancellation
on Escape, window closure and focus loss. Real-device workflows and external-app keyboard
delivery still require these manual checks.

### Screenshot preview

The preview's Refresh button (⌘R) replaces the image in place after device navigation.
Refresh failures retain the previous image; closing during refresh ignores late results.
Component tests cover replacement, latest-image exports, failure/retry and dismissal.
Manually verify capture → navigate on the device → Refresh without closing the preview,
including the progress indicator, disabled repeat/copy/save actions and reset export feedback.

`ScreenshotTests` covers in-memory capture completion without clipboard changes, PNG validation,
portrait/landscape preview rendering, explicit PNG-only copy, byte-for-byte save, failed-save
retention, dismissal, and repeated captures. Fixtures use synthetic pixels and an isolated clipboard.

Manual device checks: capture with the toolbar and ⇧⌘S from the terminal; confirm the preview opens
and Downloads stays unchanged. Copy and paste into a chat editor, cancel Save, save a PNG, and
close with Done/Escape. Confirm the preview persists until closed, saving does not reduce resolution,
and the next capture works. Also check a disconnected device and English/Chinese, Light/Dark.
Native save-dialog interaction and real-device capture are not covered by the component tests.

1. Select a project; verify its restored package and actions. With a terminal command running, switch projects and confirm the existing shell is retained and marked **Changed**.
2. Show the mirror column, test input, take a screenshot, and run the real build/install action.
3. Disconnect the selected device: its selection and old logs remain, device-bound processes stop, and no other device is selected. Reconnect and verify resume.
4. Switch System / Light / Dark and System Language / English / 简体中文 without restarting. Check table colors, completion, history, context menus, and Base Rule names.
5. On macOS 13–15 check the flat-panel fallback; on macOS 26+ check safe-area chrome. Also test Reduce Transparency and Increase Contrast.

## Mirror column

`MirrorProtocolTests` checks the demuxer against arbitrary chunking, partial packets,
session (rotation) packets and config packets, and the control-message bytes against the
vectors in scrcpy v4.1's `app/tests/test_control_msg_serialize.c` (including SET_CLIPBOARD,
used to paste non-ASCII text). `MirrorGeometryTests`
covers scaled video, letterbox on both axes and rotation; `ScrcpyServerTests` checks the
bundled server's SHA-256 and the server arguments. `MirrorLayoutTests` covers the column in
live and inspect mode, terminal reserves and stored-width clamping.

`ADBY_MIRROR_DEVICE=<serial> swift test --filter MirrorDeviceTests` opts into a real-device
session through the production code without sending input: it waits for the first frame,
checks the forward is removed once connected, then stops and checks that the device server
exits and `adb forward --list` is back to its baseline.
Adding `ADBY_MIRROR_INPUT=1` also runs `testControlChannelInjectsKeys`, which opens Settings
and sends BACK through the session's control socket; it changes the foreground app.

Manual checks: show the column, then click, drag, scroll (wheel and trackpad), type ASCII
and Chinese (Pinyin), use Return/Delete/arrows and right-click Back. Rotate the device. Unplug
and replug the cable. Enter inspect mode, capture, select, pick a color, annotate, refresh,
then Esc back to live video. Switch devices and quit, then check `adb forward --list` and
`ps` for leftover `adb shell … scrcpy` processes.

## Scope

Multiple Logcat tabs, split Logcat panes, and independent per-device sessions are not part of this iteration and do not need acceptance coverage.

## Terminal appearance regression

Component tests cover fixed sRGB terminal colors, asynchronous color callbacks,
background padding under an opposite drawing appearance, repeated Light/Dark/System
changes, host recreation, focus and font changes, and an unchanged running shell PID.
Also verify a fresh Dark launch and live appearance switching manually.

## Reporting validation

Use a disposable sample project and synthetic device/app data. Record the tested
commit, toolchain, test count, failures, and any manual scenarios that were not run.
Do not include personal session histories, real identifiers, private project names,
or raw captures. Automated component tests do not establish full live-device UI,
keyboard, scrolling, reconnect, or 50,000-row latency and memory acceptance.

## Design review storage and save protection

T00–T03 automated validation: Swift 6.3.3 on arm64 macOS, **136 tests passed**,
zero failures; `swift build` passed. The baseline was 111 tests. New tests use
temporary storage roots, synthetic `com.example` data and isolated preferences;
they do not open real saved reviews or start ADB monitoring.

`ReviewWorkspaceTests` covers old-schema optional metadata, unknown legacy capture
intervals, multiple pages/devices and normalized project paths.
`ReviewRepositoryTests` covers project isolation/relocation, corrupt history,
missing images, transactional image/manifest failures, stale and concurrent
writes, editor/source-backfill overlap, retained input and retry, empty existing
annotations, cancellation, title flushing, project preference/terminal-environment
protection, session transitions, stable-ID undo, restart recovery, failed deletion,
and termination while a commit is blocked.

The save-error check is an **isolated NSHostingView component render with
synthetic input and an illustrative save error**, not a live device or
end-to-end capture. To save the component render:

```bash
ADBY_REVIEW_FIXTURE_SCREENSHOT="/tmp/design-review-save-error.png" \
  swift test --filter ReviewRepositoryTests.testEditorFailureStateRendersWithRetainedInput
```

Still required for manual acceptance, not run in this batch:

1. On a disposable Android project/device, edit and click outside, use ⌘↩, then
   separately use Esc. Confirm save and cancel behavior through actual events.
2. Use an isolated review directory with injected write failure. Confirm the
   popover/sheet retains input, reports the error and retries without duplicates.
3. Confirm page/session deletion dialogs and undo controls with mouse and keyboard.
4. Close/reopen the inspector and close the last window with a pending edit.
   Confirm a failed quit reopens the inspector and can be recovered from.
5. Switch projects while the terminal has a running job. Confirm the existing
   shell behavior and **Changed** indication are unchanged.
6. Repeat in English/简体中文, Light/Dark, and macOS 13–15/26+.

Historical-page canvas navigation, precise screenshot/layout capture intervals
and evidence-conflict handling remain separate T04–T06 work. No MCP or publication
snapshot behavior is implemented or claimed by these tests.

### Fragment export follow-up

The complete suite now has **144 passing tests**; `swift build` passes.
The eight added tests cover nested/sibling Fragments, tags/root Views, both
measurement endpoints, unknown versus empty reads, Chinese output, legacy
compatibility/JSON round trips, saving names without source matches, late
ownership updates across editor/source changes, restart persistence and retry
after a failed Fragment write. The missing-source-match case failed before the
fix and passes afterwards.

Live-device Fragment collection and clipboard interaction have not been run in
this follow-up. Check a disposable page with nested and sibling Fragments, copy
before/after reading completes, and verify names, tags, nesting and ownership
against the displayed page. Hidden tabs must not appear as visible Fragments.

### Annotation input and popover follow-up

The complete suite now has **152 passing tests**, zero failures; `swift build`
passes. Eight `ReviewEditorInteractionTests` cover:

- one editable multiline control, with no type/severity/status/expectation inputs;
- editing through the native text control without changing legacy metadata or
  automatically collected evidence, including persistence after reopening;
- first committed character and first Chinese IME marked-text frame;
- application/key-window/Space notifications and rebuilding the popover anchor
  without committing or cancelling the shared draft;
- inspector-local versus unrelated-window clicks, explicit cancellation,
  failed outside-click saves and retry without duplicates;
- actual window-close notification saving a sheet without a live screenshot.

The IME overlap was reproduced in an isolated native component screenshot.
The same pixel check found 4,727 differing pixels in the empty tail of the first
text line before the fix and zero afterwards. It compares the first composition
frame with the blank tail after committing, excluding entered glyphs and caret.

The IME check writes a **synthetic NSHostingView component render**, not a live
device capture:

```bash
ADBY_EDITOR_INPUT_SCREENSHOT="/tmp/design-review-ime.png" \
  swift test --filter ReviewEditorInteractionTests.testFirstMarkedTextDoesNotOverlapPlaceholder
```

Both fixture image exporters remove text and EXIF metadata. The save-error
fixture above has also been regenerated with the simplified editor.

Notification tests do **not** establish real fullscreen/Space-switch acceptance.
Still manually check switching to another fullscreen app and back while typing
Chinese, including an uncommitted candidate, then inspector-local outside click,
⌘↩ and Esc. No real desktop Space switch, live-device capture, or end-to-end
keyboard shortcut test was performed in this follow-up.

### Popover crash follow-up

A reported release SIGSEGV occurred in SwiftUI tooltip/responder lookup and
Observation while a mouse click changed key-window state. The app previously
showed/closed its native popover synchronously inside representable updates and
key-window callbacks. A recording-popover regression reproduced recursive show
calls and synchronous focus-changing teardown before the fix. This is evidence
for the lifecycle defect, not reproduction of the exact reported invalid-memory
access.

Presentation now runs on the next main-queue turn, coalesces repeated requests,
and ignores queued work from a disconnected anchor. Native teardown is deferred
as well; positioning is updated only for an already-shown popover and only when
the rectangle changes.

Three added tests cover lifecycle ordering/reentry, cancelled queued presentation,
and a real NSPopover opened, focused, typed into and closed three times. The
native test uses synthetic data and a background parent window without activating
the app; it skips if no desktop Space is available. It does not replay a physical
mouse click in the full app or switch the user's fullscreen Space. Recheck the
original open-annotation/click-input sequence with `./run.sh`.

Validation: **155 tests pass in both debug and release**, with no skipped tests;
`swift build -c release` passes. No tooltip warning or crash
appeared in the native popover test. The first release run exposed two existing
test fixtures whose weak-parent trees were released early by optimization.
Both fixtures now explicitly retain their roots through the assertions; expected
outputs and production tree ownership were not changed.
