# Adby 2.0 工作台体验验收

本分支面向 macOS 14 及以上版本。建议直接在 Mac 上本地构建。已提供的 Apple 芯片验收包是在 macOS 26 上打包的。验收包采用本地临时签名，未做 Apple 公证。源码构建使用 Xcode 26 或配套命令行工具，Intel Mac 也可尝试在本机编译。

## Codemagic 构建

仓库根目录的 [codemagic.yaml](../codemagic.yaml) 使用 Mac mini M2 和 Xcode 26.6。GitHub Actions 仅保留手动入口，不会和 Codemagic 同时自动运行。

1. 在 Codemagic 中连接 GitHub，授权访问 caikaidev/Adby，将项目配置为使用 codemagic.yaml。在项目设置的 Webhooks 中检查 GitHub 连接，缺失时点击 Create webhook，避免重复创建。
2. 针对 main 的非草稿 PR 创建或更新后，macos-pr 仅执行 Debug 编译，上限 10 分钟。新提交会取消过时的构建。普通 push 无触发器。草稿条件在拉取源码后判断，仍可能有少量准备开销。PR 源分支必须包含配置文件。
3. 需要验收包时，在 Start new build 中选择包含配置的分支和 macos-package，手动启动。上限 20 分钟，产物为 adby-2.0.0-macos-arm64.zip。不会自动发布版本。

PR 不跑测试。完整测试可在本地执行 swift test。Codemagic 使用该服务自己的构建额度。

## 启动

下载 Codemagic 的验收 ZIP 并解压。早期 GitHub Actions 验收包有两层 ZIP，需要分别解压。也可在独立目录中运行以下命令。首次构建要能下载 SwiftTerm。

    git clone --single-branch --branch codex/adby-2-workbench https://github.com/caikaidev/Adby.git Adby-workbench
    cd Adby-workbench
    ./run.sh

在本机生成应用包用 ./package.sh 2.0.0。脚本不会覆盖已经存在的产物。验收版与原版共用 local.adby 标识、偏好与会话目录，请先退出原版。先用测试项目、测试设备和脱敏日志验收。Agent 或 TUI 运行的命令可修改当前检出目录。

## 建议验收顺序

| 场景 | 操作 | 通过标准 |
| --- | --- | --- |
| 工作区 | 打开一个 Android Git 仓库，按 ⇧⌘N 或侧栏加号新建任务。核对基线、分支和要复制的本地配置 | 创建独立 worktree，侧栏显示任务名和分支。切换工作区后，终端目录、设备绑定、搜索和变更跟随所选任务 |
| 分屏 | 打开 TUI，按 ⌘D、⇧⌘D 分别向右、向下分屏，拖动分隔线。用面板菜单并排打开 Agent 或历史。用 ⇧⌘Return 最大化和还原 | 隐藏面板后进程继续运行，从对应终端标签重新打开。切换工作区再返回，面板组合保留。终端达到上限时其他工作区仍能查看历史 |
| 终端 | 在终端里按 ⌘F 查找，右键标签重命名。新建多个终端后拖动窗口宽度，悬停并关闭一个标签。输入半行命令，切换设备 | 标签等宽铺满，空间不足时横向滚动，悬停显示关闭按钮且标题不跳动。不自动提交输入。已有进程继续使用启动时的设备，重新启动终端和 Agent 后再运行设备命令 |
| ACP | 用 ⇧⌘A 打开内嵌 Agent，导入可启动的 acp.json。试长回答、上滚、回到最新、授权、取消、会话列表 | 查阅前文时不被输出强制拉回底部。仅支持相应能力的 Agent 能加载或派生会话。输入框以外的按键不被 Agent 截获 |
| Logcat 与源码 | 右键选中日志加入 Agent 草稿，或右键含 Foo.kt:42 的 Java 栈帧搜索文件。打开源码面板查看结果 | 日志写入草稿，最多 200 条或 32,000 字符，确认后再发送。文件搜索定位候选文件，源码面板可追加路径和行号 |
| Git | 打开提交历史，选择提交和文件，右键另一提交作为比较起点。检查合并提交的父节点、重命名、从历史提交新建任务 | 可读历史补丁，无需切换当前分支。默认 100 条，支持加载更多。打开实时变更后仍能保留镜像，窄窗口可收起侧栏 |
| 镜像 | 从工具栏扳手核对 adb 版本和设备。按需选择 SDK 的 platform-tools/adb。重启应用后与本机 scrcpy 并用，分别停止两边再重连 | Adby 用自带的 4.1 服务端、独立文件名、随机 SCID 和动态转发端口。检查本机 scrcpy 会话是否保持，记录具体设备和 adb 版本 |
| TapHound | 绑定在线设备后连接装有并向 ACP 声明 tap-check 的 Agent。在验证面板输入目标或保留本地改动，点运行 | Agent 收到带绝对路径的 review.md。完成后显示 verdict、各项 gates 和证据位置。缺失或无效的报告不显示成功。停止跟踪不会取消 Agent，需在 Agent 面板另行停止 |
| 视觉走查 | 在镜像中进入检查、标注并预览要发送的内容，选择目标工作区和验证选项 | “发送并验证”直接提交预览内容，再按选择执行 /tap-check 或复查标注。关闭两个验证选项只生成草稿。已有任务、草稿、附件不完整时不自动发送 |

## 范围和反馈

- ⇧⌘P 打开命令面板，可输入动作名称或工作区名称。终端默认上限为 4，可在终端设置中调整。归档只是隐藏工作区，移除 worktree 是独立操作。
- 工作区组合、标签别名和最近一次验证状态保存在本次进程中。退出后不会恢复运行中的 shell。验证结果代表上次运行，不会随着后续代码修改自动更新。验证文件保存在 ~/Library/Application Support/Adby/AgentOutbox/ 下的独立目录。
- 这里使用 [TapHound](https://github.com/caikaidev/TapHound) 的 Agent 技能和[结果协议](check-result-contract.md)。无需 Maestro。仅安装命令行工具但 Agent 未声明技能时，验证按钮不可用。
- 历史视图按拓扑顺序列出提交，支持选择父提交和两个提交间比较。暂未提供可视化分支线、逐行评审意见和任意拖拽重排。
- 反馈时附上提交 SHA、macOS 版本、设备和复现步骤。若涉及 Agent，请附协议版本与能力声明。共享前检查日志、截图及验证目录中是否含有隐私信息。
