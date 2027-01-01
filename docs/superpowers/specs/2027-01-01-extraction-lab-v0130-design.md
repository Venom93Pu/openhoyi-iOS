# Design: v0.13.0 硬核萃取实验台（Extraction Lab）

**Date:** 2027-01-01  
**Target Version:** `v0.13.0` (on `main` baseline `ba401aa`, post `v0.12.1`)  
**License Boundary:** GPL-2.0 clean-room implementation (zero code copied from GPL-3.0 projects)

---

## 1. Intent & Why

经过 `v0.10.0`（Schema 4 1–20 段液重优先高级曲线）、`v0.11.0`（吧台活体中控）与 `v0.12.0`/`v0.12.1`（无底手柄录拍、5 分组设置与 AI 单轨复盘）后，OpenHOYI 已具备完整的采样、控制与复盘闭环。然而进阶玩家与日常拨粉仍存在三处断点：

1. **手工神杯无法直接工程化复用**：用物理左拨杆拉出一杯风味极佳的萃取后，只能目测回放再手工逐段敲进高级曲线编辑器，门槛高、误差大。
2. **调参实验缺少无偏见盲测工具**：对比研磨度、水温、曲线或粉水比时，界面直接露出曲线名与目标参数导致心理锚定，且品鉴结论散落在单杯笔记里，难以沉淀到豆单和 HOYI.AI 复盘上下文。
3. **时间轴图表难以直观判读粉饼力学状态与稳定性**：`ShotPhysicsDiagnostics` 虽已计算平滑 `P(t)`、`Q_in(t)`、阻力 `R` 与 `dC/dt` 通道尖峰，但缺少 `P–Q` 相平面闭环视图与跨杯量化复现度评分。

`v0.13.0` 以「硬核萃取实验台」为主线，把上述三项能力无缝融入现有历史详情、双杯对比、高级曲线编辑器与 HOYI.AI 只读桥接层，同时严格遵守 `v0.12.1` 确立的 **5 分组设置零膨胀、单一主按钮与双向视频游标** 纪律。

---

## 2. Goals, Non-Goals & Anti-Goals

### Goals
- **左拨杆神杯 → 高级自动曲线克隆（Lever-to-Auto Clone）**：将任意含有效 `0x80` 采样的历史杯（尤其左拨杆手拉杯）拟合为严格合法的 Schema 4 `AdvancedCurveProfile`（1–20 段，通过 `AdvancedCurveProfile.validate()` 与每段 `HotSwitchFramePolicy.permits()`），支持「精简 / 均衡 / 精细」三档实时切换、原始实测 vs 拟合曲线叠加预览、误差摘要，并预填带入 `AdvancedCurveEditorView` 微调保存。
- **控变量盲测实验台（Blind A/B/C Cupping Lab）**：从「历史」顶栏次级入口打开独立全屏 Sheet，支持「现场顺序盲测」与「历史挑杯盲评」双模式、2–3 杯单一控制变量（研磨度 / 冲煮水温 / 曲线配方 / 粉水比）、防剧透遮蔽与随机杯序、盲评打分与偏好勾选、揭晓真相并原子落盘实验档案 + 回写豆单 `brewNotes` 与各杯 `BrewJournalNotes`，并在结果卡提供单一 HOYI.AI 深度解读入口。
- **P–Q 相平面图 + 单杯/双杯复现度评分（Consistency Score）**：
  - 单杯历史详情主图上方增加「时间轴 / P–Q 相平面」极简胶囊切换，复用 `HorizontalChartScrubOverlay` 与 `externalCursorElapsedMs` / `onScrubElapsedMsChanged` 实现与 `ShotVideoPlaybackPanelView` 无底录像的**双向游标联动**；
  - 双杯对比页顶部增加可交互的全宽 A/B P–Q 叠加对比卡与 A vs B 复现度评分；
  - 单杯详情按「已钉选同曲线 Ghost 标杆 → 同豆同曲线近 5 杯中位基线 → 诚实待建立基准」顺序计算 0–100 复现度与 4 项漂移归因，并接入 `DomainReadOnlyQuery` 供 HOYI.AI 与 Open MCP 只读引用。

