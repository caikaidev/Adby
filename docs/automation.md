# Automation: tree oracles, diffs and headless scenarios

Three related pieces make Adby's output machine-checkable instead of
screenshot-only. None of them changes what the app does; they change what it can
prove.

## 1. Tree oracle (`SnapshotOracle`)

Every inspector capture can be encoded as a deterministic JSON document:

```json
{
  "capture": {
    "backend": "JDWP View tree",
    "pageKind": "xml",
    "boundsKind": "layout",
    "boundsCompleteness": "full",
    "captureStability": "stable",
    "coordinateSpace": { "width": 1080, "height": 2340, "density": 420 },
    "windowCount": 1,
    "nodeCount": 214,
    "visibleNodeCount": 187
  },
  "schemaVersion": 1,
  "windows": [
    {
      "index": 0,
      "title": "HomeActivity",
      "type": "APPLICATION",
      "layer": 0,
      "nodes": [
        {
          "className": "android.widget.FrameLayout",
          "depth": 0,
          "key": "id:root",
          "path": "0",
          "resourceID": "com.app:id/root",
          "text": "",
          "contentDescription": "",
          "sourceTag": "",
          "hidden": false,
          "visible": true,
          "bounds": { "x": 0, "y": 0, "width": 1080, "height": 2340 }
        }
      ]
    }
  ]
}
```

Guarantees:

- **Byte-stable**: keys are sorted, no timestamps, capture ids, `identityHashCode`
  or raw ViewDebug properties are included. Two encodes of the same capture are
  identical.
- **Identity first**: a node key is `id:<idName>`, then `tag:`, then `cd:`, then
  `text:` (clipped), then `class:<name>@<path>` for anonymous containers.
  Duplicate keys get `~2`, `~3` in tree order.
- **Bounds are screen px**; density lives in `capture.coordinateSpace`. There is
  no dp field because converting without provenance hides which unit was measured.
- `capture.backend` is a display label in the current UI language (for example
  `JDWP View tree` / `JDWP View 树`); `capture.pageKind` is the stable axis. Diff
  compares the label verbatim, so compare scenarios in one language.
- `path` is the child-index path from the window root and is informational; do not
  match on it, match on `key`.

Sidecars: a captured design-review page stores `tree.json` next to its screenshot
(`<pageID>.tree.json`, recorded in `Page.treeFile`). The agent package copies them
to `trees/<pageID>.tree.json` verbatim.

## 2. Tree diff (`SnapshotDiff`)

`SnapshotDiff.compare(before, after, options:)` matches nodes by key inside a
window matched by `type|title` (with an occurrence suffix), and reports:

| Kind | Meaning |
| --- | --- |
| `added` / `removed` | key present on only one side |
| `moved` | origin moved more than `movementThresholdPx` (default 2) |
| `resized` | width or height changed more than `sizeThresholdPx` (default 2) |
| `textChanged` | text differs, `compareText` (default true) |
| `visibilityChanged` | hidden/visible flipped, `compareState` (default true) |

`ignoredKeyPrefixes` (e.g. `["text:"]`) suppresses ticking labels. Hidden nodes
are excluded unless `includeHidden`. The inspector shows the result as
"Since Last Capture"; it is only computed when backend and page kind match, and
it is not an annotation.

Diff is geometry and text, **not causes**: a margin change and a text change can
produce the same moved rectangle. Do not infer padding from it.

## 3. Headless scenarios (`AutomationScript` + `AutomationRunner`)

A scenario is validated JSON. Unknown fields and actions are rejected, so a typo
cannot silently skip a step. There is no shell, no network and no arbitrary path.

```json
{
  "schemaVersion": 1,
  "name": "home-smoke",
  "steps": [
    { "action": "capture", "output": "01-home.png" },
    { "action": "dumpTree", "output": "01-home.json" },
    { "action": "tap", "x": 540, "y": 1200 },
    { "action": "swipe", "x": 540, "y": 1600, "toX": 540, "toY": 600, "durationMs": 300 },
    { "action": "type", "text": "hello" },
    { "action": "waitFor", "durationMs": 500 },
    { "action": "assertExists", "resourceID": "com.app:id/title", "timeoutMs": 3000 },
    { "action": "assertBounds", "resourceID": "com.app:id/title", "minWidth": 100, "maxHeight": 200 }
  ]
}
```

