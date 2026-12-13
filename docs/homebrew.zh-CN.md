# Homebrew 安装和发布

## 验收版

按 [README](../README.zh-CN.md#通过-homebrew-安装验收版) 安装。Adby 仓库本身作为 tap 使用。工作台分支尚未合入 main，因此首次添加 tap 后需要切换分支。安装会从 GitHub 下载源码和 SwiftPM 依赖，在本机生成临时签名的应用和 `adby` 命令。投屏服务已内置，连接设备需要 Android SDK 中的 `adb` 或 `brew install --cask android-platform-tools`。

安装后运行 `brew test --HEAD caikaidev/adby/adby-dev` 检查命令行、签名和内置投屏资源，再按[工作台清单](workbench-acceptance.zh-CN.md)验收。更新前先退出应用。

```bash
git -C "$(brew --repository caikaidev/adby)" pull --ff-only origin codex/adby-2-workbench
HOMEBREW_NO_AUTO_UPDATE=1 brew upgrade --fetch-HEAD caikaidev/adby/adby-dev
```

卸载验收版用 `brew uninstall --formula caikaidev/adby/adby-dev`。如果不再使用此 tap，可执行 `brew untap caikaidev/adby`。卸载会保留用户偏好和会话。

## 预编译版发布清单

以下步骤供维护者在验收通过后使用。目前没有发布预编译 Cask。第一版面向 Apple 芯片、macOS 14 及以上。

1. 将通过验收的代码合入默认分支。删除工作台分支前，把 `Formula/adby-dev.rb` 的源码分支和 README 的安装、更新步骤同步切换到 main。
2. 在 Apple 芯片 Mac 上构建最终版本。Actions 生成的 ZIP 仅有临时签名，未公证。公开分发前建议使用 Developer ID 签名并完成公证。核对应用版本、签名、架构和投屏资源。
3. 用最终 ZIP 生成 Cask。下面以 2.0.0 为例。若重新签名、公证或重新压缩，需用新 ZIP 重新生成校验值。使用包含 `Adby.app` 的 ZIP，别上传 Actions 下载的外层压缩包。

```bash
./scripts/homebrew-cask.sh dist/adby-2.0.0-macos-arm64.zip > dist/adby.rb
ruby -c dist/adby.rb
```

4. 在 GitHub Release `v2.0.0` 上传同一份 `adby-2.0.0-macos-arm64.zip`。确认公开下载地址可用，下载文件的 `shasum -a 256` 与生成的配方一致。然后将 `dist/adby.rb` 作为 `Casks/adby.rb` 提交到默认分支。
5. 在干净的 Mac 上验证安装。若之前安装过验收版，先退出并卸载，避免两个版本同时提供 `adby` 命令。已有 tap 需先切回 main 并更新。若提示信任，审阅后执行 `brew trust --cask caikaidev/adby/adby`。

```bash
brew tap caikaidev/adby https://github.com/caikaidev/Adby.git
brew install --cask caikaidev/adby/adby
adby --version
open -a Adby
```