### Non-Goals
- 不修改 BLE 协议帧格式、固件控制白名单（`1.1.3`–`1.1.6`）、`0xBFFF` 告警掩码、`Unknown` 禁重试规则或 `F_FULLFSYNC` 恢复屏障。
- 不修改 23 组 Android 兼容 `PreferenceGroup`、`AppBackupSpec`、`CloudDriveSyncSpec` 或 `LanFullSyncPathValidator` 白名单。
- 不新增 App Target、Extension、Apple Entitlements、第三方埋点、第 6 个主导航 Tab 或第 6 个设置分组。
- 不在本期实现第三期（豆龄演化/咖啡因/成本/滤芯）或第四期（客人扫码点单/OBS 实时 HUD 叠层导出）。

### Anti-Goals（绝对禁止）
- **禁止破坏 `v0.12.1` 设置页 5 分组与单轨收口**：不往设置页塞新分组或平铺实验台卡片；不在历史详情造第二个等价主按钮或第二个 AI 按钮。
- **禁止伪造数据与虚标能力**：无秤历史杯严禁生成 `.weight` 切段或伪造净液重；有效基准 `< 1` 杯时严禁编造复现度分；`ShotPoint` 无 `leverOpeningPercent` 时不伪造拨杆曲线。
- **禁止盲测剧透**：在盲测未揭晓前，实验台卡片与运行态不得露出真实曲线名、目标水温或被测变量值。
- **禁止手势冲突与深栈闪退**：禁止在 `ScrollView` 内使用 SwiftUI `.simultaneousGesture(DragGesture)` 驱动相平面拖动；禁止在固定小按钮组用 `LazyVGrid`；所有静态分区边界必须包裹 `.hoyiTypeBoundary()`。

---

## 3. Hard Constraints（基于 `AGENTS.md` 与 `v0.12.1`）

1. **Schema 4 协议边界**：`pressureConstant`/`pressureFollow` 目标 `10...120`（`1.0...12.0 bar`），`flow` 目标 `10...100`（`1.0...10.0 mL/s`），`bloom` 必须 `targetTenths == 0 && exitType == .time`；`.weight` 切段 `50...20000`（步进 `10`，即 `0.1g`）且全段严格递增；`.time` `1...120s`；`.water` `50...3000`（步进 `10`，即 `1mL`）；温度 `75...105°C`。
2. **沙盒物理隔离**：盲测实验档案落盘至 `StorageSandbox.blindCuppingDirectory`（`<root>/blind_cupping_v1/`，POSIX `0o700` + `isExcludedFromBackup = true` + 拒绝符号链接），严隔 `live/` 与 `mock-sandbox/`，不进入 23 组 `PreferenceGroup` 与跨端备份白名单；揭晓时固化各杯摘要快照，避免 `ShotHistoryStore` 30 天滚动裁剪导致实验档案失效。
3. **音频与触控规范**：若盲测需要提示音，仅经 `HoyiAudioSessionCoordinator`（`.playback + [.mixWithOthers]`，禁用 `.ambient`）；全部可点击控件实测 `>= 48×48pt`；可滚动模态 Sheet（克隆预览、盲测实验台、编辑器）加 `.interactiveDismissDisabled(true)`；440pt 竖屏 / 956×440pt 横屏尊重灵动岛与底部安全区且不遮挡急停按钮。
4. **验证与安全门禁**：OpenSpec `openspec validate --all --strict --no-interactive` 0 错 0 警；Release `arm64` 栈深审计 `DEMANGLE_BAILOUTS = 0` 且 `MAX_DEMANGLED < 12,000`；`python3 scripts/audit_public_safety.py` 0 命中；真实硬件热切物理贴合度按规则明确标注 `待真机验收`。

---

## 4. Approaches Considered & Decisions（已拍板：1A / 2A / 3A / 4A）

