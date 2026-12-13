# Logcat

The right pane streams `adb logcat -v threadtime -v uid -v year -b main,system,crash` for the selected device. A single filter pipeline combines the App/process/level controls, Base Rules, and the query field, so the table, copy, and export always use the same complete result.

## Controls and browsing

The first row contains start/stop, restart, App, package rescan, level, process, scroll-to-bottom, pause, clear, copy, table settings, and the **⋯** menu with **Debuggable Only** / **App Only**. The second row contains Base Rules, query history, the native query editor, and syntax help.

- **App** lists debuggable third-party apps by default; uncheck **Debuggable Only** to see all third-party apps. Adby separately scans all installed packages for attribution.
- **App Only** (default on) shows lines attributed to the selected app. Turn it off to query any discovered package or process on the device.
- **Restart Logcat** restarts the ADB stream without clearing existing entries.
- **Scroll to Bottom** resumes following. Selecting a row or scrolling up stops following; incoming entries do not move the viewport.
- **Pause** (snowflake) pins the current snapshot while ADB continues in the background. Query and control changes re-filter that snapshot, and the footer counts new entries. **Resume** returns to the live view.
- **Copy** and **Export Filtered Logs…** include every filtered entry, not only rendered rows. Clearing the viewer does not clear the device log buffer.
- **Font Size** in the table settings menu increases/decreases Logcat text from 9 to 28 pt or restores the 12 pt default. The size persists independently of the terminal; row heights and Soft-Wrap update immediately.

The view-based AppKit table virtualizes row views. **Standard** defaults to Date/Time, PID/TID, Tag, Package, Level, and Message. **Compact** starts with fewer columns. The table menu can independently toggle columns, enable **Soft-Wrap**, choose a 2,000 / 10,000 / 50,000-entry buffer, and export. Text is single-line with horizontal scrolling by default; Soft-Wrap dynamically sizes message rows. Level colors, stable Tag colors, match highlights, selection, and process lifecycle event rows support both Adby themes.

Right-click a row to copy its raw line or message, copy all filtered results, or add/exclude its exact Tag, Package, or PID in the query.

### Text selection and column-only copying

Drag within **Tag** or **Message** to select part of one cell, including Chinese,
Emoji, and original newlines. Selection stops following, not collection. ⌘C
copies selected text; without a text selection it copies selected raw rows.
Click metadata columns to select whole rows; ⌘-click / Shift-click also select
rows from Tag and Message. Text selection does not span cells.

**Copy Message** copies the entire clicked message without timestamp, Tag, or
other metadata. **Copy Selected Rows’ Messages / Tags** copies only that column
from selected rows, in displayed order, separated by newlines. Soft-Wrap never
adds display-only line breaks to copied text; original newlines remain.

Selection is tied to the log ID, field, and UTF-16 range, not a row number or
recycled view. Streaming updates restore it; removing the entry from the
displayed results (clear, eviction, or filtering) clears it.

### Create a Base Rule from selected text

Right-click in the selected cell and choose **New Base Rule…** or
**Add to Existing Base Rule…**. The panel has editable field, operator, value,
target, condition preview, and full-query preview. A complete Tag defaults to
case-sensitive equals; partial Tags and Messages default to case-insensitive
contains. Negated forms and regex are available for both fields. Regex defaults
to case-insensitive matching; `(?-i)` makes it case-sensitive. Literal operators
escape quotes, backslashes, and query punctuation automatically.

Append uses `(old query) & (condition)` by default (AND narrows), or
`(old query) | (condition)` (OR broadens that rule). An empty rule uses the new
condition directly. Invalid existing queries must be repaired first.

Only **Save** writes changes. **Cancel** leaves rules untouched, and neither
action changes the current search. New rules default to enabled; appending
preserves the target's enabled state. The master switch stays unchanged unless
you explicitly check **Enable Base Rules on save**. The panel states whether the
rule will apply. Storage remains the existing `adby.logcatRules` JSON format.

#### 中文速查

- 在 Tag / Message 内拖选局部文字，⌘C 优先复制选区；没有文本选区时复制所选整行。
- 单条长日志用「复制 Message」，多行用「复制所选行的 Message / Tag」，
  不带时间等其他列。Soft-Wrap 的显示换行不会写入剪贴板，原文换行会保留。
- ⌘-点击或 Shift-点击可多选整行；不支持跨单元格拖选文本。
- 右键所选单元格可新建或追加 Base Rule。完整 Tag 默认等于，局部 Tag 和
  Message 默认包含；可改字段、六种操作符、值、目标及 AND / OR。
