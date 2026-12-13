# Adby

Lightweight Android Debugging Companion for macOS

[English](README.md) | [简体中文](README.zh-CN.md)

一个轻量的 macOS 桌面工具，用于 Android 手动验证和 AI agent 辅助开发。设备选择、可操作的实时投屏、内嵌终端、Logcat、项目自己的编译脚本和页面检查都在一个窗口里，不用打开 Android Studio。

## 工作台开发版 [v0.0.1-dev.2](https://github.com/caikaidev/Adby/releases/tag/v0.0.1-dev.2)

[启动和验收清单](docs/workbench-acceptance.zh-CN.md) · ⇧⌘P 命令面板 · ⇧⌘N 新建任务 · ⇧⌘A 内嵌 Agent · ⌘D / ⇧⌘D 分屏。工作区支持提交历史、文件预览、设备镜像和 TapHound 验证。

## 功能

- **图片资源导入**：从左侧图片入口拖入图片，选择 Module 和资源密度目录、重命名后确认导入。目标为所选模块的 `src/main/res`，保留原图并阻止同名覆盖。[详情](docs/image-resources.md)

- **变更与首页布局**：视图栏在「终端 / 变更」间切换；变更页为终端旁的右侧滚动审查栏，逐个文件展示 Diff，支持单文件折叠、跳转与全屏，也支持按需提交、源码跳转和独立确认的 Push；未选文件的暂存内容保留，可为单次推送跳过本地 pre-push hook。需要交互的本地 Hook 会在原生面板中展示 review 与 Y/N 确认，无需回到终端。Logcat 可隐藏或停靠左侧、右侧、底部，布局自动保存。[详情](docs/changes.md)

