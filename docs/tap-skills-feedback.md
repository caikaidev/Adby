# tap-check / tap-fix 使用反馈：View 定位与点击精度问题

- 致：tap-check / tap-fix skills 创建方
- 来自：e2e 自动化验证使用方
- 日期：2026-12-02
- 反馈核心：这两个 skill 的证据链流程（oracle 冻结、三 gates、feedback journal、fail-closed）设计扎实，值得肯定；但设备端 UI 自动化的「元素定位 → 点击」环节**精度不足**，是当前 e2e 验证最大的失真来源。以下按根因分层给出分析和改进建议，并附一份已在 AndroidDebugWorkbench 中验证落地的参考实现索引。

---

## 1. 观察到的问题现象

实际跑验收/复现场景时反复出现：

1. 点击落到相邻控件，或点了没反应（实际命中了被膨胀框覆盖的邻居）。
2. Compose 页面明显比 XML 页面差：控件「找不到」，或命中一个笼统的大框。
3. 可点击整行内的文字/图标无法单独命中（点行永远命中行本身）。
4. 滚动、入场动画、键盘弹出期间执行 tap/expect，截图与真实 UI 错位，断言误判。
5. 从截图目测的坐标换算成点击坐标后偏移，不同分辨率/缩放设备上偏差不一致。
6. 同一脚本多次运行，同一目标命中不同节点（树顺序、动态文本导致）。

这些现象不是偶发噪声，而是当前定位/点击技术路线的系统性问题。

## 2. 根因分析（四个层面）

### 2.1 数据源层：无障碍树的精度极限（最主要根因）

Mobile MCP / Appium / `uiautomator dump` 的元素树本质都是无障碍树，它的框不是布局框：

1. **48 dp 最小触控目标扩展**：24 dp 的图标在 a11y 树里是 48×48 dp 的框。实测案例：图标节点 `[60,760][204,904]`（48×48 dp），同行 `OTP` 文本节点 `[189,796][917,868]`，两者交叠 5 dp——按 `bounds_center` 点击图标框中心，落点可能已进入文本的响应区域。相邻控件框普遍互相重叠，中心点命中策略在此失效。
2. **合并语义**：可点击行会合并子节点，内部文字在树里不存在，无法单独定位/点击；技能的 UI driver 对此无感知。
3. **Compose 先天性弱**：语义树不含 Row/Column/Box 等布局容器；无 resource-id（除非 app 开启 `testTagsAsResourceId`）；无 margin/padding/字号/颜色；原生 View 树里 Compose 只暴露一个 `AndroidComposeView` 宿主。
4. **窗口与层级**：弹窗、底部弹层、下拉菜单属于不同窗口；树 dump 若不按 window layer 排序、不过滤 `hidden`/`off-screen` 节点，命中会被系统窗口或不可见节点抢走。
5. **同一页面多份重复节点**：宿主、根节点、子节点范围相同或互相包含，不做清理时命中与断言都不稳定。

### 2.2 坐标空间层

一次点击链路里至少存在四套坐标空间：设备物理 px、dp、截图 px（Mobile MCP 截图默认被缩到 ~1024 宽）、scrcpy/mirror 视频 px。skill 驱动的 agent 常见做法是「截图目测 → 换算 → 点击」，一旦：

- 没有按当次 `take_screenshot` 返回的缩放比例换算，或缓存了上一次的比例；
- 没有校验 `wm size`（override 分辨率）、`wm density`、旋转、字体缩放；
- 截图尺寸与 display 尺寸不一致时未 fail fast，

就会产生系统性偏移，且不同设备偏差不同、难以复现。

### 2.3 时间一致性层

截图、UI 树、点击注入是三个不同时刻。列表滚动、入场动画、键盘动画期间三者错位；`expect` 落在过渡帧上就会误判。当前 skill 没有任何「页面是否在动」的检测，无法区分「没点中」和「功能真的坏了」——后者会污染 RED/GREEN oracle 的判定。

### 2.4 命中决策层

- `bounds_center` 一刀切：不区分框来源、不处理重叠膨胀；
- 同点多候选时没有 layer/面积规则，也没有候选轮换机制；
- 无遮挡/裁剪判断：浮层后面的节点照样参与命中。

## 3. 改进建议（按优先级，可直接排期）

### P0：决定「准不准」的部分

