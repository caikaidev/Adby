# Workspace: devices, mirror, terminal, scripts and screenshots

## Panel layout

The window has one toolbar: project and current worktree on the left, device and
validation actions on the right. The primary action builds and installs from the
checkout that is active when it starts; the dropdown keeps **Build** and every
other configured action. The toolbar keeps project, worktree, device and run
buttons visible, and moves mirror/screenshot and secondary actions into **More**
when the window is narrow (minimum width 720 pt).

Below it, the workspace view bar switches between **Terminal** and **Changes N**;
the diff icon next to the mirror button at its right end toggles the same two
views. Changes is the side-by-side review, not a full-screen page: the terminal stays
on the left and one scrolling column on the right lists every changed file with
its unified diff. Each file section collapses, the header jumps to a file, and
the expand button opens one file in the full-screen diff window. Sections load
their own diff only when they are near the viewport (a serial Git queue), so
opening Changes does not run one process per file. A window too narrow for two
panes falls back to the exclusive diff and shows **Widen the window to view
both**; the last view, split ratio and file-list width are remembered per
project. A 26 pt task result row appears only while a build runs or after it
finishes, and opens the full output.

The left activity rail still toggles Logcat, the mirror column and image import,
and the layout menu docks Logcat left, right or bottom (default). Panel
visibility and sizes persist, moving panels preserves their state and terminal
processes, and hiding Logcat does not stop capture. Changes follows the selected
terminal's bound checkout, including linked Git worktrees; a non-Git checkout
clears the previous repository. While visible it checks Git status and the
selected diff every second; in the terminal view it only refreshes the change
count every few seconds. Checks do not overlap and pause during in-app Git writes
or push confirmation.

See [Changes and workspace layout](changes.md) for details and screenshots.

## Device tracking

- An `adb track-devices -l` process watches transport changes. Each change triggers an `adb devices -l` snapshot, which covers add/remove and transitions between `device`, `offline` and `unauthorized`. The monitor restarts after it exits, and an 8-second snapshot runs as a fallback.
- Device binding is **per checkout**. The primary project and every linked worktree keep their own device, and the toolbar picker, Logcat, mirror, screenshots and the page inspector follow the checkout of the active terminal. A new worktree inherits the primary checkout's device until you pick another one; switching worktrees retargets device-bound panels without touching the other worktree's terminal.
- Each serial is **sticky**. When device A disappears, device B never becomes the target of scripts, installs or Logcat on its own. The picker shows A as disconnected (or offline/unauthorized); select B manually if you want it.
- When A disconnects, its mirror session and Logcat process stop, the app and process inventory is cleared, and captured logs plus the selected package and serial are kept. Device-bound actions are disabled, and a running device-bound script is asked to stop.
- When the same serial reconnects, the inventory is refreshed, Logcat resumes if it was running, and the mirror restarts if its column was still shown. **Scripts are never rerun automatically.**
- Inventory responses from an older device session are ignored, and device refreshes are coalesced so a late snapshot cannot override a newer one.
- On first launch without a saved device, the first ready device is selected. After that the choice persists across launches and reconnects.
- Detection latency depends on how quickly ADB publishes the event; it has not been measured.

## Mirror

Click **Mirror** in the toolbar (or the phone icon in the activity rail) to show the device in a column at the right edge of the main window. Showing the column starts mirroring; hiding it (**Hide Mirror**, the × in the column header, or the same button) stops it. The dot in the toolbar turns green while video is streaming.

