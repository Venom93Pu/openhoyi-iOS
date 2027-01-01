# OpenHOYI iOS / iPadOS 项目协作规则（AGENTS.md）

本仓库为个人开源纯 Swift / SwiftUI 仓库（`Venom93Pu/openhoyi-iOS`，GPL-2.0），面向 **iPad（横屏桌面中控主力）+ iPhone（Universal 全适配，主力实机含 iPhone 18 Pro Max）**，采用个人 Apple ID 单 Target 自签安装。

## 1. OpenSpec（SDD）强制规范

- **先写规格再改代码**：本仓库已启用 `openspec/`（`openspec/config.yaml`）。凡涉及新增功能、修改协议/蓝牙/状态机、调整数据存储或备份 Schema、更改 `Info.plist`/权限/端口、修改工程打包签名配置、或较大 UI/布局改造，**必须先在 `openspec/changes/<change-name>/` 创建或更新 OpenSpec 变更（`proposal.md`、`design.md`、`specs/*/spec.md`、`tasks.md`）**；若为事后补录必须如实标注 `as-built`。
- **提交与合入前强门禁**：每次提交功能改动或合并分支前，必须运行：
  ```bash
  openspec validate --all --strict --no-interactive
  ```
  要求本次变更及主规格 **0 报错 0 警告**（每条 Requirement 正文简洁 `<= 500` 字符，保留 English `SHALL`/`MUST` 关键词与至少一个 `#### Scenario:`）。
- **里程碑完成及时归档**：变更验证通过后，使用 `openspec archive <change-name>` 将增量规格同步归档至 `openspec/specs/`，并确保 `openspec validate --archived --strict --no-interactive` 通过。
- **同步文档**：实现、参数、协议边界或实测结论发生变更时，顺手同步更新 `docs/`、`README.md` 与对应 OpenSpec 规格，防止文档漂移。

## 2. 上游、公司资产隔离与 GitHub 推送审计红线

- **严禁提交任何公司相关资产、代码与信息到 GitHub**：
  - 本仓库为纯个人开源/自用项目，严禁将任何雇主/公司内部代码、内部文档、内部域名/内网地址、内部工具配置、工号、公司花名、公司邮箱或其他非公开工作信息写入代码、注释、文档、提交说明或提交历史。
  - **强制仓库级个人 Git 身份**：必须在本仓库本地配置个人 GitHub 身份（如 `git config user.name "Venom93Pu"` 与 `git config user.email "6291759+Venom93Pu@users.noreply.github.com"`），严禁沿用全局 `~/.gitconfig` 中的公司花名或公司邮箱提交。
  - **禁止提交本机绝对路径与本地工具目录**：代码、测试、文档、设计方案（含 `docs/superpowers/`）与 OpenSpec 中严禁硬编码本机用户目录绝对路径或 `file://` 本机链接（如 macOS/Linux/Windows 用户主目录路径）、本地 AI 工具隐藏配置目录或临时会话目录；外部路径统一改用相对路径或环境变量（如 `OPENHOYI_UPSTREAM`）。
  - **推送前强制安全审计**：每次向 GitHub 推送前，必须运行 `python3 scripts/audit_public_safety.py`，确认当前工作树、全量提交历史（含作者/提交者邮箱、提交说明与历史对象）均无公司邮箱/内部域名/本机绝对路径/密钥或签名团队泄露（0 命中），方可 `git push`。
- **绝不向外部上游提交或推送**：本地上游参考仓（默认 `../openhoyi` 或 `OPENHOYI_UPSTREAM`，对应 `boolean93/openhoyi`）严格只读，本仓库严禁配置指向 `boolean93/openhoyi` 的 push 远端，仅推送到个人 GitHub 仓库（`Venom93Pu/openhoyi-iOS`）。
- **开源许可证隔离（GPL-2.0 红线）**：本仓库为 GPL-2.0，严禁从 GPL-3.0 开源项目（如 `decentespresso/decaid`）直接移植或照抄源码；仅可吸收公开交互灵感与公开协议文档，所有代码与素材必须独立实现。
- **零个人敏感信息入库**：Apple 个人 `DEVELOPMENT_TEAM`、`PRODUCT_BUNDLE_IDENTIFIER` 仅存于被 `.gitignore` 排除的 `Config/LocalSigning.xcconfig`（仓内只提交 `.example`）；咖啡机密码、DeepSeek API Key、BeanShelf HMAC 令牌、Open MCP Token 严禁入库、入日志或入备份 ZIP。
- **不接第三方埋点**：个人自用版本严禁引入第三方统计/RUM/TDEM 上报 SDK。