1. **定位策略从「坐标」升级为「多信号 locator」**。
   - 优先级：resource-id > testTag > content-desc > text+class+ancestry；几何只做平局裁决。
   - 参考评分制：resourceID 命中 +100（硬过滤）、text 相等 +50、ancestry 路径一致 +30、bounds 距离做负分 tie-break；`score <= 0` 不参与。
   - 每次点击前**重新 dump 树**，禁止复用 explore 阶段的旧树。
   - 现有的「ambiguous label fail closed」很好，建议把 fail-closed 语义扩展到几何：重叠候选不唯一时明确报错/轮换，而不是静默选第一个。
2. **坐标换算写成强制规则**（skill 文案 + runner 双侧）。
   - screenshot px → device px 必须按当次截图返回的尺寸换算并 clamp 到边界；每次点击前重算，禁止缓存比例。
   - 采集时记录 `wm size`（override 优先）、`wm density`、font scale；截图尺寸与 display 尺寸不匹配（含旋转互换）时 fail fast 或显式标记。
   - scenario 坐标统一定义为「设备 px，与树 bounds 同空间」，换算只发生在注入边界（参考 `AutomationRunner.position(x:y:)`：`scaledX = x * video.width / deviceWidth`，clamp 到 `[0, width-1]`）。
3. **点击/断言前后的采集一致性检测**。
   - 双截图粗对比（忽略状态栏时钟区域，采样步进 + 阈值），页面在动 → 重试 N 次或直接 INCONCLUSIVE，禁止在动画中硬点硬断言。
   - 每次采集记录 stability（stable/changed/unknown）进 attempt 证据，让「页面动了」和「断言失败」在归因时分开。
4. **bounds 来源标注进 plan/attempt**。
   - 每个点击/断言目标记录框来源：`accessibility` / `layout` / `visualEstimate`。a11y 框（含 48 dp 膨胀、合并、可能的裁剪）不得用于精确几何断言；几何断言只接受 layout 框，否则降级 manual/INCONCLUSIVE。

### P1：显著提升上限

5. **debug 包可选 JDWP 精确通道**。`adb forward tcp:0 jdwp:<pid>` + DDM `VULW`/`VURT` chunks 可以拿到真实 View 树：真实布局框、margin/padding、字号/颜色、真实父子关系，约 1 s / 2 MB，只读不改 app。拿得到就用它做命中与断言；Compose 宿主内部拿不到时才退 a11y 树。限制要写清楚：仅 debug 包、与已附加调试器（Android Studio）互斥、release 不可用。
6. **截图内容框估算**（对付 48 dp 膨胀的展示/复核手段）：在节点框内按背景色差提取内容像素、连通域分析、排除邻居节点像素（只排除有 text/cd/id 且面积 ≤4 倍的叶子），得到贴近视觉的框。明确标注「估算值，非布局值」，只用于展示与人工复核，不改变点击命中。
7. **Compose 专项指引**。
   - 被测 app 建议开启 `testTagsAsResourceId`，testTag 作为一等 locator；
   - `android layout --full`（Android CLI）与 `uiautomator dump` **互斥**：CLI 的 instrumentation server 运行期间 uiautomator dump 会被杀；skill 的 ADB sidecar 若两种都用会互相破坏，需要按会话固定一种；
   - Compose 断言预期要降档：无 margin/padding/字号自动断言，以 text/testTag + 位置为主。
8. **树清理**：同框重复、互相包含的节点（宿主/根/子）去重后再参与命中。

### P2：结构与可审计性

9. **稳定 key 规范**（跨 run 的 oracle 复核定位）：`id:` > `tag:` > `cd:` > `text:`（截断）> `class@path`，重复按树序加 `~2`/`~3` 后缀；`identityHashCode` 类的每 run 变化的标识禁止持久化。
10. **多窗口处理**：按 window layer 降序命中；弹窗/输入法窗口显式分组；提供「仅 App 窗口」过滤。
11. **attempt 里给点击留审计线索**：记录命中用的元素、其框与来源、中心点计算方式——事后才能归因「没点中」vs「功能错」。

## 4. 参考实现索引（AndroidDebugWorkbench，均已在真机验证）

