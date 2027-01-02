# OpenHOYI iOS / iPadOS 项目协作规则（AGENTS.md）

个人开源纯 Swift 6 / SwiftUI 仓库（`Venom93Pu/openhoyi-iOS`，GPL-2.0），单 Target Universal（iPad 横屏桌面中控主力 + iPhone 全适配含 iPhone 18 Pro Max），支持免费个人 Apple ID 自签（1 名额）及可选付费签名。

## 1. OpenSpec（SDD）强规范

- **先规格后代码**：新增功能、改协议/BLE/状态机/存储或备份 Schema/权限/端口/打包签名或大改 UI，必先在 `openspec/changes/<change-name>/` 建/更 `proposal.md`、`design.md`、`specs/*/spec.md`、`tasks.md`（事后补录标注 `as-built`）。
- **门禁、归档与默认发布节奏**：提交/合并前必跑 `openspec validate --all --strict --no-interactive`（0 错 0 警，Requirement `<= 500` 字、含 `SHALL`/`MUST` 与 `#### Scenario:`）；里程碑通过全套校验（单测、双模拟器、Release `arm64` 栈深、全历史安全审计）后，默认归档 OpenSpec（过 `--archived --strict`）、同步文档/官网、`--no-ff` 并入 `main` 并以无签名通用 IPA 发布 GitHub Release（仅推 `Venom93Pu/openhoyi-iOS`）。

## 2. 安全、上游与许可证红线

- **零公司信息与本机路径**：严禁任何雇主代码/文档/内网域名/花名/邮箱/工号入仓或入历史；严禁代码/测试/文档/OpenSpec 硬编码本机绝对路径、`file://` 或本地 AI 隐藏目录（外部路径用相对路径或 `OPENHOYI_UPSTREAM`）；严禁在公开仓写入私有伴侣仓 URL。
- **个人 Git 身份与推送审计**：本地固定 `user.name = "Venom93Pu"`、`user.email = "6291759+Venom93Pu@users.noreply.github.com"`；每次 `git push` 前必跑全量 `python3 scripts/audit_public_safety.py`（0 命中）。
- **上游与许可证隔离**：上游 `../openhoyi`（`boolean93/openhoyi`）严格只读，严禁配置其 push 远端，仅推 `Venom93Pu/openhoyi-iOS`；GPL-2.0 严禁照抄 GPL-3.0（如 `decaid`）源码；团队 ID/包名仅放 gitignored `Config/LocalSigning.xcconfig`；密码/密钥/令牌禁入仓/日志/备份；零第三方埋点。

## 3. Universal、沙盒隔离与布局/文案约束

- **单 Target 与范围**：`TARGETED_DEVICE_FAMILY = "1,2"`，禁 Extension / Widget / Live Activity / Associated Domains / Push / CloudKit；排除实体打印机；GitHub Pages 由 `.github/workflows/pages.yml` 部署 `website/`。
- **自适应安全区**：宽屏（`!portrait && width >= 600pt`）左侧固定 Rail（`80..104pt`），双栏阈值 `width >= 840pt && height >= 360pt`；窄屏用底栏 + 单栏；严守灵动岛与 Home Indicator 安全区，底部急停永不遮挡。
- **沙盒与隔离目录**：Mock 落 `Application Support/mock-sandbox/`（断真实 BLE、禁写 `live/`、禁自动重连与非环回相机）；本机偏好（`"devices"` / `"barista_presence_v1"` / `"preheat_slope_v1"` / `"shot_camera_v1"`）禁入 23 组 `PreferenceGroup`；`<sandbox>/shot_media/` 与 `<sandbox>/blind_cupping_v1/` 强制 `0o700` + `isExcludedFromBackup = true` + 拒符号链接且排除出 ZIP / iCloud / LAN。
- **Xcode 与 SwiftUI/UIKit 硬避坑**：
  - `Sources/HoyiApp/` 或 `UITests/HoyiAppUITests/` 增移 `.swift` 必跑 `xcodegen generate`（不提交 `.xcodeproj`）。
  - 持久 `ZStack` Tab 内 `LazyVStack` 绑主题/模式 `.id(...)`（小列表用 `VStack`）；440pt 横屏禁 `LazyVGrid`；`UITextView` 包装覆写 `intrinsicContentSize.width = UIView.noIntrinsicMetric` + `sizeThatFits`；`ScrollView` 横滑图表复用 `HorizontalChartScrubOverlay`（禁 SwiftUI `DragGesture`）。
  - 横屏顶栏控胶囊数防截断；Rail 底卡同轴 `0pt`；端口/ID 用 `Text(verbatim:)`；AI 表格/键值卡复用 `AiMarkdownInlineTextView`；改 UI 先核真视图基元（`BoilerTemperatureDialView` 5×7 `±0.5pt`、`BoilerStabilityBadgeView`）。
  - 可滚动编辑 Sheet 加 `.interactiveDismissDisabled(true)`；含 `TextField` 模态用 `@Environment(\.verticalSizeClass) != .compact` + 宽度切栏（禁 `GeometryReader` 高度翻转丢焦点）。
