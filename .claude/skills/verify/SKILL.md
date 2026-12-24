---
name: verify
description: Adby 合并 PR、打 tag 或发包前的端到端验收。运行 /verify 时实测 Swift 构建、中英文本地化、macOS .app 资源与启动、Android 设备截图，并逐项贴出证据。
---

# Adby 合并与发包前验收

Agent 必须在待验版本亲自跑完以下清单，并在回复或 PR 中贴出结果，才能宣告验收完成。任何必验项失败、跳过、未跑或缺证据都不能放行。遇阻继续跑独立项，写明阻塞原因和复验办法。代码或产物变更后重新验收。通过本清单不授予合并、打 tag 或发布权限。

在仓库根目录、同一 macOS 图形会话执行。需要 Xcode 26+、可用的 adb 和测试设备。按 [贡献指南](../../../CONTRIBUTING.md) 将日志、截图和产物留在仓库外，公开结果脱敏，勿上传原始截图、序列号或本机路径。

## 1. 构建和测试

在同一 shell 中逐条执行并记录退出码，不能只看最后一条命令。若使用 `tee`，先启用 `set -o pipefail`。保留本次独立的输出目录。

```bash
git rev-parse HEAD
git status --short
sw_vers
swift --version
unset PACKAGE_RESOURCE_BUNDLE_PATH PACKAGE_RESOURCE_BUNDLE_URL
out=$(mktemp -d /tmp/adby-verify.XXXXXX)
swift build
swift test --skip AdbyUITests
ADBY_SCREENSHOT_PREVIEW_IMAGE="$out/preview.png" swift test --filter AdbyUITests
sips -g pixelWidth -g pixelHeight "$out/preview.png"
```

- [ ] 构建成功。分别记录 [CI](../../../.github/workflows/ci.yml) 覆盖的非 UI 测试和本地 UI 测试总数、失败数及跳过原因。仅与本次无关的显式可选测试（如外部 ACP）可列为不适用。
- [ ] 核对 UI 日志中 `ScreenshotTests` 实际执行且全部通过，预览 PNG 可解码。未覆盖时单跑 `ADBY_SCREENSHOT_PREVIEW_IMAGE="$out/preview.png" swift test --filter ScreenshotTests`。核对内存预览、复制与保存原图、刷新与失败重试、关闭及横竖屏渲染。

## 2. 英文和简中各跑一次

CI 使用英文。macOS 的 `Locale.preferredLanguages` 不能只靠 `LANG` 判断。用独立进程传入系统语言、地区和跟随系统偏好，不改全局 defaults。

```bash
bin=$(swift build --show-bin-path)
suite="$bin/AdbyCoreTests.xctest"
if [ ! -d "$suite" ]; then suite="$bin/AdbyPackageTests.xctest"; fi
cases=AdbyCoreTests.LocalizationTests,AdbyCoreTests.LogcatRuleDisplayNameTests,AdbyCoreTests.ResourceBundleLocatorTests,AdbyCoreTests.DesignReviewTests,AdbyCoreTests.ReviewFragmentTests,AdbyCoreTests.AdbyNamingTests
xcrun xctest -AppleLanguages '(en)' -AppleLocale en_US -adby.language system -XCTest "$cases" "$suite"
xcrun xctest -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN -adby.language system -XCTest "$cases" "$suite"
```

- [ ] 分别贴出两次结果，确认各测试类均命中、无失败或跳过，特别是 `LocalizationTests` 的语言顺序、格式化和翻译键完整性。将此次改动涉及的其他本地化用例也加入两轮。找不到 bundle 时检查本机 SwiftPM 输出，零用例不能通过。

## 3. 验收打包后的 Adby.app

本地用 [package.sh](../../../package.sh) 生成全新包，示例版本取脚本默认值。发包时还要解压实际候选 ZIP 到新目录，对其中的 app 重复资源、启动和截图检查。

```bash
./package.sh 0.5.0 "$out"
app="$out/Adby.app"
resources="$app/Contents/Resources"
plutil -lint "$app/Contents/Info.plist"
codesign --verify --deep --strict "$app"
(
  set -ex
  test -x "$app/Contents/MacOS/Adby"
  test -s "$resources/AppIcon.icns"
  test -s "$resources/Adby_AdbyCore.bundle/Contents/Resources/zh-Hans.lproj/Localizable.strings"
  assets="$resources/Adby_Adby.bundle/Contents/Resources"
  test -s "$assets/Fonts/Hack/Hack-Regular.ttf"
  test -s "$assets/Fonts/JetBrainsMono/JetBrainsMono-Regular.ttf"
  test -s "$assets/scrcpy/scrcpy-server"
)
```

- [ ] 列出两个 bundle 的实测位置。当前 [release.yml](../../../.github/workflows/release.yml) 还复制两者到 `Contents/MacOS/`，检查发布包时核对两处。本地包只要求 `Contents/Resources/`，本地临时签名不能证明发布签名。
- [ ] 确认没有旧实例占用单实例锁。在独立会话或隔离的 HOME 中启动本次包，勿关闭用户已有实例。运行以下命令后核对进程路径指向本次产物，主窗口可操作，切换 English / 简体中文时菜单和截图控件随之更新。裸二进制、`./run.sh` 和旧进程存活都不能证明本次包启动成功。

```bash
mkdir -p "$out/home/Downloads"
open -n --env HOME="$out/home" --env CFFIXED_USER_HOME="$out/home" --env PATH="$PATH" "$app"
sleep 15
ps -ax -o pid=,comm= | grep '[/]Adby.app/Contents/MacOS/Adby$'
```

## 4. 用该窗口实际截图

按 [Screenshot preview](../../../docs/testing.md#screenshot-preview) 验收。用 `adb devices -l` 确认授权状态为 `device`，在 Adby 选中同一台测试机或模拟器。使用无敏感内容的页面，标明设备类型。无设备或无法操作 GUI 时记阻塞，组件图和直接运行 `adb screencap` 不能代替此项。

- [ ] 点击工具栏截图，预览内容与设备一致，未自动写入下载目录。设备切换页面后按 ⌘R，原预览更新，刷新中禁用重复操作。
- [ ] 复制到本地临时编辑器核对新图，取消保存后预览仍在。显式保存 PNG 到临时目录，用 `sips -g format -g pixelWidth -g pixelHeight` 核对格式及原始像素尺寸。
- [ ] 用 Esc 或完成关闭，在终端区域用默认 ⇧⌘S 再次截图。断开专用测试设备，确认不会误截其他设备，重连后可恢复。只退出本次启动的实例，恢复本次修改的偏好。

## 5. 贴出验收记录

注明提交 SHA、工作区变更、macOS / Swift 版本、包来源和设备类型。每行填 PASS、FAIL 或 BLOCKED，附实际命令或操作及关键输出。所有必验项均 PASS 且证据已贴出，才可写「验收通过」，否则写「未通过」并列出待复验项。

| 必验项 | 结果 | 证据 |
| --- | --- | --- |
| swift build、非 UI / UI 测试 | | 退出码、各套件总数、失败、跳过及原因 |
| en_US | | 用例数与失败数 |
| zh_CN | | 用例数与失败数 |
| 打包、签名、资源 | | 包版本、签名验证、两个 bundle 相对位置及内容 |
| .app 启动 | | 进程路径、15 秒后窗口交互与语言切换 |
| 截图组件 | | ScreenshotTests 结果、预览尺寸 |
| 设备截图 | | 捕获、刷新、复制、取消与保存、PNG 尺寸、复截及断连恢复 |
