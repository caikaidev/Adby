# Homebrew 安装和发布

## 验收版

按 [README](../README.zh-CN.md#通过-homebrew-安装验收版) 安装。Adby 仓库本身作为 tap 使用。工作台分支尚未合入 main，因此首次添加 tap 后需要切换分支。安装会从 GitHub 下载源码和 SwiftPM 依赖，在本机生成临时签名的应用和 `adby` 命令。投屏服务已内置，连接设备需要 Android SDK 中的 `adb` 或 `brew install --cask android-platform-tools`。

安装后运行 `brew test --HEAD caikaidev/adby/adby-dev` 检查命令行、签名和内置投屏资源，再按[工作台清单](workbench-acceptance.zh-CN.md)验收。更新前先退出应用。

```bash
git -C "$(brew --repository caikaidev/adby)" pull --ff-only origin codex/adby-2-workbench
HOMEBREW_NO_AUTO_UPDATE=1 brew upgrade --fetch-HEAD caikaidev/adby/adby-dev
```

卸载验收版用 `brew uninstall --formula caikaidev/adby/adby-dev`。如果不再使用此 tap，可执行 `brew untap caikaidev/adby`。卸载会保留用户偏好和会话。

## 独立 Tap 和预编译版

计划使用 `caikaidev/homebrew-tap` 分发。以该仓库 main 分支中实际存在的配方为准。若尚无对应配方，请下载 [GitHub Releases](https://github.com/caikaidev/Adby/releases) 的 ZIP。安装前退出并卸载同名旧版，避免多个版本占用 `adby` 命令。

- `Casks/adby@dev.rb` 对应 `brew install --cask caikaidev/tap/adby@dev`。
- `Casks/adby.rb` 对应 `brew install --cask caikaidev/tap/adby`，仅用于稳定版。
- `Formula/adby-dev.rb` 对应 `brew install --HEAD --formula caikaidev/tap/adby-dev`，会编译工作台分支的最新源码。

## 维护者发布流程

1. 将 `VERSION` 更新为 `X.Y.Z-dev.N` 或 `X.Y.Z`。开发版序号从 1 到 255。在目标提交上完成验收，再推送对应的 `v` 前缀标签。普通提交和 PR 不会发布。
2. [发布工作流](../.github/workflows/release.yml)在 macOS 上确认标签与版本文件匹配，编译 Intel 与 Apple 芯片通用包，解压检查临时签名、架构、版本、CLI 和投屏资源，生成 ZIP 和 SHA-256 校验文件。
3. **开发版标签会自动公开为 Pre-release**，不会设为 Latest。稳定版标签只创建草稿。当前包未做 Apple 公证。公开稳定版前建议改用 Developer ID 签名并公证，再重新生成 ZIP 和同名 .sha256 文件，审核后手动发布。
4. Tap 的同步工作流每小时检查一次公开版本。也可以手动执行，默认仅预览。安装包一经发布请勿替换，有改动则递增版本号。若仓库长期无活动，GitHub 可能暂停定时工作流，可在 Actions 中重新启用。
