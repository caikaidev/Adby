# Changes and workspace layout / 变更与工作区布局

## 首页布局

- 工作区视图栏在 **终端 / 变更 N** 之间切换。变更不是全屏页，而是终端旁的右侧
  滚动审查栏：逐个文件展示统一 Diff，可折叠、跳转和单文件全屏。视图栏右端的
  **Diff 图标**（与镜像按钮相邻）也能在两种视图间切换。
- 分屏从 **50∶50** 开始，分隔线视觉宽 1 pt、可拖动命中区 8 pt，两侧至少保留 480 pt；
  窗口太窄时临时退回最近一次独占视图并提示「拉宽窗口可并排查看」，旧版本保存的全屏
  变更页也会在下一次打开时切回右侧审查栏。
- 每段 Diff 只在进入可视区域时加载，并按顺序排队（一次一个 Git 进程），大变更集也不会
  在打开时逐个文件启动进程；每次扫描后可见段落自动刷新。
- 视图模式、分屏比例和文件栏宽度按**项目**保存，下次打开同一项目恢复；Logcat 的显示状态和
  停靠位置仍是全局设置。左侧 44 pt 活动栏仍负责 Logcat、镜像和图片导入。
- **右侧区域二选一**：镜像列与 Diff 不会同时出现。打开镜像会退出变更并回到终端（脚本和
  重连触发的镜像也一样）；镜像列顶部（≥ 260 pt 时）的 **变更 / 镜像** 标签可切到终端旁的 Diff，
  视图栏的镜像按钮和活动栏图标可切回镜像。切换到变更会隐藏并停止镜像。
- 拖动面板之间的分隔条调整大小，双击恢复默认比例。移动或隐藏面板不会重新创建终端或
  Logcat 视图，因此终端进程、查询、冻结快照和选中内容可以保留。
  **隐藏 Logcat 不等于停止采集**，停止请使用 Logcat 的停止按钮。
- 有构建任务或最近一次任务结果时，底部出现 26 pt 结果行（分支 → 设备 · 成功/失败 · 用时），
  **查看输出**展开完整日志。

## 只读变更审查

Changes 查找项目目录及显式 `sourceRoots` 所属的 Git 仓库，每个仓库只列一次。
显示整个仓库的变更，而不是仅显示某个源码子目录。不会递归发现任意嵌套仓库；
需在 `sourceRoots` 中明确配置。不可用或非 Git 目录会在底栏提示。

- **未暂存**：暂存区与工作区比较。
- **已暂存**：HEAD 与暂存区比较，尚无首次提交的仓库也支持。
- **未跟踪**：显示未被忽略的新文件内容。
- 同一个文件若同时有已暂存和未暂存内容，会分别列出，避免漏审。
- 重命名暂时显示为删除和新增，不推断两者的对应关系。
- 路径放不下时从左侧省略，优先保留文件名；悬停可查看完整路径。
- 变更默认是终端旁的右侧审查栏：每个文件一段可折叠的 Diff，标题栏的
  **N 项变更 ▾** 可跳到指定文件，**全部折叠 / 全部展开** 控制所有段落。
  窗口太窄时才退回独占变更页，此时文件栏可换成 Diff 顶部的 **文件名 ▾** 选择器。
  切换文件、切回该 checkout 时尽量恢复所选文件与差异块位置。
- Diff 标题栏的**全屏**按钮（或 **⌃⌘F**）在当前显示器全屏查看，退出后回到内联视图；
  主窗口大小不变，当前文件保留，全屏时仍可用 ↑ / ↓ 切换文件。右侧审查栏的每段标题
  也有同一个全屏按钮，只打开该文件的差异。
- 独占变更页中按 **↑ / ↓**（或点击标题栏对应按钮）切换上一个／下一个文件，顺序与文件栏
  相同。同一文件的已暂存、未暂存条目分别查看；不跨仓库，首尾不循环。
  组合键（如 Shift + 方向键）不用于切换文件，保留原有文本选择行为。按 **Esc** 返回终端。
- 左右对比显示行号、增删背景、行内变化及三个上下文行。代码区的上下箭头按钮切换差异块。
  原文中的回车符用 `␍` 显示；Git 自身的行尾归一化规则仍生效。
- **打开源码预览** 跳转当前差异块对应的新文件行号；已删除文件不可跳转。
  暂存区的行号不保证与另有未暂存修改的工作区完全一致。