| 决策项 | 备选方案与取舍 | 已拍板方案 |
|---|---|---|
| **1. 左拨杆拟合分段与降级** | B 固定 10–18 段过于碎裂、热切频繁难微调 | **1A**：三档实时切换（精简 3–4 段 / **默认均衡 5–8 段** / 精细最多 16 段），输出 RMSE 与峰值偏差；`P < 0.8 bar` 且低流静置映射 `bloom`；有秤默认 `.weight` 切段，无秤自动降级 `.water`/`.time` 并明示；历史详情次级入口进入预览弹窗，确认后预填打开 `AdvancedCurveEditorView`。 |
| **2. 控变量盲测入口与形态** | B 藏在豆仓详情路径深、跨豆不顺；C 仅现萃限制复盘与 Mock 测试 | **2A**：挂在「历史」顶栏次级入口打开独立全屏 Sheet（零第 6 Tab、零设置膨胀），支持「现场顺序盲测 + 历史挑杯盲评」双模式，全程遮蔽差异参数与真实曲线名，揭晓后落盘独立档案（含快照）+ 追加豆单 `brewNotes` + 写入各杯 `BrewJournalNotes`，并在结果卡放唯一 AI 解读入口。 |
| **3. P–Q 相平面位置与交互** | B 折叠在「粉饼状态分析」内，与无底视频同屏对照需多点且易滚出视口 | **3A**：单杯主图上方加「时间轴 / P–Q 相平面」胶囊切换，直接复用 `HorizontalChartScrubOverlay` 与 `externalCursorElapsedMs` / `onScrubElapsedMsChanged` 实现与 `ShotVideoPlaybackPanelView` 双向游标联动；双杯对比顶部增加全宽 A/B P–Q 叠加对比卡。 |
| **4. 复现度评分基准与冷启动** | B 全量同曲线均值易被早期试验杯或不同豆子拉偏 | **4A**：双杯对比恒算 A vs B；单杯详情优先采用**已钉选的同曲线 Ghost 标杆**，其次取同曲线（优先同豆）最近最多 5 杯中位基线；有效基准 `< 1` 杯时诚实显示「待建立基准」，绝不编分。包含预浸泡 / 峰值压力 / 阻力稳定度 / 收液流速与耗时 4 项漂移归因，并接入 `DomainReadOnlyQuery`。 |

---

## 5. Module Architecture & Exact Contracts