- **One right-hand pane:** the mirror column and the diff take turns in the same right-hand region; they never share the screen, because a diff is read while the device is left alone. Showing the mirror therefore withdraws **Changes** and returns to **Terminal** (scripted or reconnected mirrors included). A 28 pt **Changes / Mirror** strip above the column header switches to the diff beside the terminal; the phone button in the view bar and the rail's phone icon bring the mirror back. Choosing Changes hides and stops the mirror. The strip appears when the column is at least 260 pt wide; narrower columns keep the rail and view-bar entries.
- **Control:** click and drag act as one finger; the scroll wheel and trackpad scroll the page; right-click is Back (or wakes the screen). Click the mirror to give it keyboard focus, then type: ASCII text is typed directly; any other text (Chinese and other input methods, emoji, accented letters) is pasted through the device clipboard, because scrcpy can only type characters on the virtual keyboard map. That replaces the device clipboard, and some Android versions show a "pasted from your clipboard" notice; Return, Delete, Tab, Escape, arrows, Home/End and Page Up/Down are sent as Android keys, and Control/Option combinations (for example ⌃A) as key codes with modifiers. ⌘ shortcuts always stay with Adby. The header has Back, Home and Recent Apps buttons.
- **No picture yet:** some devices only send a frame when the screen content changes, so a static screen can leave the column at *Connected. Waiting for the device screen to change…*. Touch the device or press Home in the column header to show it. Upstream scrcpy 4.1 behaves the same way on these devices.
- **Size:** drag the divider on the column's left edge to resize it; double-click to restore the default (380 pt). The width is remembered. The column keeps the terminal at its minimum width, and the video keeps the device aspect ratio, so rotating the device letterboxes the picture instead of stretching it.
- **How it works:** Adby bundles the unmodified scrcpy **4.1** server (`scrcpy-server`, Apache-2.0; LICENSE and NOTICE are next to it in the app's resources) and checks its SHA-256 before use. Starting the mirror runs `adb push` to `/data/local/tmp/adby-scrcpy-server-4.1.jar`, `adb forward tcp:0 localabstract:scrcpy_<scid>` and `app_process … com.genymobile.scrcpy.Server 4.1` with H.264 video (`max_size=1600`, `max_fps=60`), no audio, and control enabled. Adby connects the video and control sockets, then removes the forward. The H.264 stream is decoded with VideoToolbox and shown immediately. A separately installed scrcpy is neither needed nor used, and both can mirror the same device at once.
- **Stopping:** stopping, switching devices, a disconnect and quitting close the sockets, stop the `adb shell` process (the server on the device then exits) and remove the forward. If the connection drops, the column shows the error with **Try Again**; reconnecting the same device restarts the mirror automatically.
- Click **Inspect** (⌘R in the column header) to switch the column to [inspect mode](page-inspector.md). Video stays connected during inspection, so returning to the live view is instant.
- Not covered: audio, multiple displays, camera mirroring, clipboard sync, and foldable-specific display switching.

## Driving Adby from a terminal

`adby` is the same binary as the app. Run it with a drive subcommand and it acts
as a short-lived client; run it with none and it starts the GUI. To get the name
on `PATH`, link the bundled executable once:

```sh
ln -s /Applications/Adby.app/Contents/MacOS/Adby /usr/local/bin/adby
```

```sh
adby bind app ~/AndroidProjects/App        # name a project
adby open app                              # front the app on its Terminal
adby open app --page changes               # land on Changes
adby open app --page inspect --wait capture --json
adby open app --tab new --cwd app/core \
          --command "claude" --wait exit --json
adby list --json
```

- Pages: `terminal`, `changes`, `split`, `logcat`, `mirror`, `inspect`.
  `--window agent` also raises the agent window.
- `--command` runs `$SHELL -lc '<line>'` in a new tab. When it exits the tab
  stays, showing the final screen; **Restart** gives a fresh login shell. The
  command's own exit status is reported as `commandExitCode` in `--json`; the
  process exit code always describes the request instead:

  | Exit | Meaning |
  |---|---|
  | `0` | request applied |
  | `2` | usage error (unknown flag or mistyped subcommand) |
  | `3` | bad request (unknown page, invalid combination, capture failed to start) |
  | `4` | no such project, or terminals required in a non-Git folder |
  | `5` | timed out waiting for the app or the command |
  | `6` | the app could not be reached or launched |
  | `7` | unsupported protocol version |
  | `8` | terminal limit reached |

- `--tab reuse` sends the command to the active shell instead of creating a tab;
  it cannot be combined with `--wait exit`.
- `--wait` controls how far the call blocks: `ready` (default), `started`,
  `exit` (requires `--command`, unbounded unless `--timeout` is given) and
  `capture` (inspect only; reports `capture.ok` rather than failing the page).
- A non-Git folder opens for read-only pages and returns
  `warning: needsGit`; asking for a tab there fails.
- Requests are applied in order and retried safely: resending the same `--id`
  within 60 s returns the first result instead of creating a second tab.
  Aliases live in `Application Support/Adby/cli.json`; dead entries are listed
  with `exists: false` rather than silently removed.

## Embedded terminal

The terminal pane is a login shell (`$SHELL -l`, fallback `/bin/zsh`) rendered by [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm), intended for running coding agents next to the device. It starts in the project root with the same `ANDROID_SERIAL` / `ADBY_*` variables as scripts.

- The toolbar's worktree menu is the checkout overview: every worktree shows its branch (or short commit), folder, bound device, change count and a checkmark for the current one. It also opens Finder, copies the path, creates a worktree and opens **Manage Worktrees…**. There is no permanent terminal sidebar.
- **New Worktree…** creates a checkout under `~/AdbyWorktrees/<repository>/<branch>`, optionally copies ignored local files such as `local.properties` and `.adby.json`, and opens a terminal in it. The sheet starts either a new branch from a chosen base (any local branch, remote-tracking branch or `HEAD`) or checks out an existing local branch; branches already checked out in another worktree are labeled and rejected, because Git cannot check out one branch twice. Selecting a worktree reuses its existing terminal or opens its first one; with the terminal limit reached, close a terminal first.
- Worktrees belong to the enclosing Git repository. If the toolbar project is an Android module such as `AppNetworkKit`, the primary terminal and scripts stay in that module, while a linked worktree runs in the same module directory inside the worktree (falling back to the worktree root when it does not exist). Worktree creation, listing and removal use the repository root.
- Terminals and worktrees require Git. Choosing a folder outside any Git work tree shows a prompt to **Initialize Git Repository**, pick another folder, or cancel. Choosing a module/subfolder inside an existing repository shows **Use Repository Root**, **Initialize Git Repository Here**, pick another folder, or cancel, because Changes, branches and worktrees belong to the repository root. Neither case is ever selected silently. A restored non-Git or subfolder project stays open with a warning banner above the terminal plus the same repair actions in the project menu.
- The default limit is **4 terminals**, configurable from **1 to 8** in terminal settings. Lowering the limit never closes running shells. **⌘1–⌘8** select terminals; these shortcuts are reserved and cannot be assigned to custom actions.
- A terminal is bound to its checkout. The shell may still `cd` anywhere, but the tab, Changes and directory choices keep using that checkout root. Subdirectories collapse to the root, and a shell that leaves the worktree does not silently introduce another repository.
- Session tabs appear above the terminal only when more than one terminal exists. With a single terminal the shell uses the full height. The terminal menu (**…** in the view bar) owns restart, `cd Worktree Root`, new terminal/worktree, Finder/path copy, terminal settings and **Manage Worktrees…**; the current directory is shown in the status bar, and a warning icon restarts a shell whose device/prompt settings changed.
- Image import and **Send to Agent** offer the primary checkout and the worktrees that currently have a terminal. Source search follows the active checkout; Logcat, Page Inspector and design-review storage stay on the primary project.
- The view bar shows a **VS Code** button next to the terminal menu. It opens the active checkout in Visual Studio Code (or Insiders) through Launch Services, so it also works when the `code` shell command is not on the PATH. The button keeps its slot but is disabled when no Visual Studio Code installation is found, and it falls back to the icon alone in narrow windows. The project menu exposes the same action for the toolbar project.
- Closing a terminal **keeps its worktree**. **Remove Worktree** is explicit and only succeeds for app-managed, clean, unlocked worktrees with no running terminal; the branch is always kept. Invalid or externally deleted worktrees are marked unavailable and cannot start new Git or build operations.
- Switching projects closes idle linked-worktree terminals because a tab cannot be rebound to another repository. Terminals with an active command or agent are kept and are never killed. A primary terminal is opened for the new project.
- Environment: `ADBY_PROJECT_DIR` is the script/checkout directory, `ADBY_WORKTREE_ROOT` is the checkout root, `ADBY_MAIN_PROJECT_DIR` is the toolbar project, and `ADBY_GIT_BRANCH` / `ADBY_WORKTREE` describe the checkout. Scripts snapshots the worktree, directory and device at launch.
- 中文：终端不再有常驻侧栏。工具栏的 Worktree 菜单列出所有 checkout 的分支、目录、变更数和当前标记，并提供新建、在 Finder 中显示、复制路径和「管理工作树…」。**New Worktree…** 可选择基于本地分支、远程分支或 `HEAD` 新建分支，也可直接检出已有的本地分支（已在其他 worktree 中检出的分支会标注并拒绝重复检出），可选复制被忽略的本地文件；选择已有 worktree 时复用其终端，达到上限时需先关闭终端。链接 worktree 中的构建运行在与主项目相同的模块子目录（不存在则回退到 worktree 根目录）。**⌘1–⌘8** 切换终端，只有多于一个终端时才显示会话标签。终端的重启、`cd Worktree Root`、新终端、Finder、设置和「管理工作树…」都在视图栏的「…」菜单中，当前目录显示在状态栏。关闭终端不会删除 worktree；移除只允许干净、未锁定且无运行终端的 app 管理 worktree，分支始终保留。脚本在启动时锁定 worktree、目录和设备，切换后不会改到另一棵树或另一台设备。
- Select terminal text and press **⌘C** to copy it. With no selection, the clipboard is unchanged. **Ctrl+C** still interrupts the running command. 中文：选中文字后按 **⌘C** 复制；**Ctrl+C** 仍用于中断命令。
- Drag one or more files or folders from Finder into the terminal to insert their absolute paths at the cursor. Paths are shell-quoted and separated by spaces, with a trailing space; no Enter is sent and the clipboard is unchanged. Drops are disabled after the shell exits. Paths containing control characters (including newlines) are rejected. 中文：支持拖入多个文件或文件夹，自动转义路径，仅插入、不执行，也不修改剪贴板。
- Rebinding a checkout's device updates idle shells in place: Adby exports the new `ADBY_DEVICE_SERIAL` / `ANDROID_SERIAL` values and the built-in prompt picks them up immediately, so switching devices does not restart terminals. A shell with a running command or job (for example an agent session) keeps the device it started with and is never killed.
- In that case the view bar shows a warning icon. **Restart Terminal** in the terminal menu starts a fresh shell (the old one receives SIGHUP). **cd Worktree Root** changes into the bound checkout without restarting.
- For zsh, Adby can install a compact prompt with project, git branch and device (terminal settings menu). Your own startup files still load.
- The terminal menu (**…** in the view bar) opens **Terminal Settings**, including font and size. **Terminal Font** offers bundled **JetBrains Mono** (default) and **Hack**, plus **System Monospaced** and the previous **Automatic (Installed Nerd Font)** lookup. Both bundled families include regular, bold, italic and bold italic; they work offline and are registered only inside Adby, not installed system-wide.
- **Font Size** directly selects 9–28 pt; increase/decrease and reset to the 13 pt default are also available. Font and size are remembered and apply immediately without restarting the shell, clearing output or changing Logcat's font settings. CJK/Emoji use macOS fallback fonts; bundled families are not Nerd Fonts, so icon-heavy shell themes should use the automatic option with an installed Nerd Font.
- 中文：点击视图栏的「…」终端菜单，打开「终端设置」中的「终端字体」或「字号」。内置 JetBrains Mono（默认）和 Hack，字号 9–28 pt，默认 13 pt；修改立即生效并自动记住，不重启 shell、不清空输出，也不影响 Logcat 字号。使用 Nerd Font 图标的主题可选择「自动」并安装对应字体。
- Panel dividers are draggable and remembered; double-click restores the default size. The view bar, inline diff and docked Logcat share one workspace; Changes is no longer a permanent left sidebar.
- The backend is isolated in `EmbeddedTerminal.swift` so it can be replaced later (for example by libghostty).

## Scripts and task output

- Toolbar actions come from `.adby.json` (see [configuration.md](configuration.md)). Output streams into the task output drawer under the workspace; the 26 pt result row opens it and keeps the launch target. Collapsing it returns focus to the terminal; the shell keeps running.
- The task console keeps the last 100,000 characters. Each run also gets a full transcript in the [diagnostic logs](diagnostics.md).
- Scripts receive the environment captured when they start. Switching projects, worktrees or devices does not move a running script: it keeps the checkout, directory and device it started with. Only losing that device stops it. The result row names the branch and device it used.
- If the target device disconnects, Adby sends a terminate signal to the script shell. Gradle and other child processes may survive; cancellation is best effort, not process-group termination.

## Quick screenshot

Click **Screenshot** in the toolbar or press **⇧⌘S** (menu **Device → Screenshot**, also works while the terminal has focus). Adby runs `adb -s <serial> exec-out screencap -p` and opens a preview of the full-resolution image. The snapshot stays in memory; capture does not create a file or change the clipboard.

- **Copy Image** (⌘C) copies PNG image data for chat apps and image editors, without a temporary file or file URL.
- **Save…** (⌘S) opens a native save dialog with the suggested name `<model>_<yyyyMMdd-HHmmss>.png`. Downloads is only the initial suggested location; the toolbar menu retains **Open Screenshot Folder** and **Change Save Location…**.
- The preview stays open after copying, saving, or cancelling a save. **Done** / Escape closes it and releases the snapshot. Save errors keep the image available to retry or copy. Close the preview before capturing another image.
- Previous automatic clipboard settings no longer apply. Annotation tools are not included in this preview.
- Secure screens (`FLAG_SECURE`, such as payment pages) come out black; that is an Android restriction.

## Appearance

Choose **System / Light / Dark** from the sun/moon icon at the right end of the status bar. The Claude Code-inspired palette (Claude orange accent, periwinkle secondary, warm paper light mode, `#1F1E1D` dark mode) applies to panels, Logcat levels, diff backgrounds and the terminal ANSI colors.

On macOS 26 the window chrome is Liquid Glass: the toolbar and status bar are glass, floating cards (screenshot result, inspector panels) use the glass effect, and the palette stays as the content colors the glass picks up. Older macOS versions keep the flat panel look.

Toolbar buttons remain plain text/icons, without capsules. Content is kept inside the bars' safe area: extending the terminal and Logcat behind the bars produced duplicated, blurred text in GUI testing, so background extension is deliberately not enabled.

## Language

The interface follows the macOS language order by default. Pick **System Language**, **English** or **简体中文** from the globe icon in the status bar or the app menu; the change applies immediately, without a restart. Diagnostic logs are always written in English.