## 3. Universal 适配与单 Target 自签边界

- **单 Target 省自签配额**：保持单一主 App Target（`TARGETED_DEVICE_FAMILY = "1,2"`，同时支持 iPad 与 iPhone，只占 1 个免费 Apple ID App ID）；不建 Share Extension / Widget / Live Activity Target，不依赖 Associated Domains / Push / CloudKit。
- **iPad + iPhone（含 iPhone 18 Pro Max）自适应布局**：
  - 宽屏横屏（`!portrait && width >= 600pt`）使用左侧固定导航 Rail（`80..104pt`），双栏阈值 `width >= 840pt && height >= 360pt`。
  - iPhone 竖屏（如 iPhone 18 Pro Max `440×956pt`、标准窄屏 `390×844pt`）及 iPad 窄分屏使用底栏 + 单栏布局；横屏（如 `956×440pt`）遵循同一窗口尺寸策略；必须尊重顶部系统灵动岛/安全区与底部 Home Indicator 安全区，底部固定急停按钮与操作栏绝不被遮挡。
- **Mock 沙盒物理隔离与本机设备边界**：内置 Mock 沙盒强制落盘 `Application Support/mock-sandbox/`，开启时强制断开真实 BLE、严禁写入正式目录 `live/`，且严禁在 Mock 下触发自动重连或访问非环回真实局域网相机；本机已记忆 BLE 设备身份（`"devices"`）与本机专属体验状态（`"barista_presence_v1"`、`"preheat_slope_v1"`、`"shot_camera_v1"`）仅存于非备份本地偏好，严禁并入 23 组 Android 兼容跨设备备份枚举 `PreferenceGroup`；无底萃取录像与 dot-prefixed 临时/暂存目录统一落盘 `<sandbox>/shot_media/`、盲测实验档案落盘 `<sandbox>/blind_cupping_v1/`（均强制 POSIX `0o700` + `isExcludedFromBackup = true` + 拒符号链接，排除在 ZIP 备份、iCloud 与 LAN 全量同步之外）。
- **Xcode 工程与 SwiftUI/UIKit 布局避坑**：凡在 `Sources/HoyiApp/` 或 `UITests/HoyiAppUITests/` 新增或移动 `.swift` 文件，必须运行 `xcodegen generate` 同步 `OpenHOYI.xcodeproj`（不提交 `.xcodeproj`）；持久 `ZStack` Tab 内的 `LazyVStack` 必须绑定显式主题/模式 `.id(...)`（或小列表改用 `VStack`），避免 iOS 26 切换主题时单元格缓存冻结；440pt 横屏灵动岛下的固定小按钮组禁止用 `LazyVGrid`（改非懒加载 `VStack`/`HStack`）；`UIViewRepresentable` 包装 `isScrollEnabled = false` 的 `UITextView` 必须覆盖 `intrinsicContentSize.width = UIView.noIntrinsicMetric` 与 `sizeThatFits` 防止撑爆 iPad Sheet 宽度；`ScrollView` 内水平拖动图表（单杯回放 / 双杯对比）必须复用 UIKit `HorizontalChartScrubOverlay`（`gestureRecognizerShouldBegin` 首帧放行纵滑），禁止退回 SwiftUI `.simultaneousGesture(DragGesture)`；横屏左 40% 顶栏须控制胶囊数量避免省略号截断，左侧导航 Rail 底卡须与上方 Tab 统一居中轴、同心内边距及 `0pt` 几何不变式；端口/编号/ID 一律用 `Text(verbatim:)` 禁止千分位逗号格式化；AI 表格表头/单元格与键值卡必须复用 `AiMarkdownInlineTextView` 并透传外链弹窗确认；起草 UI 原型或新增状态指示器前须先核查真实视图基元（如 `BoilerTemperatureDialView` 5×7 LED 点阵与 `±0.5pt` 定高、`BoilerStabilityBadgeView` 现存胶囊位），禁止另起异风格图形或照搬上游装饰性大字号点阵读数；可滚动表单/编辑器模态 Sheet（如 `CurveEditorSheetHost` / `AdvancedCurveEditorView` / `CustomCurveEditorView`）必须加 `.interactiveDismissDisabled(true)`，防止 `956×440pt` 横屏滚回顶部过冲触发系统下拉误关闭；含 `TextField` 的自适应模态 Sheet（如 `BlindCuppingLabSheetView` / `LeverToAutoCloneSheetView`）严禁用 `GeometryReader` 的 `proxy.size.height` 阈值切换双栏/单栏，须改用 `@Environment(\.verticalSizeClass) != .compact` 组合宽度阈值，防止 iPadOS 弹出软键盘压缩高度引发结构重绘并丢失输入框焦点。
- **明确产品范围边界**：排除实体打印机集成（不引入 Supvan/AirPrint）；仓库已公开开源（GPL-2.0），GitHub Pages 由 `.github/workflows/pages.yml` 自动部署 `website/`。
- **跨设备同步与第三方重签边界**：在免费自签及第三方重签环境下，iOS `UIDocumentPickerViewController` / `.fileImporter` / 文件夹拖拽对 iCloud Drive 目录极易被系统 FileProvider 隐藏或静默拦截；严禁将系统目录选择器作为唯一跨端同步依赖。**局域网 Wi-Fi 全量增量同步**（`NWListener` + Bonjour + 6 位 PIN/QR/主机放行，零额外 Entitlements）为主通道，iCloud 云盘与 ZIP 为可选兜底；同步与 AI 分析优先传输结构化原始采样/配方/文本报告，禁止用渲染曲线截图替代原始数据；所有密钥、密码与配对令牌永不出本机。
- **用户文案与导航语义底线**：所有用户可见界面、`README` 与官网文案必须使用自然人话，严禁残留内部调试/协议词（如 `OBSERVE`、`TARGET`）、未完成占位标签（如 `待验证`）、生硬 AI 腔措辞或未经要求的设备推荐标语（如「推荐 iPad/iPhone」）；导航 Tab 职责扩展后必须同步更新标题与图标（如第 5 Tab 统一命名为「设备 / Devices」，底栏独立电子秤卡保留「电子秤 / Scale」）；预热与高级曲线等专业文案优先对齐上游 `values/*.xml` 清晰任务表述并保持自然吧台中文（如「预热中 · 约 MM:SS 到温」「本段动作」「满足以下条件结束萃取」「停机目标」「安全兜底」），禁用「预热爬坡」「安全护栏」「停止累计液重」等拗口工程直译。