| 能力 | 位置 | 说明 |
| --- | --- | --- |
| JDWP View 树读取（DDM VULW/VURT） | `Sources/AdbyCore/ViewHierarchyDump.swift` | debug 包真实布局树：框、margin、padding、字号、颜色 |
| 页面类型判定与后端选择 | `Sources/AdbyCore/PageInspection.swift`（`classifyPage` / `prefersComposeAccessibility`） | xml / composeSemantics / composeHostOnly / mixed / unconfirmed 状态机 |
| BoundsKind / Completeness 模型 | `Sources/AdbyCore/PageInspection.swift` | layout / accessibility / visualEstimate / manual / unknown；a11y 框不进自动验收 |
| 命中测试与候选轮换 | `PageInspection.Snapshot.candidates/hitTest` | window layer 降序 → 包含该点 → 面积最小优先；同框候选可轮换 |
| 截图内容框估算 | `Sources/Adby/ScreenshotContentBounds.swift` | 色差背景 + 连通域 + 邻居排除 |
| 采集稳定性检测 | `Sources/Adby/ScreenshotMotionDetector.swift` | 双截图粗对比，忽略状态栏，阈值化判定 changed/stable |
| 稳定 key | `Sources/AdbyCore/SnapshotOracle.swift` | 字节级稳定的树编码，供跨 run diff |
| locator 评分匹配 | `Sources/AdbyCore/DesignReview.swift`（`bestMatch`） | resourceID/text/ancestry/bounds 加权定位 |
| 设备 px → 视频 px 换算 | `Sources/Adby/AutomationRunner.swift`（`position(x:y:)`） | scenario 坐标即设备 px，仅在注入边界换算并 clamp |
| 总体设计文档 | `docs/page-inspector.md`、`docs/automation.md` | 含 48 dp 膨胀实测、Compose 限制、已知边界 |

## 5. 流程与文案层面的反馈

1. **版本规则叠加难以执行**：tap-fix 里 v3.6、v3.7、dev.16 三层规则内嵌在正文，执行时很难确定冲突时谁优先。建议合并为单一「现行 spec」，历史放 changelog。
2. **建议提供 fast path 骨架**：两份 skill 都很长很密，建议在开头给一条最短路径（start → oracle → RED → fix → GREEN → existing tests → regressions → finish），细则留在 reference。
3. **值得保留的亮点**（明确点赞）：
   - ambiguous label fail closed；
   - backend 只能在 preflight 切换、业务断言失败后禁止切换；
   - frozen oracle 哈希校验、改动过的 oracle 不算 FIX/PASS；
   - `ALREADY_FINISHED` 关案不可改判，新问题开新 case；
   - 证据分级诚实（INCONCLUSIVE / BLOCKED / verification-gap）。
4. **定位/点击是当前最大的精度短板**，建议把第 3 节 P0 四项作为 runner/文案的下一次迭代重点；P1-5（JDWP 通道）对 debug 包场景收益最大。
5. **中间文件缺少目录约定**（v3.9 实测新增）：runner 自己的 evidence 都规范地写在 `.taphound/` 内，但 SKILL.md 没有约束 agent 在验收/走查过程中自建的中间文件（手动 `uiautomator dump`、对比放大图等）。实测 agent 在目标仓库根创建了 `.tmp-review/`（14 个 dump/截图文件），污染待提交区。建议 SKILL.md 明确写一条工作目录规则：所有中间文件写入 `.taphound/tmp/` 或系统临时目录，禁止在仓库根创建临时目录；Android 宿主项目可约定使用已被 `/build` 忽略的 `build/` 子目录。Adby 侧已在走查与验收 prompt 中加了同样的约定（`build/adby-tmp/`），但 skill 层的规则才是稳定约束。

## 6. 建议的验证场景（供创建方回归）

1. 纯 Compose 列表 + 吸顶头部，滚动后 tap 指定行内文字。
2. 可点击整行 + 内部文字/图标：验证文字可单独命中（或明确报告合并）。
3. 24 dp 图标按钮：验证中心点击不落入邻居（48 dp 膨胀场景）。
4. 弹窗/底部弹层/下拉菜单：验证窗口归属与层级命中。
5. XML 顶栏 + Compose 内容混合页。
6. 带 Shimmer/入场动画页面：验证 motion 检测重试。
7. 分屏/自由窗口/旋转：验证坐标换算。
8. 系统字体放大：验证 dp/sp 不混用。
9. 开启 `testTagsAsResourceId` 的 Compose 页：验证 testTag locator。
10. 同一目标连点多次：验证候选轮换与命中稳定性。