### 5.1 Lever-to-Auto Curve Fitting (`HoyiData` + `HoyiPresentation`)
- **Pure Fitting Engine (`Sources/HoyiData/LeverToAutoCurveFitter.swift`)**：
  - `public enum CurveFitGranularity: String, CaseIterable, Codable, Equatable, Sendable { case simple, balanced, detailed }`
    - 目标段数预算：`.simple`（`3...4`）、`.balanced`（`5...8`，默认）、`.detailed`（`8...16`，协议上限 `20`）。
  - `public struct CurveFitErrorMetrics: Equatable, Sendable`：`pressureRmseBar: Double`、`peakPressureDeltaBar: Double`、`flowRmseMlPerSec: Double`、`inferredTemperatureC: Int`、`usedScaleWeightExits: Bool`、`bloomStageCount: Int`、`sourceSampleCount: Int`。
  - `public struct CurveFitStageSpan: Equatable, Sendable`：记录每段拟合对应的原始时间窗口 `[startElapsedMs, endElapsedMs]`、原始段内均值 `P`/`Q_in` 及生成的 `AdvancedCurveProfile.Stage`，供叠加对比图与校验直接消费。
  - `public struct CurveFitResult: Equatable, Sendable`：`granularity`、`document: CustomCurveDocument`（Schema 4 合法文档，新 `draft-*` ID）、`profile: AdvancedCurveProfile`、`stageSpans: [CurveFitStageSpan]`、`metrics: CurveFitErrorMetrics`、`degradedWithoutScale: Bool`。
  - **算法步骤（确定性纯函数，零随机、零硬件依赖）**：
    1. 过滤有效 `brewing != false` 且时间单调点（少于 6 点或总时长 `< 2000ms` 抛 `.insufficientSamples`）；
    2. 复用 `ShotPhysicsDiagnostics` 风格零相位平滑得到 `P_s(t)`、`Q_s(t)`；稳态温度取有效区（`P >= 1.5 && Q >= 0.3`，无有效区则取全段中位数）中位补偿温度并钳位 `75...105°C`；
    3. **静置闷蒸检测**：连续 `>= 2.0s` 且 `P_s < 0.8 bar`、`Q_s < 0.6 mL/s`（且非末段泄压尾）切为独立 `.bloom` 候选段（`targetTenths = 0`，`exitType = .time`，时长四舍五入钳位 `1...120s`）；
    4. **非闷蒸段最优切分（Bottom-Up 合并 / DP）**：从初始 `1s` 微片按相邻压力/流速加权 L2 误差代价迭代合并，直至总段数收敛至档位上限（并保证段数 `<= 20`）；
    5. **动作判定与协议钳位**：若段内为尾段且压力持续走低但流速更稳（`CV(Q) < CV(P) * 0.75` 且均值 `Q >= 1.0`）选 `.flow`（`10...100`）；若压力明显下降斜率（`< -0.35 bar/s`）选 `.pressureFollow`；其余选 `.pressureConstant`（均钳位 `10...120`）；
    6. **切段条件映射与单调性保证**：检测源杯是否具备连续合法净液重证据（存在 `beverageHundredthsGram >= 50` 且末值 `>= 100`，或存在非零正增长 `weightHundredthsGram` 仅作为已确认净液重时才用 `beverageHundredthsGram`——遵循 `AGENTS.md` 不伪造净液重红线，仅当存在 `beverageHundredthsGram` 净液重证据时启用 `.weight`！）：
       - 有净液重证据：非闷蒸段若段末净液重较上一段净液重切段增量 `>= 0.5 g`（`50` 百分克），则生成 `.weight`（步进 `10`），并经 `withMonotonicWeights()` 保障严格递增，末段即停机目标；未达 `0.5g` 增量的早期浸润段按 `.time` 或 `.water` 切段；
       - 无净液重证据：`degradedWithoutScale = true`，优先生成 `.water`（段内增量 `>= 5 mL`，钳位 `50...3000` 步进 `10`），否则 `.time`（`1...120s`）；
    7. 调用 `profile.validate()`、`doc.validate()` 及逐段 `HotSwitchFramePolicy.permits(...)` 硬断言，保证 100% 输出合法 Schema 4 曲线。

### 5.2 P–Q Phase Portrait & Consistency Score (`HoyiData` + `HoyiPresentation`)
- **P–Q 相平面投影 (`Sources/HoyiPresentation/Chart/ShotPhasePortraitProjection.swift`)**：
  - 直接消费 `ShotPhysicsDiagnostics.analyze(points:curve:)` 与原始 `[ShotPoint]`；
  - 输出：`points: [PhasePortraitPoint]`（同时保存 `smoothedPressureBar`/`smoothedWaterFlowMlPerSec` 用于流畅绘制与原始 `rawPressureBar`/`rawWaterFlowMlPerSec`/`leverOpeningPercent`/`beverageGrams` 用于零插值游标读数、`stageBand: Int`、`inEffectiveZone: Bool`、`resistanceBarPerMlS: Double?`、`isChannelSpike: Bool`）、`maxFlowAxis: Double`（默认不小于 `4.0 mL/s`）、`maxPressureAxis: Double`（固定 `12.0 bar`）、`isoResistanceLines: [Double]`（`[2, 4, 6, 10]`）；
  - 提供 `nearestIndex(forElapsedMs:)` 与 `nearestIndex(forPlotPoint:)` 供 `HorizontalChartScrubOverlay` 和 `ShotVideoPlaybackPanelView` 双向定位。