## 4. 硬件安全与 UI 不变量

- **协议与安全门禁不可降级**：仅固件 `1.1.3`–`1.1.6` 开放控制，其余只读 `UNSUPPORTED`；告警阻断掩码 `0xBFFF`（仅 `C16` 非阻断）；GATT 写回调成功不等同设备执行成功；未知写结果严禁自动重发（`ExtractionController` 停机补发规则除外）；出队前必须重算 `beforeDispatch` 并过 `OutboundWritePolicy`；持久化恢复屏障必须先落 `marker`（`F_FULLFSYNC`）再写 `record`。
- **BLE 遥测隔离与流畅回读**：仅 `0x40`（`IdleTelemetry`）与 `0x80`（`ExtractionTelemetry`）允许更新实时遥测帧 `lastCoffeeFrame`/`lastCoffeeAtMs`，`0x83` 设置帧与睡眠计划帧绝不覆写遥测帧；`0x80` 物理不含蒸汽字节，UI 不得伪造过期温度但须区分「萃取中暂停上报」与真实 `>1500ms` 超时断连；`LiveRuntimeBridge` 须保持内部高频驱动、事件推送及全量 `0x80` 采样缓冲（禁止退回 250ms 慢轮询丢帧）；快速 `±1°C` 调温走单通道未发意图合并队列（绝不重发已下发写操作）；自动重连须过 `AutomaticConnectionGate` 与 `CoffeeAutoConnectFailurePolicy`（`coffeeAuthFailureAddress` 仅真实 `.auth` 或未落盘新密码 `.protocolTimeout` 置位，未开机 `.connect` 超时走 3s 快重试并同步清理兜底扫描与 `.connecting` 挂起计数），显式手动断开自动暂停该角色 5 分钟；`LiveRuntimeBridge` 须拆分 `isAnyImmediateWriteInFlight()`（暴露为 `machineWritePendingBusy`）与正常预热等温态 `.waitingTemp`，严禁将 `.waitingTemp` 误报为「等待回读」并屏蔽取消预热（同时保持设置/休眠/刷新/跨机/Open MCP 远控互斥）。
- **Mock 与单测不等于真机硬件验收**：任何真实硬件控制路径必须在文档与提交记录中如实区分「单测 / Mock / 真机已验 / 待真机验收」。
- **视觉与字号底线**：4 阶段曲线色、4 实时指标色、告警红与急停红严禁随品牌色板变化；应用三档字号（`small 0.9x` / `medium 1.0x` / `large 1.1x`）独立于系统 Dynamic Type，字重仅允许 `300 / 400 / 500 / 550 / 700`；所有可点击区域实测 `>= 48×48pt`；跨页预热导航卡保持 `0pt` 几何不变式；首页锅炉调温原位回读无额外确认行/Toast；安全与阻塞提醒禁用瞬态 Toast。
- **曲线统一渲染与编辑器直输底线**：工厂曲线与自定义曲线必须共用统一平滑渲染链路（`CurveStageSplinePlanner` + `CurveStageSparklineView`，同逻辑 Fritsch–Carlson 单调三次样条 + 混合压力/流速段 C¹ 渐变过渡桥与双单位轴标），禁止维护第二套折线画布；曲线与序列编辑器所有数值参数统一使用 `HoyiNumericStepperRow`（同时支持 `>=48×48pt` 步进与键盘直接键入、范围钳位与非法回滚）。
- **出液净重与多协议 AI 不变量**：`BeverageWeightEstimator` 严格纯展示/记录，严禁触发去皮、停泵或授控机许可，禁止跨 `beverageSegmentId` 插值，老记录无 sidecar 时不伪造净液重；OpenAI `gpt-6*`/`gpt-7*`/`*-codex*`/`o3-pro*`/`o4-pro*` 走无状态（`store: false`）`/v1/responses` 且不发 `reasoning.effort = "none"`，`api.openai.com` 使用 `max_completion_tokens`，非 DeepSeek 不发 `reasoning_content`，连接测试预留 `>= 256` tokens；Gemini 3/4 使用 `thinkingLevel`（Gemini 2.5 保留 `thinkingBudget`）；AI 单杯分析须引导交叉查阅 `custom_curve_document`（同时支持 `factory-v3-*` 工厂曲线与 `draft-*` 自定义曲线），`extraction_samples` schema 须显式声明 `limit` 默认 `500` 防小分页翻页；`AiChatEngine` 默认采用不限工具步数与总时长配置（`AiRequestBudgetConfiguration.unlimited`，单次请求读超时 `180s`，随时支持人工即时取消）；仅当显式配置工具额度且触顶时，对超额调用返回 `tool_budget_reached` 并以 `tools: []` 优雅收尾（无视空列表仍调工具时触发 `.toolLimit` 硬熔断），诊断仅记闭集非敏感 `ai.tool_executed` / `ai.tool_budget_finalizing`。AI 写入提案须遵守同轮先读后改（Read-Before-Mutate）、单轮最多 6 张确认卡片与风险分级撤销，严禁静默改库或控制硬件；豆仓采用 v4 软删除模型（无删除时自动降级 v3 兼容旧版），`BeanShelf` 同步绝不复活已删豆子。
- **AI 语言跟随界面设置**：自动 AI 单杯三行点评（`ShotReviewWire`、离线 Mock `AiMockDemoEngine`）与 HOYI.AI 交互对话提示词（`AiPromptTemplates`）必须显式绑定当前 App 显示语言（`localeIsZh`：简体中文 / English），保持固定 ASCII JSON 键名同时明确约束输出正文语言，严禁硬编码英文提示词依赖模型猜测语言。
- **连秤停泵余滴终重与非阻塞回写**：连秤萃取（含预测提前停泵）结束瞬间立即落盘结束态并释放待机/交互，同时由 `PostStopDripObserver` 在非阻塞只读窗口观察余滴稳定（零 BLE 写指令，与 `machineWritePendingBusy` / 控机互斥完全解耦）；余滴落定后通过 `ShotHistoryStore.updateFinalWeight` / `BrewJournalStore.updateFinalWeight` 与尾端 `brewing: false` 采样点原子回写最终成杯净重，严禁篡改 `elapsedMs` 或用户品鉴笔记；保留严格滞后自学习防污染门禁（提前拿杯保留拿杯前峰值写入历史但绝不污染 `AdaptiveStopLagStore`；`> +15.0 g` 碰秤跳变与 `scaleEpoch` 切换直接放弃覆写），并在有界余滴窗口结束后再触发自动 AI 点评与跨端同步。
- **历史对账、AI/MCP 元数据与测试时钟**：`AppShellStore.refreshHistory()` 必须将非 `.notStarted` 的 `ShotHistoryStore` 记录对账至 `BrewJournalStore`（保留用户品鉴笔记），HOYI.AI 与 Open MCP 只读历史查询均须走 `BrewJournalStore.mergedWithShotHistory` 兜底并输出 `curveName`/`slot`/`slotLabel`/`stopReason`；AI 提示词引用字段名必须与 `DomainReadOnlyQuery` 实际 JSON 键 1:1 一致，且须明确萃取结束判定以 `extraction_history` 为准（不把 `0x80` 末行 `brewing: true` 误判为未结束）；单测写入 `ShotHistoryStore` 须注入确定性 `nowMs` 或使用相对当前时间 180 天内时间戳（避免被 `trimEntries` 裁剪）。
- **Schema 4 高级液重曲线与单一仲裁不变量**：1–20 段高级曲线（`HotSwitchFramePolicy` + `HotSwitchExecutionController`）执行时必须向基础 `ExtractionController.start` 传 `targetHundredthsGram = 0`（防双仲裁竞态提前停机）与 `requirePreflightTareBaseline = profile.requiresScale`；本机左拨杆绑定仅在 `0x08` 档位解锁；Share v3（`maxSupportedVersion = 3`）解码先校验 CRC 再判版本；余滴回写终重更新 `stage-markers-<id>.tsv` 时须重算 SHA-256 重绑；AI/MCP 曲线读写遵守 32 KiB 体积上限及 Schema 4 防降级护栏。
- **吧台活体中控不变量（预热 ETA / 声学雷达 / OLED 暗屏）**：`PreheatEtaEstimator` 冷重连（`deficit >= 5°C`）须清空浸润态、遥测断档超宽限暂停、`!inBand` 永不报 `.ready`；本地通知仅在用户显式开启时懒申请 `UNUserNotificationCenter` 权限并在 Mock 沙盒静默抑制；`BrewAcousticSynthPlayer` 纯内存 PCM 串行队列须在共享锁下以单调 `enqueuedSeq`/`lastHandledSeq` 防 `finishQueue` 竞态丢播；`ChannelingDetector` 在程序化切段/降压后强制 2.5s 静默抑制并重置阻力基线；`BaristaOledCurtainView` 仅在无告警空闲且具备实时遥测时压暗亮度（首次捕获、只降不升、点击/放杯唤醒/告警/退后台/`onDisappear` 均幂等恢复）。
- **无底录像、开放相机协议、统一音效与 5 分组设置不变量**：`ShotMediaStore` 默认 `30` 段 / `1 GiB` 滚动缓存，收藏受配额保护（`pinBudgetExceeded`）并在 `refreshHistory()` 中随 `ShotHistoryStore` 30 天裁剪同步回收孤儿文件；`OpenHOYI Shot Camera v1`（`_openhoyi-cam._tcp`）复用 `SyncSigner` 请求头与 `bt`/`app` 跨沙盒过滤，伴侣端退出全屏即对 `/snapshot`/`/start`/`/stop` 硬返回 `409 COMPANION_INACTIVE`（前台继续放行 `/clip/{clipId}` 补拉），进入伴侣模式时由 `AppShellStore` 暂停本机 BLE 自动重连并断开空闲外设（`ShotCaptureCoordinator` 自身保持零 BLE 写句柄）；`ShotVideoKeyframePlanner` 对越界遥测锚点严格跳过绝不 `clamp`（未校准降级均匀 `V+XX.Xs`），`AiWireJSON.ensureVisionAllowed` 按实际 `request.modelId` 判定，`ShotReviewPreferences` Keychain Grant v2 绑定 `(profileId, normalizedBaseURL, credentialEpoch)` 自动重置并保留 `revocationUnconfirmed` 告警；前台音频统一走 `HoyiAudioSessionCoordinator`（`.playback` + `.mixWithOthers`/`[.mixWithOthers, .duckOthers]`，禁用 `.ambient`）；`AppSettingsM1View` 保持 5 分组宽屏 `268pt` 边栏 / 窄屏 `NavigationStack` 骨架并将 `.fileExporter`/`.fileImporter`/恢复弹窗锚定在根视图层。
- **硬核萃取实验台不变量（神杯拟合 / 防剧透盲测 / P–Q 联动与复现度）**：`LeverToAutoCurveFitter` 仅在源杯含真实 `beverageHundredthsGram` 净液重证据时生成严格递增 `.weight` 切段，无秤源杯必须标记 `degradedWithoutScale = true` 并诚实降级 `.water`/`.time`，全段强制通过 `AdvancedCurveProfile.validate()` 与 `HotSwitchFramePolicy.permits()`；盲测未揭晓阶段（`.setup`/`.brewing`/`.tasting`）UI 与 AI 桥接仅允许消费 `BlindCuppingPresentationModel.visibleCups`（强制置空真值变量/曲线/水温），揭晓时固化 `BlindCupShotSnapshot` 抵御 30 天历史裁剪，豆单 `brewNotes` 写入须带 `[盲测 <shortId>]`/`[Blind <shortId>]` 幂等标签防重复追加；`ShotPhasePortraitCanvasView` 复用 `HorizontalChartScrubOverlay` 并严格保证 `externalCursorElapsedMs` 外部视频推动不反向触发 `onScrubElapsedMsChanged` 死循环；`ShotConsistencyScorer` 排除自身、同曲线 Ghost 优先于近 5 杯中位基线，有效基准 `< 1` 杯时必须返回 `.insufficientBaseline`（`score == nil`）绝不编分，并与 `DomainReadOnlyQuery` / `AiPromptTemplates` 键名 1:1 对齐。

