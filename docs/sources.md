# Source search and read-only preview

Press **⌘O**, use the toolbar's source-search button, or choose **Device → Source Search**.
The same window is reused, and its search field gets focus so you can type immediately.
Configure or clear the binding in
**Adby → Keyboard Shortcuts…**. Migration adds ⌘O to old shortcut settings without
restoring bindings the user previously cleared. Once cleared, ⌘O stays unbound.

## File scope and search

The project directory plus `.adby.json` `sourceRoots` are the shared scope for
filename/content search, page candidates, colors and drawables. When the active
terminal is bound to a linked worktree, filename/content search uses that
worktree instead, with `sourceRoots` resolved against it; Page Inspector and its
resource lookup stay on the primary project. The search window shows the current
scope next to the result count, and rows are shown relative to the most specific
root. All source sets and resource variants participate. Git's ignore engine
includes untracked,
non-ignored files and excludes ignored files (including tracked files now matched
by ignore rules). Nested repositories are traversed. Symlinks and non-regular
files are not followed.

Git is required (`/usr/bin/git`, supplied by Apple's Command Line Tools).
Projects do **not** need a Git repository: temporary Git metadata outside the
project provides the same nested `.gitignore` and global-ignore semantics.
Nothing is initialized or written in the project. Ripgrep is no longer required.

- One input searches **file names and content**, without a mode picker. Filename
  matches are published immediately and lead; content is then searched only in
  the remaining files and appended as matches are found. A file whose name
  matches is listed **once, by name**, even when its content also matches; open
  it and use **⌘F / Find in File** to jump between occurrences. Distinct matching
  lines in other files remain separate results.
- **File name:** no minimum length; an empty query lists files. Case-insensitive,
  and the **extension is ignored** for matching (`kt` does not match every Kotlin
  file) while still being shown. Within filename results, an exact stem match
  ranks first, then prefix matches, then containment, with shorter stems ahead.
  Filename-only results show the filename first, with the parent folder below it.
  Hover over a result to see the full path.
- **Content:** results appear only for files **without a name match**, at least
  **5 characters**, case-sensitive **literal** matching. Regex punctuation is
  ordinary text. Internal resource lookup and current-file Find do not have this
  minimum.
- Input is debounced for 250 ms. New queries cancel old work; stale completions
  or partial batches cannot replace a newer query or a different project's results.
  Rows from the previous query stay visible, dimmed, until the new query publishes,
  so typing and refocusing do not flash the list empty.
- The active query is highlighted in result filenames and snippets, and literal,
  case-insensitive occurrences are marked in the preview. Highlighting is capped
  and skipped above the plain-text preview size limit.
- The first hit is published immediately from the worker, followed by cumulative
  batches (20 new hits or 80 ms, checked at hits and file boundaries). The footer says
  **Searching…** until completion. Late/out-of-order batches cannot overwrite
  final results. The 300-hit cap and skipped-file count still apply.
- ASCII text uses a byte-search fast path without splitting every file into
  lines. Unicode retains Swift's case-sensitive, canonical-equivalence and
  grapheme matching semantics. Content search rereads files on every request;
  **no file-content cache** is added.
- Results carry paths, line numbers and previews as separate values, not colon-
  or newline-delimited search output. Names with spaces, colons, Unicode or
  newlines remain valid.
- Search, page candidates and resource lookup share path-only manifests for at
  most four root sets. macOS filesystem events invalidate changed top-level
  subtrees; Git re-enumerates those subtrees, including additions, deletions,
  renames and nested repositories. Ignore/config changes rebuild the full list.
  External Git config/includes/global-ignore dependencies are also stat-checked
  on every request, including Git metadata outside a linked working tree.
- Filesystem notifications are asynchronous and processed on the next request.
  **Refresh** and refocusing the window always force a full Git scan. Lost
  events/root changes also force a rebuild. If watching or Git's system-config
  discovery is unavailable, or Git metadata-location environment overrides are
  present, requests fall back to full scans. Cancelled or
  failed updates are not reused.

## Preview

Click a result or an inspector source/color/layout reference to open the built-in
read-only preview at its line. XML, Kotlin and Java receive lightweight lexical
highlighting; other UTF-8 text stays plain. Native text selection, **⌘C**,
line numbers and **⌘F / Find in File** are available. Find searches the current
file, not the project, and accepts short queries.

The loader checks file type and size, reads in cancellable chunks and rejects
binary/non-UTF-8 input. The limit is **1 MiB** for preview and content search.
Preview additionally rejects more than 20,000 lines or a line longer than 16,384
UTF-16 units. Above 256 KiB, preview stays plain text; lines longer than 8,192
UTF-16 units are not highlighted. These limits keep generated files from
blocking the native text system. Use external opening for rejected files.

**Copy Path**, **Show in Finder** and **Open Externally** remain available, even
when preview is rejected. Without an editor configuration, macOS opens the
default application, which **does not guarantee a line number**.

Optional `.adby.json` example for the VS Code command-line launcher:

```json
{
  "package": "com.example.app",
  "actions": [],
  "sourceRoots": ["../shared-ui"],
  "sourceEditor": {
    "executable": "/usr/local/bin/code",
    "arguments": ["--goto", "{path}:{line}"]
  }
}
```

For Android Studio/IntelliJ's launcher, use its installed executable path and
`["--line", "{line}", "{path}"]`. Paths vary by installation. Arguments are passed
as an array, **never evaluated by a shell**. `{path}` and `{line}` are substituted
without splitting spaces or special characters. Only launch editors from
configurations you trust. The editor is handed off as an external application,
not killed when the preview closes.

## Page-to-source candidates

The inspector reuses its existing screenshot, JDWP/accessibility snapshot,
Activity/Fragment list and device-reported layout hints. No second device
collection pipeline is added.

- XML candidates combine id declarations, device layout names, reverse
  `include` links and `R.layout` references. Multiline include tags are supported.
- Visible text, string-resource references, available tags and `setContent`
  entry points provide Compose call-site/function candidates.
- Every candidate shows its path, line and evidence. A shared name does not
  resolve module or variant ambiguity. `tools:context` alone never confirms
  ownership. Functions in a matching Compose file are candidates, not proof
  that a particular runtime element calls them.
- Missing tags/text/id/layout hints and incomplete results are stated explicitly.
  JDWP may expose only a Compose host View; no exact runtime composable
  jump-to-definition is claimed.

The shared index caches completed, bounded file records and invalidates changed
files on the next request. Its record budget is 16 MiB (an estimate, not a
whole-process memory guarantee). Oversized files/lines, more than 20,000 indexed
lines per file, and result/index caps are reported as incomplete.

Actual inspector closure or project switching cancels capture, mapping and
resource jobs. Source-window closure cancels its searches, loads and highlighting.
Cancellation reaches owned command processes, JDWP socket polling and parsing
loops; completed index data is separate from window-owned jobs. JDWP port
allocation is a bounded three-second transaction so cleanup knows which port it
owns; its forward is removed before that capture finishes. Annotation saves,
Logcat, mirroring and scripts are not cancelled by closing these windows.

Not included: MCP, Compose instrumentation, full class analysis or ⌘-click
symbol navigation.
