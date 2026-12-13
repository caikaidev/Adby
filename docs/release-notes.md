本次更新修复了隐藏变更面板时仍保留旧 Diff 的问题。重新打开后会读取最新内容，并保留选中的文件和差异块位置。

Adby 是面向 Android 开发的 macOS 工作台。可在同一窗口使用分屏终端、ACP Agent、Git 历史与 worktree、设备投屏、Logcat 和视觉走查。

- 适用于 Intel 和 Apple 芯片 Mac，最低 macOS 14。下载 `adby-…-macos-universal.zip`，解压后将 `Adby.app` 移至「应用程序」。
- 当前构建使用临时签名，未经 Apple 公证。macOS 可能阻止首次启动。优先在测试项目上体验，旧版本的会话和偏好会复用。
- 连接设备需要 Android SDK 中的 `adb` 或 `brew install --cask android-platform-tools`。应用已内置投屏服务。
- 可在下载目录运行 `shasum -a 256 -c <校验文件名>` 校验安装包。下载对应的 ZIP 和 .sha256 文件后再校验。

Intel and Apple Silicon · macOS 14+ · Ad-hoc signed, not notarized. Download the macOS ZIP and matching SHA-256 file. Device access requires adb.