- **复现度评分引擎 (`Sources/HoyiData/ShotConsistencyScorer.swift`)**：
  - `public enum ConsistencyBaselineKind: String, Codable, Equatable, Sendable { case pinnedGhost, recentCurveMedian, comparisonShot, insufficientBaseline }`
  - `public struct ConsistencyFactorScore: Equatable, Codable, Sendable`：`id`（`preinfusion` / `peak_pressure` / `resistance_stability` / `finish_flow_and_time`）、`score: Int`（`0...100`）、`deltaValue: Double?`、`unit: String`、`summaryZh: String`、`summaryEn: String`。
  - `public struct ShotConsistencyReport: Equatable, Codable, Sendable`：`score: Int?`（`nil` when `.insufficientBaseline`）、`baselineKind`、`baselineShotIds: [String]`、`baselineSampleCount: Int`、`baselineLabelZh: String`、`baselineLabelEn: String`、`factors: [ConsistencyFactorScore]`。
  - **基准选取（4A）**：
    1. 若存在 `pinnedGhostShotId` 且该杯 `id != target.id`、`status == .ended`、`curveId == target.curveId` 且样本有效 → `.pinnedGhost`；
    2. 否则在历史 `status == .ended` 且样本有效且 `id != target.id` 且 `curveId == target.curveId` 中优先取同 `beanId`（不足再补跨豆同曲线）最近最多 5 杯计算各特征中位数 → `.recentCurveMedian`；
    3. 有效基准杯 `< 1` → `.insufficientBaseline`（`score = nil`, `factors = []`）；
    4. 双杯对比入口调用 `scorePair(primary:reference:)` 恒返 `.comparisonShot`。
  - **四项加权评分（0–100，确定性纯函数）**：
    - 预浸泡（`20%`）：对比首滴时间（无秤则退化为达到 `>= 2.0 bar` 建压耗时）与前 8s 累计进水量偏差；
    - 峰值压力（`25%`）：对比有效区峰值压力（bar）与达峰时刻偏差；
    - 阻力稳定度（`30%`）：对比 `meanPuckResistance`、`resistanceSlopePerSec` 偏差，并按超出基准的 `transientChannelSpikeCount` 扣分；
    - 收液流速与耗时（`25%`）：对比有效区尾 30% 平均流速与总萃取耗时（有净液重时纳入终液重偏差）。
  - **DomainBridge / AI / MCP 1:1 暴露**：在 `DomainReadOnlyQuery` 扩展 `consistencySummaryObject(_:)` 并在 `extraction_history`（按需注入 `consistencyByShotId`）与 `AiPromptTemplates` 中声明 1:1 键名（`consistencyReport`: `score`, `baselineKind`, `baselineSampleCount`, `factors`）。

### 5.3 Blind A/B/C Cupping Store & Anti-Spoiler Workflow (`HoyiData` + `HoyiApp`)
- **沙盒目录 (`Sources/HoyiData/StorageSandbox.swift`)**：
  - 新增 `public var blindCuppingDirectory: URL { rootDirectory.appendingPathComponent("blind_cupping_v1", isDirectory: true) }`，纳入 `allSubdirectories` 并在 `prepareDirectories()` 中调用 `hardenBackupExcludedDirectory(blindCuppingDirectory)`（`0o700`、`isExcludedFromBackup = true`、拒绝符号链接）。
