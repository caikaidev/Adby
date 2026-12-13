# Rune evaluation and borrowed ideas

Date: 2026-11-28
Status: evaluated, not migrated. Only the ideas below are implemented.

The AdbyRune ACP-first pilot (Rust `acp-core` and the `adby-acp-bridge`
transport) is discontinued as of 2026-12-13. The app launches the agent
directly again; the `ACPMessageTransport` seam stays so a future transport can
plug in without rewriting call sites.

## What Rune is

[Rune](https://github.com/anomalyco/rune) is a Rust, GPU-rendered native UI
framework (macOS, Windows, Linux, iOS, web) with its own renderer, text, layout
and springs. It is pre-release: consumers pin a `dev` git revision, must mirror
the same revision in `[patch.crates-io]` for nine crates, and the maintainers do
not accept pull requests. Every app can run headlessly: render to PNG, dump the
element tree, and drive it with scripted input.

## Verdict

Not a candidate for an incremental refactor. Adby is ~25k lines of macOS-only
SwiftUI/AppKit whose value is deep macOS integration: VideoToolbox H.264 mirror
(`MirrorSession`), SwiftTerm, `NSTextInputClient` Chinese input, native menus,
Finder and the filesystem. Rune has no equivalents for these and would require a
full rewrite, which is only justified if Windows/Linux becomes a product goal.

| Area | Adby | Rune | Migration cost |
| --- | --- | --- | --- |
| App UI | SwiftUI + AppKit, ~16.8k lines | own renderer and widgets | rewrite |
| Core orchestration | `AdbyCore`, ~7.5k lines | portable Rust | rewrite |
| ACP client | `AdbyAgentKit`, ~1.3k lines | portable Rust | rewrite |
| Mirror | AVSampleBufferDisplayLayer, trusted proxied H.264 | no video surface | build a pipeline |
| Terminal | SwiftTerm + PTY | no widget | new implementation |
| Text input | `NSTextInputClient` incl. CJK IME | unverified | must prove first |

## Borrowed (implemented)

1. **Deterministic tree oracle** — `SnapshotOracle` encodes a capture as
   byte-stable JSON (sorted keys, no timestamps, identity-based node keys).
2. **Tree diff** — `SnapshotDiff` reports added/removed/moved/resized/text and
   visibility changes with pixel thresholds and ignore rules. The inspector shows
   "Since Last Capture" for the same backend and page kind.
3. **Evidence export** — each captured page writes a `*.tree.json` sidecar; the
   agent package copies them under `trees/`. See [automation.md](automation.md).
4. **Explicit semantics over implicit hierarchy** — `ControlID` plus
   `SemanticRegistry`/`AppSemanticTree` give every automation-relevant control a
   stable identifier, role and label. The AppKit accessibility bridge only
   materializes under a live AX client, so the registry is the in-process source
   of truth; the modifier still sets the accessibility identifier for real clients.
5. **Named motion tokens** — `AdbyMotion` replaces ad-hoc durations and honors
   Reduce Motion.
6. **Dependency pinning discipline** — exact SwiftTerm requirement plus
   `ManifestPinTests`, which fails when the resolved lock disagrees with the
   manifest or a requirement starts floating again.

## Deliberately not borrowed

Own renderer, layout, text stack, `[patch.crates-io]` fan-out, pre-release
versioning. These are the bulk of a rewrite and bring no macOS benefit.

## Verification

```bash
swift build --disable-sandbox
swift test --disable-sandbox --filter 'SnapshotOracleTests|SnapshotDiffTests|MotionTests|SemanticIdentityTests|AppSemanticTreeTests|ManifestPinTests|AutomationScriptTests|AutomationRunnerTests|ReviewAgentPackagerTests'
```

Known-red baseline in this environment (unrelated, pre-existing): `ManagedProcess`
child-reaping and `SourceSearchPerformance` FSEvents assertions fail under the
sandboxed test runner; the UI suite can crash with signal 11 when it needs a
window server.