- 展开、切换项目、应用重新激活时刷新，也可点击刷新按钮。**不做实时文件监听**；
  Agent 在内置终端修改文件后，请点刷新。

二进制文件、冲突、权限等元数据变更均有明确提示。冲突不尝试显示可能误导的
双边比较，可打开源码检查冲突标记，使用外部工具解决。

文件列表右键菜单支持 **Add（暂存）**、**取消暂存**、**Rollback（回滚）**、
查看差异、打开源码预览、在 Finder 中显示、复制绝对／仓库相对路径和刷新。
操作仅针对右键点击的文件，不会操作其他勾选文件。Add 暂存整个文件（包括删除），
取消暂存保留工作区内容。Rollback 需确认，将已跟踪文件的暂存区和工作区恢复至 HEAD；
新增文件只取消暂存、保留本地内容，未跟踪文件不提供回滚。重命名仍按删除和新增分别操作。
冲突、目录、子模块和文件／目录互换请在终端处理。操作后刷新列表，结果可在 Git 输出中查看。

diff 内容本身仍只读，无分支管理操作。只读 Git 调用使用参数数组、literal
pathspec、NUL 分隔的状态输出，禁用 optional locks、fsmonitor、external diff 和
textconv，不为查看变更主动改写 index。Git 自身配置和属性仍参与比较。
每次命令限时 10 秒、输出上限 2 MiB；diff 上限 20,000 行、单行 16,384 UTF-16
单元。未跟踪文件另受源码加载器 1 MiB、普通 UTF-8 文件限制。超限提示外部工具，
不会将截断结果伪装成完整 diff。

## Commit 与 Push

变更页底部只保留一行 **已选 N 个文件 · 提交…**；点击提交后在按钮下方展开表单，
显示目标工作树、实际提交范围和提交信息输入框。取消后保留该工作树的草稿。
**推送…** 和推送选项放在同一行的 **…** 菜单；工作区干净时也仍可从干净页访问。
不引入 Shelf、Stash、Amend 等额外界面。

- 不同 checkout 的草稿、勾选、所选文件和 diff 位置在当前会话中分别保留，不写入用户配置；
  退出后不恢复。存在多个仓库时，仓库选择器才显示在文件栏/Diff 标题栏。
- 点击复选框选择要提交的文件，点击文件名仍然打开 diff。默认不勾选，支持**全选**。
  同一路径在已暂存／未暂存分组中的复选框同步，计数按文件去重。
- **提交**自动暂存所选文件的**当前全部改动**，包括未暂存内容、删除和未跟踪的新文件，
  然后仅提交这些文件；**未选文件原有的暂存内容保留，不会被顺带提交**。
  因此，勾选已暂存分组的文件也会包含该文件尚未暂存的改动，不是只提交当前 diff。
  使用 literal、NUL 分隔路径执行 `git add --all` 和 `git commit --only`，不使用
  `commit -a`、重置整个暂存区或修改提交历史。
  文件与目录互相替换时，必须同时勾选涉及的删除和新增路径，否则拒绝执行，避免影响未选内容。
- 空信息、未勾选文件或存在冲突时禁用提交按钮，执行前重新检查路径与冲突。
  Git 身份、签名和 commit hooks 按现有配置运行，不跳过提交 hooks。
- **推送…**不读取提交信息、不创建提交。即使工作区干净，也可以推送已有提交。
  弹窗显示仓库、当前分支、远端别名、上游目标引用和待推送的 HEAD，确认后才执行。
  未设置远端 upstream、分离 HEAD、多个 push URL 时要求使用终端处理。
- 推送仅更新已确认的上游分支，不 force、不 mirror，也不附带推送其他分支、标签
  或子模块。确认后若 HEAD、分支、远端或 push URL 改变，要求重新检查确认。
- 推送选项里的 **跳过 pre-push hook（--no-verify）** 默认关闭。开启时显示警告，
  发起一次推送准备后即重置，包括取消或失败的情况；只对该次确认生效。
  它**不会跳过 commit hooks 或远端检查**。