- **持久化仓库 (`Sources/HoyiData/BlindCuppingStore.swift`)**：
  - `public enum BlindControlVariable: String, CaseIterable, Codable, Equatable, Sendable { case grind, temperature, curve, ratio }`
  - `public enum BlindSessionSourceMode: String, Codable, Equatable, Sendable { case liveBrew, historyPick }`
  - `public enum BlindSessionPhase: String, Codable, Equatable, Sendable { case setup, brewing, tasting, revealed }`
  - `public struct BlindCupShotSnapshot: Codable, Equatable, Sendable`：固化揭晓快照（`shotId`, `elapsedMs`, `finalWeightHundredthsGram`, `meanResistance`, `peakPressureBar`, `consistencyScore`, `recordedAtMs`），确保 30 天历史裁剪后仍可完整查阅与供 HOYI.AI 复盘。
  - `public struct BlindCupEntry: Codable, Equatable, Identifiable, Sendable`：`id`, `blindCode`（`"A"`/`"B"`/`"C"`）, `actualVariableLabel`（仅在 `revealed` 时向 UI 暴露）, `actualCurveId`, `actualTemperatureC`, `shotId`, `snapshot`, `rating`, `flavorTags`, `tastingNote`。
  - `public struct BlindCuppingSession: Codable, Equatable, Identifiable, Sendable`：`id`, `createdAtMs`, `revealedAtMs`, `sourceMode`, `phase`, `controlVariable`, `beanId`, `beanName`, `baselineSummary`, `shuffled`, `cups`, `preferredCupCode`, `wroteBeanNotes`, `wroteJournalNotes`, `conclusionSummary`。
  - `public actor BlindCuppingStore`：原子 `F_FULLFSYNC` 持久化至 `<sandbox>/blind_cupping_v1/sessions_v1.json`（保留最近 100 场实验），防符号链接与路径越界，支持 `loadSessions()`, `saveSession(_:)`, `deleteSession(id:)`, `recentRevealedSessions(limit:)`。
  - **防剧透契约**：提供纯投影 `BlindCuppingPresentationModel.visibleCups(for session:)`——只要 `session.phase != .revealed`，强制将 `actualVariableLabel`、`actualCurveId`、`actualTemperatureC` 脱敏为 `nil`，视图层无法意外渲染真值！
  - **揭晓原子回写 (`AppShellStore+V013ExtractionLab.swift`)**：
    1. 写入 `BlindCuppingStore`（含每杯 `BlindCupShotSnapshot`）；
    2. 可选追加单行中文/英文结论至 `BeanMetadataStore` 对应豆子的 `brewNotes`（带幂等标记 `[盲测 <shortId>]` 防重复追加）；
    3. 可选更新各关联 `shotId` 在 `BrewJournalStore` 的评分与风味速记（保留既有字段不清空）；
    4. 结果卡唯一按钮 `openAiBlindCuppingReview(session:)` 复用 `openAiWorkbench(initialPrompt:)` 注入结构化已揭晓摘要（`dataOnly` 边界）进入 HOYI.AI 对话。

### 5.4 UI Surface Integration & `v0.12.1` Compliance (`HoyiApp`)
- **历史详情 (`HistoryListAndDetailView.swift`)**：
  - `HistoryToolbarStrip` 新增紧凑次级胶囊按钮 `盲测实验台`（`history_blind_cupping_button`）；
  - 主图上方新增 `时间轴 / P–Q 相平面` 胶囊切换（`history_chart_mode_timeline` / `history_chart_mode_pq`）；选中 `P–Q 相平面` 时渲染 `ShotPhasePortraitCanvasView`，共享 `videoCursorElapsedMs` 与 `chartScrubSeekRequest` 双向联动；
  - 主图下方插入紧凑 `ShotConsistencyCardView`（`history_consistency_card`），支持 Ghost 标杆 / 近 5 杯中位 / 冷启动诚实降级；
  - 第二行次级操作区与 `钉选为 Ghost` 并列新增次级按钮 `克隆为高级曲线`（`history_clone_to_advanced_button`），不与「海报 / CSV」争抢主按钮；
  - 不触碰 `ShotVideoPlaybackPanelView`（继续保持零 AI 按钮）与 `AiAutoShotReviewCardView`（继续保持唯一 AI 深度复盘主按钮）。
