# Logcat selection and rule acceptance

## Automated checks

Run `swift test` and `swift build`.

- `LogcatRuleConditionTests`: both fields and six operators, case behavior,
  quotes/backslashes/query punctuation, Chinese/Emoji/newlines, regex validation,
  empty rules, and original AND/OR precedence.
- `LogcatSelectionTests`: UTF-16 ranges, copy routing, scoped context-menu
  actions, cell reuse, update/eviction/clear, highlighting/wrap/fonts, ordered
  Message/Tag-only copy, and 50,000-entry native table virtualization.
- `LogcatRuleDraftTests`: cancellation/no mutation, ID-based append against
  current state, invalid/deleted targets, enabled/master state, JSON persistence.
- Existing font-size, layout, query, pipeline, localization, and rules tests
  remain part of the full suite.

## GUI / device checklist (not implied by component tests)

- [ ] Drag Chinese/Emoji and multiline Message text; right-click preserves the
  selection. Right-click another row or column never uses the old selection.
- [ ] ⌘C copies partial text; metadata row selection and ⌘/Shift multi-selection
  restore whole-row copying. Column-only actions omit metadata and soft wraps.
- [ ] Create an enabled rule, inspect preview, save, and check actual filtered
  results while the search stays unchanged.
- [ ] Append AND and OR to a complex rule; verify matches and enabled state.
- [ ] Invalid regex/original query blocks Save; Cancel leaves persisted JSON
  unchanged. Explicit master-enable is the only way this panel turns it on.
- [ ] During continuous high-volume input, select and scroll, change font
  9–28 pt and Soft-Wrap, reuse offscreen cells, then evict/clear the source.
- [ ] Confirm real-device collection continues while following is stopped.

中文：组件测试不等同于真实 GUI 验收。需实际拖选、右键、新建/追加并观察过滤结果，
回归整行/多行复制、纯列复制、字号与换行；持续采集时检查选区、复用、淘汰与清空。
无法执行的项目应明确标记为未验证。

## Validation record, 2026-11-12

The full 167-test suite passed. The 50,000-entry native AppKit component check
kept 16 available row views; four reload/layout cycles took about 0.10 seconds.
This is a component measurement, not a GUI frame-rate claim.

Actual GUI acceptance remains **unverified**. An isolated application bundle
(`local.adby.logcat-validation`) launched without changing the existing Adby
instance's preferences. Window screenshots worked, but the accessibility tree
exposed only the menu bar. Both background and foreground-delivery retries of
the Start Logcat button left the screenshot unchanged. No drag/context-menu/
save/filter workflow or real-device collection check is claimed as passed.
The GUI checklist above remains open.