- **Hook 检查面板**：当前选中的仓库存在本地 Git Hook 时，提交和推送改在私有 PTY 中执行，
  Hook 的 review 输出会实时显示在应用内。推送若确认存在 `pre-push`，目标确认后立即打开面板；
  无法在仓库内确认时（如 `core.hooksPath` 指向仓库外），在 Hook 首次请求输入或失败时打开。
  提交只在 Hook 请求输入或失败时弹出，避免打断普通提交。检测到 Y/N 或确认提示后高亮
  **允许推送/提交 (Y)**、**拒绝推送/提交 (N)**，也可输入 Hook 要求的其他回答；**停止**会终止
  Hook 及其子进程。面板关闭后操作继续，可在变更页重新打开。
- Hook 检测只读取**当前选中仓库内**的 Hook 文件，不扫描其他仓库或读取仓库外的
  `core.hooksPath`。外部路径无法在仓库内证明时按“可能存在 Hook”保守启用 PTY，实际执行哪个
  Hook 仍由 Git 配置决定。`--no-verify`、无 Hook 仓库和不可执行 Hook 保持原有非交互路径。
- Hook 输出会清理终端颜色/光标控制、按 `\r` 保留最新进度、对 HTTP/SSH URL 脱敏，并限制保留
  大小；超限会明确提示。输出只在内存和面板中展示，不写入诊断日志，**可能包含敏感信息**。
  密码、口令、SSH 主机确认等提示仍要求在终端完成，面板会提示停止，不会收集凭据。
  交互式 Git 写入最多等待 30 分钟，可随时停止；超时或停止不代表操作未发生。
- 执行中禁用重复操作。刷新、收起面板或切换项目不会取消已开始的写操作，
  也不会将它改到另一个仓库。成功提交清除所提交文件的勾选和该仓库未被修改的原草稿；
  失败保留输入和仍有变更的勾选。**已执行的自动暂存不会自动撤销**，重试前可检查暂存区。
  刷新会移除已无变更的文件勾选，不会自动勾选新出现的文件。
- 点击成功／失败状态查看 **Git 输出**。输出仅在内存和本地面板中展示，不写入
  诊断日志；其中 HTTP/SSH URL 会隐藏。自定义 hook 仍可能输出敏感信息，分享前请检查。
- 实际 Git 写命令最多等待 120 秒，输出上限 1 MiB；准备阶段的读取每条限时 10 秒。
  超时或输出超限不代表“没有完成”，
  请检查本地和远端状态后再重试。操作完成前请勿退出应用。
  认证沿用 Git credential helper / SSH agent；需要终端交互或首次 SSH 信任确认时，
  请先在终端完成，不会在应用内关闭验证或收集密码。

## English summary

The workspace view bar switches between Terminal and Changes. Changes is the
side-by-side review: the terminal stays on the left and one scrolling column on
the right lists every changed file with its unified diff. Each section collapses,
the header jumps to a file, and the expand button opens one file full screen;
sections load their diff only near the viewport through a serial Git queue. A
narrow window falls back to the exclusive diff. The commit message is an inline
field at the bottom of the pane in both layouts, next to the Commit button and
the "N files selected" row, so it can be typed into directly without opening a
popover. Layout mode, split ratio and list width persist
per project. The activity
rail still owns Logcat, the mirror column and image import, and the layout menu
offers left, right and bottom docking. Moving/hiding panes preserves their
identity, and hiding logs does not stop capture.
Plain Up/Down arrows navigate diff entries in file-list order within the current
repository, without wrapping. Modified arrows remain available for text selection.
The full-screen button (Control-Command-F) opens a native full-screen diff window;
exit full screen to return to the inline view with the selected file and hunk
intact. Escape returns to the terminal. Switching worktrees restores that
checkout's selected file and hunk.

Changes follows the selected terminal's bound checkout root rather than its
arbitrary shell working directory. A terminal tab is bound to the primary
checkout or a linked worktree, so `cd` inside the checkout does not change the
repository and a shell that leaves the worktree does not silently switch roots.
It covers explicit roots, deduplicated, including linked worktrees and unborn
repositories. Its
diff viewer stays read-only: index-to-worktree, HEAD-to-index and untracked files are
separate. Renames appear as deletion/addition. Unsupported files are labelled,
not silently skipped. Refresh on opening, project changes, application activation
or manually; no live file watching is implemented.