## 5. 真机栈深度防闪退与举一反三排查红线

- **SwiftUI 浅类型树与 Release 二进制门禁**：iOS 真机主线程栈仅 `1 MB`（Simulator 为 `8 MB` 无法暴露）。共享容器（如 `HoyiGroupedSection` / `HoyiGroupedRow`）严禁暴露深层嵌套泛型 `View` 参数，复杂视图静态分区边界必须加 `.hoyiTypeBoundary()`；每次产出 Release `arm64` 安装包前，必须对二进制执行全符号类型深度审计（`nm -U` + `swift demangle`），要求 `DEMANGLE_BAILOUTS = 0` 且 `MAX_DEMANGLED < 12,000`。
- **遇到 Bug 必须举一反三全仓盘点**：修复任意 BLE、状态机、渲染或交互缺陷前，必须先全仓检索同类调用点与兄弟路径（如同步盘点所有帧写入点、所有数值编辑器、所有曲线画布、所有回读阻塞点），一并根治并补齐回归单测，禁止只修单点表象。

## 6. 双模拟器分片 UI 测试纪律

- **局部优先、禁止盲跑全量排障**：日常功能迭代、Hotfix 或调试测试 helper 失败时，必须优先使用 `bash scripts/run_dual_sim_uitests.sh --suite <Class[,Class...]>` 或 `--only <TestName>`（1–3 分钟完成双端验证），禁止用连续多轮 7–12 分钟全量基准来排障；仅在里程碑大收口或公共底座大改时执行 `--full`。
- **宿主机并发上限与动态端口**：本机 Apple Silicon 上默认并发上限为 `--workers 2`（4 预热持久化模拟器，含 iPad + iPhone 各 2），禁止默认设为 `--workers 3`（6 模拟器会触发 CPU/WindowServer 争抢反向减速）；涉及局域网服务的 UI 测试必须从 UI 配置读取动态绑定端口，严禁硬编码端口。