Rules:

- 1…200 steps, `schemaVersion` 1, non-empty `name`.
- `capture` / `dumpTree` accept an optional `output` that must be a plain file
  name ending in `.png` / `.json` (no separators, no `..`, no hidden files).
  Defaults are `NN-capture.png` / `NN-tree.json`.
- `tap` needs `x`,`y`; `swipe` needs `x`,`y`,`toX`,`toY` and an optional
  `durationMs` in 50…5000. Coordinates are **device pixels**, the same space as
  tree bounds (0…200000); the runner scales them into the mirror's video stream,
  which may be smaller than the screenshot. Do not pre-scale coordinates.
- `type` accepts ASCII only (the device keyboard map rejects other characters) and
  at most `MirrorProtocol.injectTextMaxLength` bytes.
- `waitFor` needs `durationMs` in 1…60000.
- `assertExists` needs `resourceID` or `text`; `assertBounds` needs `resourceID`
  and at least one of `minWidth`/`minHeight`/`maxWidth`/`maxHeight`.
- Assertions re-capture while polling for `timeoutMs` (default 2000); the first
  failing step stops the run so later taps cannot act on an unexpected screen.

Running:

```bash
ADBY_AUTOMATION=/abs/smoke.json \
ADBY_AUTOMATION_OUT=/abs/out \
ADBY_PROJECT_DIR=/abs/android-project \
ADBY_DEVICE_SERIAL=emulator-5554 \
./run.sh
```

- `ADBY_AUTOMATION` is honored only in a debug build. A release build needs the
  explicit `ADBY_AUTOMATION_ALLOW_RELEASE=1` escape hatch for local use.
- `ADBY_AUTOMATION_OUT` defaults to
  `~/Library/Application Support/Adby/Automation/<script>-<timestamp>`.
- `ADBY_PROJECT_DIR` / `ADBY_DEVICE_SERIAL` seed selection when the saved
  preferences point elsewhere; the runner waits up to 30 s for the device to
  become ready.
- Input steps need the mirror running (video size known) and a capture step
  needs a ready device and a selected project; otherwise the run exits with the
  environment code.

Exit codes (`AutomationScript.ExitCode`):

| Code | Meaning |
| --- | --- |
| 0 | every step passed |
| 2 | an assertion failed |
| 3 | environment missing (device, project, tree, mirror, capture) |
| 4 | invalid script |

Output folder:

```text
result.json           # name, status, exitCode, steps[{index, action, status, detail}]
01-home.png           # capture evidence
01-home.json          # SnapshotOracle document
```

A passing scenario proves only what it asserted. It does not prove untested
interaction, that screenshots and layout come from the same frame, or anything
about manual review.

Real-device check (2026-11-28, Pixel-class device, API 36): a scenario
captured twice, exported both oracles, asserted `RichEditText` existence and
942×144 px bounds, tapped its center, typed `adby`, and asserted the text
appeared in the second tree. Exit 0, both PNGs present and different. This is a
single-device smoke check, not a claim about every device, IME or animation.

## 4. Host semantics (`ControlID`, `SemanticRegistry`, `AppSemanticTree`)

Controls that automation or UI tests address carry a stable `ControlID`
(`toolbar.mirror`, `logcat.freeze`, …). `semanticControl(...)` registers the
identifier, role, localized label and an optional explicit `enabled`, and still
sets the accessibility identifier. `AppSemanticTree.capture(scope:)` returns the
tree ordered top-to-bottom then left-to-right, so tests can assert presence,
order, role and enabled state without coordinates.

The AppKit accessibility bridge is not used: it stays empty until an AX client
(VoiceOver, XCUITest) attaches, which never happens in tests or headless runs.
`enabled` is only reported when a call site passes it explicitly; `nil` means
"not declared", not "enabled".

To address the app's own controls in a scenario today, use the registry from a
test; device-side steps address the Android tree.