- **设备**：基于 `adb track-devices` 的事件驱动检测；设备按 checkout（主项目或 worktree）分别绑定、保持粘性，断开后不会悄悄换成另一台。[详情](docs/workspace.md#device-tracking)
- **投屏**：主窗口右侧的镜像栏实时显示设备画面，可直接点击、拖动、滚动和输入（支持中文输入法）。使用随 Adby 打包的 [scrcpy](https://github.com/Genymobile/scrcpy) 4.1 server，无需安装 scrcpy。[详情](docs/workspace.md#mirror)
- **内嵌终端**：绑定 checkout 的登录 shell，已设置 `ANDROID_SERIAL`、`ADBY_*` 和分支变量，适合让 coding agent 直接操作该 worktree 绑定的设备；切换设备后请重新打开终端和 Agent 以应用新环境。从工具栏的 Worktree 菜单切换 checkout；只有多个终端时才显示会话标签。[详情](docs/workspace.md#embedded-terminal)
- **命令行驱动**：`adby open` 可从任意 shell 绑定项目、打开标签页、运行命令并落到终端 / 变更 / 分屏 / Logcat / 投屏 / 检查页，支持 `--json`、稳定退出码与安全重试。无需另装 CLI，它就是 App 自身的二进制。[详情](docs/terminal-drive.md)
- **Logcat**：按 App 和多进程过滤，兼容 Android Studio 的查询语法，支持 Base Rules 和冻结；日志量大时内存有上限。[详情](docs/logcat.md)
- **项目动作**：工具栏按钮直接运行项目自己的编译、安装、重启脚本，输出实时显示在抽屉里。[详情](docs/configuration.md)
- **自定义快捷键**：通过 Adby → 键盘快捷键…（⌘,）或底栏键盘按钮，为 Build、Build & Install、自定义项目动作、截图、检查、镜像栏开关、刷新设备、停止脚本绑定快捷键。使用 Command + 字母/数字，可叠加其他修饰键，支持清除和恢复默认，自动保存。绑定按动作 ID 跨项目复用，仅在 Adby 获得焦点时响应。截图默认 ⇧⌘S，源码搜索默认 ⌘O，其他动作默认未绑定。升级保留用户主动清除的绑定。
- **快速截图**：⇧⌘S 打开内存快照预览，按需复制图片或保存无损 PNG，不自动生成文件。[详情](docs/workspace.md#quick-screenshot)
- **源码搜索与预览**：⌘O 同时搜索文件名与内容，结果自动去重，无需切换模式。搜索项目及额外源码目录，遵守 Git 忽略规则；文件名无字符门槛，输入至少 5 个字符时自动加入内容搜索，采用字面量匹配。内置只读查看器支持 XML/Kotlin/Java 高亮、行号、复制、跳转命中行及 ⌘F，保留外部打开。[详情](docs/sources.md)
- **页面检查**：点击 **检查**，镜像栏切换为无损截图并在右侧展开检查详情。点选控件即可看到 dp/px 尺寸和位置、匹配到的颜色资源、与另一个控件的间距、图片资源及附带依据的源码候选。XML 模块与变体歧义会保留，不承诺 Compose 真机控件精确跳定义。[详情](docs/page-inspector.md)
- **视觉走查**：在截图上批注，导出 AI agent 能逐条处理的修改清单（Markdown + JSON）。[详情](docs/page-inspector.md#design-review-annotations)
- **诊断日志**：本地日志和脚本输出记录，可打包导出，不会上传。[详情](docs/diagnostics.md)
- **中英双语**：界面默认跟随系统语言，可在状态栏或 App 菜单中手动切换（系统语言 / English / 简体中文）。[详情](docs/workspace.md#language)

## 环境要求

- macOS 14 及以上（Apple Silicon 或 Intel）
- 源码构建需要 Xcode 26+（或配套 Command Line Tools）及 macOS 26 SDK。最低运行版本为 macOS 14；Package.swift 的 Swift tools 版本不代表应用所需的 SDK 版本。
- `PATH` 中有 `adb`（scrcpy server 已随应用打包，无需安装 scrcpy）
- 已开启 USB 调试的 Android 设备（或 ADB over TCP/IP）
- 源码文件范围使用 Git（Apple Command Line Tools），项目本身无需 Git 仓库
- 可选：[Android CLI](https://developer.android.com/tools/agents/android-cli) 用于多窗口布局抓取

```bash
brew install --cask android-platform-tools
```

## 通过 Homebrew 安装验收版

请先退出正在运行的 Adby。验收版与原版共用偏好和会话。[配方](Formula/adby-dev.rb)会在本机编译工作台分支的最新源码，需要 Xcode 26 或配套命令行工具及 macOS 26 SDK。

```bash
brew tap caikaidev/adby https://github.com/caikaidev/Adby.git
git -C "$(brew --repository caikaidev/adby)" switch codex/adby-2-workbench
HOMEBREW_NO_AUTO_UPDATE=1 brew install --HEAD --formula caikaidev/adby/adby-dev
adby --version
open "$(brew --prefix caikaidev/adby/adby-dev)/libexec/Adby.app"
```

若 Homebrew 提示需要信任配方，检查配方后执行 `brew trust --formula caikaidev/adby/adby-dev`，再重试安装。从 dev.2 开始，预编译 ZIP 同时支持 Intel 和 Apple 芯片。dev.1 的 ZIP 仅适用于 Apple 芯片。[更新、卸载及发布说明](docs/homebrew.zh-CN.md)。

## 运行

在源码目录打开终端并运行：

```bash
./run.sh
```

`run.sh` 用 Swift Package Manager 以 release 模式编译并启动。首次编译会从 GitHub 拉取 [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)，需要代理时先设置 `https_proxy`。也可以用 Xcode 打开 `Package.swift`。

## 打包为 macOS App

```bash
./package.sh
# 可选：指定版本和新的输出目录
./package.sh "$(cat VERSION)" ./dist-local
```

默认生成当前 Mac 架构的 `dist/Adby.app` 和 ZIP。运行 `./scripts/verify-package.sh "$(cat VERSION)"` 校验本机包。Intel Mac 需要 Swift 6.2 或更新版本及 macOS 26 SDK，可用 `swift --version` 和 `xcrun --sdk macosx --show-sdk-version` 检查。

在没有旧产物的目录里执行 `./package.sh --universal` 可同时编译 Intel 和 Apple 芯片版本，合并后再签名。运行 `./scripts/verify-package.sh "$(cat VERSION)" universal` 校验通用包。
可以双击启动或拖入“应用程序”。脚本不覆盖已有产物，再次打包请指定新的输出目录。
默认版本从 `VERSION` 读取。

打包需要 Swift 工具链，**不需要安装或捆绑 adb**。会包含 SwiftPM 资源：中文翻译，以及 `scrcpy-server` 4.1（附 Apache-2.0 LICENSE 和 NOTICE），Adby 会把它推送到设备上用于镜像。
运行时缺少 adb 会在状态栏提示安装。
从 Finder 启动也会搜索 Homebrew 的标准安装路径。使用打包后的 App 不需要安装 Xcode。

脚本使用本地 ad-hoc 签名，不需要 Apple 账号，但不包含 Developer ID 签名或公证。
别人下载后可能被 Gatekeeper 拦截；面向公众正式分发建议使用付费开发者账号进行
Developer ID 签名和公证。

## 快速上手

1. 点击 **选择项目**，选择包含 `gradlew` 的目录。
2. 在工具栏选择设备。
3. 点击 **镜像**，在右侧镜像栏显示设备画面。
4. 在 Logcat 中确认 App 下拉框是你的应用，点击 ▶。
5. 点击 **Build & Install**（或自定义动作），输出显示在 **任务输出** 抽屉中。

如需指定包名、自定义动作或额外源码目录，在项目根目录添加 `.adby.json`，见 [docs/configuration.md](docs/configuration.md) 和 [示例](examples/.adby.json)。

## 命令行驱动

`adby` 就是 App 自身的可执行文件，作为短命客户端运行：找到正在运行的 App（没有就拉起），应用请求后退出。先把它链接到 `PATH`：

```sh
ln -s /Applications/Adby.app/Contents/MacOS/Adby /usr/local/bin/adby
```

```sh
adby bind app ~/AndroidProjects/App            # 给项目起别名
adby open app                                   # 将 App 切到终端页并置前
adby open app --page changes --json             # 落到变更页
adby open app --page inspect --wait capture --json
adby open app --tab new --cwd app/core \
          --command "claude" --wait exit --json
adby list --json                                # 别名及路径是否仍存在
```

- 页面：`terminal`、`changes`、`split`、`logcat`、`mirror`、`inspect`；`--window agent` 同时拉起代理窗口。
- `--command` 在新标签页里执行 `$SHELL -lc '<行>'`；命令退出后标签页保留最后一屏，**重启** 可在该标签页回到新的登录 shell。
- 请求按顺序应用且可安全重试：60 秒内用同一 `--id` 重发会返回首次结果，不会多开标签页。
- 退出码只描述请求本身，不携带被执命令的状态：`0` 成功 · `2` 用法错误 · `3` 请求无效 · `4` 无项目或不是 Git 仓库 · `5` 超时 · `6` 无法连接 App · `7` 不支持 · `8` 终端数量上限。命令自身状态在 `--json` 的 `commandExitCode` 中。
- 非 Git 目录仍可打开只读页面并返回 `warning: needsGit`；在该目录请求标签页会失败。
- 别名保存在 `Application Support/Adby/cli.json`；失效条目仍会列出并标记 `exists: false`，不会静默消失。

协议 v1（Unix socket、NDJSON）、就绪判定与验收流程见 [docs/terminal-drive.md](docs/terminal-drive.md)。

## 文档

详细文档目前为英文：

| 主题 | 页面 |
|---|---|
| 项目配置、包名识别、脚本变量 | [docs/configuration.md](docs/configuration.md) |
| 设备、投屏、终端、脚本、截图 | [docs/workspace.md](docs/workspace.md) |
| `adby` 命令行、驱动协议与验收 | [docs/terminal-drive.md](docs/terminal-drive.md) |
| Logcat 过滤与查询语法 | [docs/logcat.md](docs/logcat.md) |
| 页面检查与视觉走查 | [docs/page-inspector.md](docs/page-inspector.md) |
| 诊断日志 | [docs/diagnostics.md](docs/diagnostics.md) |
| View 树快照、差异与无头场景 | [docs/automation.md](docs/automation.md) |
| Rune 评估与借鉴项 | [docs/tech-eval-rune.md](docs/tech-eval-rune.md) |
| Agent 协议与 acp.json 配置 | [docs/acp.md](docs/acp.md) |
| 测试与手动检查清单 | [docs/testing.md](docs/testing.md) |

## 实现思路

Adby 只负责编排成熟工具，不重新实现它们：设备端运行原版 scrcpy 4.1 server（`scrcpy-server`，Apache-2.0，随附 LICENSE 和 NOTICE）负责采集画面和注入输入，Adby 实现客户端，读取 H.264 视频流、用 VideoToolbox 解码并发送 scrcpy 控制消息；`adb` 负责设备、包、进程、Logcat 和安装，Gradle 通过项目自己的脚本调用，终端由 SwiftTerm 渲染。Swift 代码只包括界面、配置、有界缓冲、命令编排，以及原生界面所需的包和进程映射。

## 安全提示

`.adby.json` 中的动作会以当前用户权限作为 shell 命令执行，不要打开不信任的项目。导出的截图和走查结果不会做脱敏处理。

## 参与贡献

见 [CONTRIBUTING.md](CONTRIBUTING.md)、[SECURITY.md](SECURITY.md) 和 [CHANGELOG.md](CHANGELOG.md)。

## 许可证

[MIT](LICENSE)。随附的 `scrcpy-server` 版权归 Genymobile 和 Romain Vimont 所有，采用 Apache License 2.0，见 `Sources/Adby/Resources/scrcpy/LICENSE` 和 `NOTICE`。