- **同步与文案底线**：免费自签以 LAN 6-PIN/QR（`NWListener` + Bonjour）为主、付费签名原生私有 iCloud 自动双向拉平，原始数据优先于截图；咖啡机密码、配对令牌与原始 `.mp4` 录像不进 JSON 同步包，AI 密钥默认本机（付费签名可按需开共享钥匙串），但每杯独立 AI 会话与去 EXIF 有界预览图纳入全量跨端同步。应用与官网（`website/`）文案必须自然去 AI 味（禁营销套话、破折号排比与首屏堆砌内部实现词），禁用内部协议词（`OBSERVE`/`TARGET`）、占位词（`待验证`）、设备推荐标语与拗口工程直译（优先对齐上游 `values/*.xml`）；第 5 Tab 统一「设备 / Devices」，底栏独立「电子秤 / Scale」。

## 4. 硬件安全与领域不变量（细则见 `openspec/specs/`）

- **协议与 BLE**：仅固件 `1.1.3`–`1.1.6` 控机，其余 `UNSUPPORTED`；告警掩码 `0xBFFF`（仅 `C16` 非阻断）；GATT 写回调≠执行成功、未知写禁重发（停机补发除外）、出队重算 `beforeDispatch` + `OutboundWritePolicy`、恢复屏障先 `marker`（`F_FULLFSYNC`）再 `record`。仅 `0x40`/`0x80` 更新 `lastCoffeeFrame`/`lastCoffeeAtMs`（`0x83`/睡眠帧禁覆写、`0x80` 不伪造蒸汽温）；`LiveRuntimeBridge` 保持高频采样、未发 `±1°C` 单通道合并，并拆分 `machineWritePendingBusy` 与 `.waitingTemp`；自动重连过 `AutomaticConnectionGate` / `CoffeeAutoConnectFailurePolicy`（手动断开暂停 5 min）。文档与提交须如实区分「单测 / Mock / 真机已验 / 待真机验收」。
- **视觉与曲线**：4 曲线色/4 指标色/告警红/急停红固定不变；三档字号独立 Dynamic Type（`0.9/1.0/1.1x`），字重仅 `300/400/500/550/700`；热区 `>= 48×48pt`；预热卡 `0pt`；调温原位回读；安全告警禁 Toast。工厂/自建曲线统一 `CurveStageSplinePlanner` + `CurveStageSparklineView`；数值参数统一 `HoyiNumericStepperRow`。
- **Schema 4、余滴终重与历史对账**：1–20 段高级曲线调基础 `ExtractionController.start` 必传 `targetHundredthsGram = 0` + `requirePreflightTareBaseline = profile.requiresScale`；左拨杆仅 `0x08` 解锁；Share v3 先 CRC 后版本；AI/MCP 曲线限 32 KiB + 防降级。`BeverageWeightEstimator` 纯展示禁跨 `beverageSegmentId` 插值；`PostStopDripObserver` 非阻塞只读回写终重（不改 `elapsedMs`/笔记、重算 `stage-markers` SHA-256、提前拿杯保峰值不污染 `AdaptiveStopLagStore`、`> +15.0 g`/切秤放弃、结束后再发点评与同步）。`refreshHistory()` 对账至 `BrewJournalStore`，AI/MCP 走 `mergedWithShotHistory`（结束以 `extraction_history` 为准），单测注入确定性 `nowMs` 或 180 天内时间。
- **多协议 AI 与豆仓**：OpenAI `gpt-6*`/`gpt-7*`/`*-codex*`/`o3-pro*`/`o4-pro*` 走无状态 `/v1/responses`（禁 `reasoning.effort = "none"`）、`api.openai.com` 用 `max_completion_tokens`、非 DeepSeek 禁 `reasoning_content`、连通探测 `>= 256` tokens；Gemini 3/4 用 `thinkingLevel`（2.5 用 `thinkingBudget`）。单杯分析交叉查 `custom_curve_document`，`extraction_samples` 默认 `limit = 500`；默认 `AiRequestBudgetConfiguration.unlimited`（读超时 `180s`），有额度触顶发 `tool_budget_reached` + `tools: []` 优雅收尾。写入提案先读后改、单轮最多 6 卡、分级撤销、禁静默改库/控机；自动三行点评与提示词显式绑定 `localeIsZh`（固定 ASCII 键）。豆仓 v4 软删除（无删降级 v3），`BeanShelf` 禁复活已删豆。
- **吧台活体、无底录拍、音效与 5 分组设置**：`PreheatEtaEstimator` 冷重连（`deficit >= 5°C`）清浸润、断档暂停、`!inBand` 禁就绪、通知懒授权且 Mock 静默；`BrewAcousticSynthPlayer` 共享锁单调序号防丢音；`ChannelingDetector` 切段/降压后 2.5s 抑制并重置基线；`BaristaOledCurtainView` 无告警+实时遥测才压暗且全路径幂等恢复。`ShotMediaStore` 默认 30 段 / 1 GiB + 收藏配额 + 随 30 天裁剪清孤儿；`Shot Camera v1` 复用 `SyncSigner` + `bt`/`app` 隔离、退全屏 `409 COMPANION_INACTIVE`（放行 `/clip/{clipId}`）、伴侣态停本机 BLE（协调器零 BLE 写句柄）；关键帧越界跳过不 `clamp`、视觉判定按 `request.modelId`、Grant v2 绑 `(profileId, normalizedBaseURL, credentialEpoch)`；前台音效统一 `HoyiAudioSessionCoordinator`（`.playback` + 混音/闪避，禁 `.ambient`）；`AppSettingsM1View` 5 分组（宽 `268pt` 边栏 / 窄 `NavigationStack`），导入导出/恢复弹窗挂根层。
- **萃取实验台（v0.13.0）**：`LeverToAutoCurveFitter` 仅真液重生成递增 `.weight` 切段，无秤标 `degradedWithoutScale` 降级 `.water`/`.time` 并过校验；盲测未揭晓仅消费 `BlindCuppingPresentationModel.visibleCups`，揭晓固化 `BlindCupShotSnapshot` + `[盲测/Blind <shortId>]` 幂等回写；`ShotPhasePortraitCanvasView` 外部游标禁反向触发拖动回调；`ShotConsistencyScorer` 排除自身、Ghost 优先近 5 杯中位、`< 1` 杯返 `.insufficientBaseline`（`score == nil`）且键名与 AI 1:1 对齐。
- **原生私有 iCloud、`coffee-hub/v1/` 与共享 AI 钥匙串（v0.14.0）**：默认免费自签严禁激活付费 `.entitlements`（付费由 gitignored `Config/LocalSigning.xcconfig` + `Config/OpenHOYI.entitlements.example` 启用）；私有容器固定 `NSUbiquitousContainerIsDocumentScopePublic = false` 且落容器根（非 `Documents/`）；豆仓同步保原子 `"freezeState"` 与墓碑不覆写对端，AI 桥接比对收敛基线保原时钟与 `preferredForBeanCapture`；共享 iCloud 钥匙串默认关闭（关时回写本机槽且不删共享组），共享密钥合并/轮换必递增 `keyRevision` 联动失效 Grant v2；`openhoyi://brew` 仅闲置态切豆（萃取/预热硬拦截）。
- **无底复盘工作室、跨端单杯会话与 AI Harness 2.0（v0.15.0）**：无底视觉对齐用 `48×48` Top-16 紧凑液柱 + 延时静默基线 + 可点击框选液柱 ROI（按 `preferredTransform • displayRotationDegrees` 精确逆映射，按来源持久化至 `shot_camera_v1`）+ 硬件校准因果窗口（`±2.0s` / `edgeCorrelation >= 0.30/0.22`），纯称重秤（如 DiFluid/Felicita/Acaia）校准迷你曲线经 `outflowSeries` 绘出液流速；`ShotReviewMomentExtractor` 仅在已校准视频上提取有效萃取秒数（越界跳过不 `clamp`），历史已保存 AI 报告默认原位原生 Markdown 阅读（与「继续本杯对话」「导出长图（含可选 4 帧关键帧）」三键分离）；`AiToolRegistry` 保留全部 23 个旧工具并增 `shot_review_dossier`（24 本地 / 25 DeepSeek）、`extraction_history` 将 `<= 0` 时间戳归一化为 `nil`、无冲突只读批次并发执行；每杯独立加密会话（`shot-<shotIdSlug>-<slotSlug>.v1` + `:shot:<shotId>` AAD，删杯清理）与去 EXIF 有界预览图（`ai/synced_previews/`，受 `maxJsonFileBytes` 约束）经 `PortableAiSessionSync` 全量跨端同步，iPhone 440pt 横屏顶栏单杯条与滚动区聚焦卡片去重且空会话禁自动滚底。

## 5. 真机栈深度与举一反三红线

- **SwiftUI 浅类型树门禁**：真机主线程栈仅 `1 MB`。共享容器禁暴露深嵌套泛型 `View`，复杂静态分区加 `.hoyiTypeBoundary()`；产出 Release `arm64` 包前必过 `scripts/audit_release_stack_depth.py`（`DEMANGLE_BAILOUTS = 0` 且 `MAX_DEMANGLED < 12,000`）。
- **举一反三盘点**：修任意 BLE/状态机/渲染/交互缺陷前，全仓检索同类路径一并根治并补单测。

## 6. 双模拟器分片 UI 测试纪律

- **局部优先**：日常迭代/排障必用 `bash scripts/run_dual_sim_uitests.sh --suite <Class>` 或 `--only <TestName>`（禁多轮全量排障）；仅大里程碑/公共底座大改跑 `--full`。
- **并发与动态端口**：默认并发上限 `--workers 2`（禁默认 `--workers 3`）；LAN 用例动态读取端口禁硬编码。