Long paths truncate from the left to keep the filename visible; hovering shows
the full path. The five-line commit editor sits 36 pt below the file list when
there is room and stays at the bottom of the sidebar while a long list scrolls.
The repository selector scopes both the change list and actions. The composer
automatically stages and commits **all current changes in checked files**,
including unstaged edits, deletions and untracked files. Unchecked files retain
their staged contents and are excluded from the commit. Checkboxes default off,
synchronize across staged/unstaged rows for the same path, and support Select All.
Clicking the filename still opens its diff. File/directory replacements require
all involved paths to be selected. Commit hooks run normally.
Push is separate and confirms the upstream branch and HEAD before
writing. It never implicitly commits, forces, mirrors, or propagates other
branches/tags/submodules. An explicit one-shot `--no-verify` option skips only the
local pre-push hook; remote checks still apply. Missing upstreams, detached HEAD
and multiple push URLs must be handled in the terminal.
When the selected repository has a local hook, commit and push run in a private
PTY and a native panel shows the hook's review. A confirmed `pre-push` opens the
panel immediately; when an external `core.hooksPath` cannot be inspected, or a commit hook
asks something, the panel opens on its first prompt or failure.
Detected Y/N prompts become **Allow (Y)** / **Reject (N)** buttons plus a free
text answer and **Stop**; a hook that asks for a password, passphrase or SSH host
verification must still be completed in the terminal. Hook discovery reads only
the selected repository and never inspects an external `core.hooksPath`, which is
treated conservatively as "a hook may exist". Output is ANSI/CR cleaned, URL
redacted, bounded and never written to diagnostics; it may still contain
sensitive data. Closing the panel does not stop the operation.

Drafts and selections are repository-scoped for the session; failed commits retain
them for files that still have changes. Automatic staging is **not rolled back**
on failure. Successful commits clear the committed selection and unchanged draft.
Refresh removes stale selections without selecting new files. Hiding
or switching projects does not cancel or retarget an action already in progress.
The local Git output sheet reports failures; credentials and signing follow
existing Git configuration. Actions have a 120-second / 1 MiB reporting limit;
after an incomplete report, inspect the repository/remote before retrying.

The implementation is independently written under this project's MIT license.
[DiffCode](https://github.com/ihou/DiffCode) inspired the workflow; no GPL source
was copied, ported or linked, and no new package dependency was added.

## Validation

`GitChangesTests` uses temporary real repositories to cover staged plus unstaged
edits, untracked/ignored files, unborn HEAD, literal/special filenames, deletion,
rename, binary/mode/empty files, CRLF, linked worktrees, cancellation and limits.
The read-only test compares the index bytes before and after viewing.

`ChangesWorkspaceTests` covers selection/refresh/project switching, per-checkout
selection/hunk restore, the three view modes and docking combinations at multiple
sizes, native pane identity, per-project preferences, inline diff rendering,
narrow-window fallback and the narrowed commit scope.
`BuildContextTests` verifies that scripts snapshot a linked worktree and its
module directory, keep their target after switching, and fall back safely.
`GitActionsTests` uses disposable local bare repositories, never external services,
to verify selected-file commits, preservation of unchecked staged/unstaged contents,
untracked files, unborn HEAD, literal filenames, deletions, file/directory replacement
safety, normal/failing hooks, opt-in pre-push bypass,
confirmation staleness, non-fast-forward rejection, and no mirror/tag propagation.
`GitHooksTests` verifies repository-scoped detection, non-executable hooks,
`/dev/null`, external `core.hooksPath` returning unknown without inspection,
external hook symlinks and linked worktrees.
`TerminalOutputDecoderTests` and `HookPromptDetectorTests` cover ANSI/OSC/CRLF,
split UTF-8, URL redaction, truncation, Y/N and credential prompts.
`HookProcessTests` runs real `pre-push`/`pre-commit` hooks in a PTY: approval,
decline, stop, timeout, redaction, and the same local bare remotes.
`GitActionModelTests` additionally verifies in-app hook approval during push,
decline during commit, draft/selection retention, and panel presentation.
`GitActionModelTests` covers repository-scoped drafts/selections, cross-group checkbox
synchronization, refresh/removal, duplicate-click prevention, failure/retry,
project switching during a write, and Push confirmation/reset. Native fixture tests
click a real SwiftUI checkbox using mouse events without opening the adjacent diff.

Screenshots above are native test-window captures of synthetic data, not device
acceptance evidence. Live-device Logcat, manual drag/focus interactions and
macOS 14/15 runtime checks still require manual acceptance.