- **克隆预览弹窗 (`Sources/HoyiApp/Curves/LeverToAutoCloneSheetView.swift`)**：
  - `.interactiveDismissDisabled(true)` + `.presentationSizing(.page)`（iOS 18+）；
  - 3 档拟合按钮（非懒加载 `HStack`，`>= 48×48pt`）、实测 vs 拟合叠加 `Canvas`、误差摘要与无秤降级提示、分段清单、唯一主按钮「进入高级曲线编辑器微调」→ 以 `prefill` + `aiDraftBanner` 打开 `CurveEditorSheetHost`（高级模式）。
- **盲测实验台 (`Sources/HoyiApp/History/BlindCuppingLabSheetView.swift`)**：
  - `.interactiveDismissDisabled(true)` + `.presentationSizing(.page)`；
  - 4 步可回溯状态机（设定变量 → 防剧透萃取/挑杯 → 盲评速记 → 揭晓与回写）+ 历史盲测记录抽屉；
  - 现场盲测触发萃取时复用现有 `AppShellStore` 安全门禁（固件白名单、告警掩码、`requiresScale`），并在实验台罩层内隐藏曲线名与差异变量值；若未连接咖啡机，在 Mock/离线态明确提示并允许无缝切换「历史挑杯盲评」或 Mock 模拟萃取。
- **双杯对比 (`DualShotComparisonView.swift`)**：
  - 顶部新增可展开/切换的全宽 `DualShotPhasePortraitCardView`（`comparison_pq_card`）与 A vs B `ShotConsistencyCardView`（`comparison_consistency_card`），共享现有 `scrubbedTimeMs` 时间轴与 `HorizontalChartScrubOverlay`。
- **设置页零变更**：`AppSettingsM1View` 与 `SettingsCategory` 保持 5 分组完全不动。

---

## 6. Verification & Real-Hardware Boundaries

| 验证域 | 自动化手段 | 验收口径 |
|---|---|---|
| `LeverToAutoCurveFitter`（三档拟合、低流 `bloom`、有秤 `.weight` 单调、无秤 `.water`/`.time` 降级、每段 `HotSwitchFramePolicy.permits`、不足样本报错） | `swift test --filter LeverToAutoCurveFitterTests` | SwiftPM 单测全覆盖 |
| `ShotConsistencyScorer` & `ShotPhasePortraitProjection`（Ghost 优先、近 5 杯中位、冷启动 `nil` 绝不编分、双杯对比、相平面等阻力与尖峰标注、游标双向定位） | `swift test --filter ShotConsistencyAndPhaseTests` | SwiftPM 单测全覆盖 |
| `BlindCuppingStore` & 沙盒隔离（`0o700`、`isExcludedFromBackup`、symlink 拒绝、Live/Mock 隔离、未揭晓强脱敏、30 天裁剪后快照完整、23 组 `PreferenceGroup` 零改动） | `swift test --filter BlindCuppingStoreTests` | SwiftPM 单测全覆盖 |
| `DomainReadOnlyQuery` 复现度字段与盲测汇总序列化、1:1 AI 提示词键名一致性 | `swift test --filter DomainReadOnlyQueryTests` & `swift test` 全量 | SwiftPM 单测全覆盖 |
| 双端 UI（iPad 11" 横屏 + iPhone 18 Pro Max 竖屏：P–Q 切换与视频联动、克隆三档切换进编辑器、盲测 4 步闭环、双杯 A/B 相平面、设置 5 分组零回归、`>=48×48pt`） | `bash scripts/run_dual_sim_uitests.sh --suite M9ExtractionLabUITests,M2SettingsAndBackupUITests,M8ShotVideoCaptureUITests --workers 2` | 双模拟器 Mock UI 已验 |
| OpenSpec 严检、Release `arm64` 栈深审计、公开仓安全审计 | `openspec validate --all --strict --no-interactive`、`python3 scripts/audit_release_stack_depth.py`、`python3 scripts/audit_public_safety.py` | 强门禁 0 违规 |
| 实机左拨杆克隆曲线在实体 HOYI 上执行 `0x02` 多段热切的实际压力跟踪误差、实体盲测现场连续出杯体验 | 实体 HOYI 咖啡机 + 蓝牙电子秤实测 | **`待真机验收`** |