- 保存前校验并显示完整查询。取消不修改规则；搜索内容不变；不会自动开启总开关。
- 选区按日志 ID 追踪，刷新和复用不会移到另一条日志；清空、淘汰或过滤掉原日志会清理选区。

## Query editor, history, and favorites

The AppKit editor filters as you type. **⌘F** focuses the Logcat query and selects its current text for replacement, without changing the filter by itself. **Ctrl+Space** opens completion; typing can also open it. Suggestions are field-scoped: `tag:` offers tags, `package:`/`process:`/`pid:` offer the packages, processes and PIDs of the rows currently shown, `level:`/`age:`/`is:` offer only their fixed values, `name:` offers history names, and a bare word offers field names plus previous queries. Values come from the rows currently on screen, most frequent first, and fall back to the most recent device lines when that window has none, so a tag value never pulls in an unrelated `age:` preset. Use the arrow keys to choose and Tab/Enter to accept and close the suggestions; Escape dismisses completion. **Delete** closes the list and deletes one character in the same press, without reopening it, and retyping resumes suggestions. Accepting a completion does not immediately reopen it.

Press **Enter** when no completion is open to save a valid query in history. The clock button reopens history, where entries can be selected, deleted, or starred. Favorites sort first. History and favorites persist in `adby.logcatQueryHistory`, independently of Base Rules. `name:My Network Logs` assigns a history display name without filtering; the last `name:` value wins.

The editor distinguishes valid, incomplete, and erroneous input. An unfinished value such as `tag:` or an invalid regular expression leaves the last valid query applied and shows a compact warning/error rather than silently disabling filtering.

## Query syntax

| Query | Matches |
|---|---|
| `text` / `"a phrase"` | Case-insensitive search in the whole line |
| `tag:Foo` / `tag=:Foo` / `tag~:^Foo` | Tag contains / exact equals / regex |
| `message:x` / `message~:regex` | Message contains / regex |
| `package:mine` | The currently selected app |
| `package:com.other` | Any attributed package, including a non-selected app when App Only is off |
| `process:name` / `pid:123` | Process name / PID from the device-wide metadata index |
| `level:W` | Warning and above |
| `age:5m` | Log timestamp within the last 5 minutes (`s/m/h/d`) |
| `is:crash` / `is:stacktrace` | Crash lines / stack-trace lines |
| `name:Network` | Display name for history only; does not filter |
| `~:regex` | Regex on the whole line |

Prefix a term with `-` to exclude it. Positive terms with the same key are ORed, different keys are ANDed, and `|`, `&`, and parentheses provide explicit precedence. Unicode text is supported. Regexes compile once per valid edit, and positive text/tag/message matches are highlighted.

## Base Rules

The funnel button holds saved named filters in the same syntax, meant for devices that flood Logcat (for example `-tag~:^(chatty|HwBinder|OpenGLRenderer)$`).

- **Enable Base Rules** is the master switch, with one switch per rule.
- **Save Current Search as Base Rule** moves the current search into a new enabled rule and clears the search field.
- **Manage Base Rules…** adds, renames, edits, deletes, or copies a rule into the search field.
- Enabled rules are ANDed with each other, the App/process/level controls, and the query. An invalid rule is flagged and skipped instead of hiding everything.
- Base Rules persist in `adby.logcatRules`. The two disabled sample rules created on first launch retain localized display names.

## Package, process, and lifecycle attribution

- Third-party apps come from `pm list packages -3 -U`; a second all-package scan builds the full `UID → packages` index. One `dumpsys package` snapshot classifies debuggability.
- `ps -A -o PID,NAME,UID` (fallback `PID,NAME`) scans the whole device every three seconds. Adby retains historical PID/process/UID mappings and attributes each line when ingested, so changing apps, restarting a process, or reusing a PID does not rewrite old rows.
- Process names disambiguate shared UIDs. If a shared-UID process cannot be confidently assigned to one package, Adby leaves its package unattributed rather than guessing. `package:mine` always means the current selection.
- When the selected app disappears or returns with a new PID, Adby inserts `PROCESS ENDED` / `PROCESS STARTED` event rows. Existing log attribution remains unchanged.
- A stopped app does not make App Only fall back to all device logs.

## Performance and scope

ADB output goes to a bounded background queue and flushes to the UI every **250 ms**. The model retains the configured bounded buffer (default **10,000** entries). The table has no 600-row display cap; filtering, copying, and export operate on the full buffer. High-volume drops remain counted in the footer. This viewer is not a lossless log archive; use `adb logcat` directly for that.

Multiple tabs, horizontal/vertical split views, and independent per-device Logcat sessions are outside this iteration.
