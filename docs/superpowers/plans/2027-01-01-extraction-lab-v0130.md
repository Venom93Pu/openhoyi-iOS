# v0.13.0 硬核萃取实验台（Extraction Lab）Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 `v0.12.1` 主干之上交付 v0.13.0 硬核萃取实验台三大功能：左拨杆神杯 → Schema 4 三档拟合克隆、控变量防剧透盲测实验台（含沙盒持久化与豆单/日志回写）、以及与无底视频双向联动的 P–Q 相平面图和 0–100 复现度评分。

**Architecture:** 所有拟合、相平面投影、复现度评分、脱敏投影与沙盒存储均作为零 BLE 依赖的纯 Swift 模块落盘在 `HoyiData` 与 `HoyiPresentation`，以 SwiftPM 单元测试全覆盖；`HoyiApp` 仅负责状态编排（`AppShellStore+V013ExtractionLab.swift`）和浅类型树 SwiftUI 视图（复现现有 `HorizontalChartScrubOverlay`、双向视频游标与 `CurveEditorSheetHost` 预填通道），严格保持设置页 5 分组零变更。

**Tech Stack:** Swift 6.0, SwiftUI Canvas, UIKit `HorizontalChartScrubOverlay`, Swift Testing (`swift test`), XcodeGen, OpenSpec CLI, Dual-Simulator XCUITest (`--workers 2`).

**Spec:** `docs/superpowers/specs/2027-01-01-extraction-lab-v0130-design.md` & `openspec/changes/v0130-extraction-lab/specs/extraction-lab-v0130/spec.md`

## Global Constraints

- **协议与安全红线**：不修改 BLE 帧、固件控制白名单（`1.1.3`–`1.1.6`）、`0xBFFF` 告警掩码、`Unknown` 禁重试或 `F_FULLFSYNC` 恢复屏障；拟合生成的 Schema 4 曲线每段必须通过 `AdvancedCurveProfile.validate()` 与 `HotSwitchFramePolicy.permits()`。
- **存储与兼容红线**：`PreferenceGroup.allCases.count == 23` 零改动；`AppBackupSpec`、`CloudDriveSyncSpec`、`LanFullSyncPathValidator` 白名单零改动；盲测档案落盘 `<sandbox>/blind_cupping_v1/`（POSIX `0o700`、`isExcludedFromBackup = true`、防符号链接、Live/Mock 物理隔离）。
- **`v0.12.1` 架构与文案纪律**：`AppSettingsM1View` 5 分组零变更；历史详情维持唯一主按钮「海报 / CSV」与唯一 AI 复盘按钮；盲测 AI 解读仅位于盲测结果卡内；禁用工程黑话（如「预热爬坡」「安全护栏」）与内部枚举词；无秤杯绝不伪造净液重或 `.weight` 切段；冷启动有效基准 `< 1` 杯时绝不编造复现度分。
- **Universal UI 与真机栈深红线**：适配 iPad 11" 横屏与 iPhone 18 Pro Max（`440×956pt` / `956×440pt`）；全部触控区 `>= 48×48pt`；固定小按钮组禁 `LazyVGrid`；`ScrollView` 内水平拖动复用 UIKit `HorizontalChartScrubOverlay`（禁 SwiftUI `DragGesture`）；可滚动模态 Sheet 加 `.interactiveDismissDisabled(true)`；静态分区加 `.hoyiTypeBoundary()`；Release `arm64` 栈审 `DEMANGLE_BAILOUTS = 0` 且 `MAX_DEMANGLED < 12,000`。
- **工程门禁与安全**：新增/移动 `Sources/HoyiApp/` 或 `UITests/` `.swift` 文件后必须运行 `xcodegen generate`；提交前通过 `openspec validate --all --strict --no-interactive` 与 `python3 scripts/audit_public_safety.py`（0 命中）；GPL-2.0 纯净实现；实机热切物理跟踪误差与实体连续盲测标 `待真机验收`。

## Review Focus

1. **无秤历史杯或全零/短于 2s 样本触发拟合**：`LeverToAutoCurveFitter` 对样本不足必须返回明确错误 `.insufficientSamples`（不崩溃、不产出空段），对无 `beverageHundredthsGram` 净液重杯必须设置 `degradedWithoutScale == true` 且所有切段严格落于 `.water`/`.time` 且每段合法（Task 1 回归测试覆盖）。
2. **盲测未揭晓阶段防剧透与 30 天历史裁剪幸存**：任意处于 `.setup`/`.brewing`/`.tasting` 阶段的 `BlindCuppingSession` 经 `BlindCuppingPresentationModel.visibleCups` 投影后不得泄露 `actualVariableLabel`/`actualCurveId`/`actualTemperatureC`；揭晓后即使源 `ShotHistoryStore` 记录被 30 天裁剪，盲测档案里的 `BlindCupShotSnapshot` 仍完整可读（Task 3 回归测试覆盖）。
3. **豆单 `brewNotes` 重复点击保存导致结论重复追加**：`AppShellStore.commitBlindCuppingReveal` 必须以 `[盲测 <shortId>]` / `[Blind <shortId>]` 幂等标签防重复写入，且不得覆盖用户原有豆单笔记或单杯 `BrewJournalNotes` 既有字段（Task 5 回归测试覆盖）。
4. **单杯复现度冷启动、跨曲线隔离与自比较防呆**：`ShotConsistencyScorer` 绝不能把自身计入基准、绝不能把其他 `curveId` 的 Ghost 标杆误作同曲线基准，有效基准为 0 时必须返回 `.insufficientBaseline` 与 `score == nil`（Task 2 回归测试覆盖）。
5. **P–Q 相平面全零/单点/非有效区样本与视频游标防回环**：输入空点、单点或全部低于 `1.5 bar` 的点集时 `ShotPhasePortraitProjection` 必须安全降级无 NaN/除零；历史详情中视频播放推送 `videoCursorElapsedMs` 与手动拖动 P–Q 触发 `chartScrubSeekRequest` 不得引发反馈死循环（Task 2 & Task 6 覆盖）。

---

### Task 1: `LeverToAutoCurveFitter` 纯函数拟合引擎（`HoyiData`）

**Files:**
- Create: `Sources/HoyiData/LeverToAutoCurveFitter.swift`
- Test: `Tests/HoyiDataTests/LeverToAutoCurveFitterTests.swift`

**Interfaces:**
- Consumes: `ShotPoint`, `ShotPhysicsDiagnostics`, `AdvancedCurveProfile`, `CustomCurveDocument`, `HotSwitchFramePolicy`, `BrewTemperaturePolicy`
- Produces:
  - `public enum CurveFitGranularity: String, CaseIterable, Codable, Equatable, Sendable { case simple, balanced, detailed }`
  - `public enum LeverToAutoCurveFitError: Error, Equatable, Sendable { case insufficientSamples, invalidFittedProfile(String) }`
  - `public struct CurveFitErrorMetrics: Equatable, Sendable`
  - `public struct CurveFitStageSpan: Equatable, Sendable`
  - `public struct CurveFitResult: Equatable, Sendable`
  - `public enum LeverToAutoCurveFitter { public static func fit(points: [ShotPoint], sourceName: String, granularity: CurveFitGranularity = .balanced, localeIsZh: Bool = true, curveId: String = CustomCurveDocument.newId()) throws -> CurveFitResult }`

- [ ] **Step 1: Write failing tests in `Tests/HoyiDataTests/LeverToAutoCurveFitterTests.swift`**

编写 5 个 Swift Testing 测试：
1. `fitsScaledLeverShotAcrossAllThreeGranularities`：构造含 4.5s 2 bar 预浸 + 6s 0.5 bar 低流静置 + 11s 8.6 bar 稳压 + 8.5s 降压收尾（带 `beverageHundredthsGram` 净液重）的 150 点左拨杆轨迹，验证 `.simple`（`3...4` 段）、`.balanced`（`5...8` 段）、`.detailed`（`<= 16` 段）均成功，包含至少 1 个 `.bloom` 段、`degradedWithoutScale == false`、存在严格递增 `.weight` 切段且末段为 `.weight`、压力 RMSE 随精细度递减（`detailed <= balanced <= simple + 0.15`）、反推温度在 `92...94°C`，且每段均通过 `AdvancedCurveProfile.validate()`、`doc.validate()` 与 `HotSwitchFramePolicy.permits(...)`。
2. `degradesHonestlyWithoutScaleBeverageWeight`：清除全部 `beverageHundredthsGram`（仅留原始 `weightHundredthsGram = nil` 或未确认原始秤读数），验证 `degradedWithoutScale == true`、`metrics.usedScaleWeightExits == false`、全段无 `.weight` 切段（全部为 `.water`/`.time`）且仍通过 `validate()` 与 `HotSwitchFramePolicy.permits(...)`。
3. `rejectsTooShortOrEmptySamples`：空数组、5 个点或总时长 `1200ms` 均抛出 `LeverToAutoCurveFitError.insufficientSamples`。
4. `clampsExtremePressuresFlowsAndTemperaturesWithinProtocolBounds`：注入 `14.5 bar` 尖峰、`0.4 bar` 极低压、`110°C` / `60°C` 极端水温，验证输出严格满足压力 `10...120`、流速 `10...100`、温度 `75...105°C` 且每段通过 `HotSwitchFramePolicy.permits(...)`。
5. `handlesMonotonicWeightSpacingAndBloomTimeBounds`：构造 180s 长闷蒸与微小 `0.2g` 段间液重差，验证 `.bloom` 钳位 `<= 120s` 且相邻 `.weight` 切段间距满足 `>= 50` 百分克单调约束。

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter LeverToAutoCurveFitterTests`
Expected: FAIL（`LeverToAutoCurveFitter` 未定义）。

- [ ] **Step 3: Implement `Sources/HoyiData/LeverToAutoCurveFitter.swift`**

按设计文档 §5.1 实现确定性纯函数拟合流程：
- 过滤 `brewing != false` 与非递减有效点（`< 6` 点或跨度 `< 2_000ms` 抛 `.insufficientSamples`）；
- 零相位平滑 `P(t)` 与 `Q_in(t)`，反推有效区中位补偿温度（钳位 `75...105°C`）；
- 检测连续 `>= 2_000ms` 且 `P < 0.8 bar`、`Q < 0.6 mL/s`（非末段尾）的静置区为固定 `.bloom` 区块；
- 对剩余连续区段做 `1.0s` 初始微片划分 + 自底向上最小加权 L2 增量误差合并，收敛至档位目标段数上限（`.simple`: `4`, `.balanced`: `7`, `.detailed`: `14`，硬上限 `20`）；
- 映射段动作（`.bloom` / `.flow` / `.pressureFollow` / `.pressureConstant`）与自然中文/英文默认段名，依据 `beverageHundredthsGram` 存在性决定 `.weight`（经 `withMonotonicWeights()`）或无秤降级 `.water`/`.time`；
- 计算 `pressureRmseBar`、`peakPressureDeltaBar`、`flowRmseMlPerSec`，构建 Schema 4 `CustomCurveDocument` 并强校验 `profile.validate()`、`doc.validate()` 与逐段 `HotSwitchFramePolicy.permits(buildStageParameters(...))`。

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter LeverToAutoCurveFitterTests`
Expected: PASS（5/5 tests pass）。

- [ ] **Step 5: Commit**

```bash
git add Sources/HoyiData/LeverToAutoCurveFitter.swift Tests/HoyiDataTests/LeverToAutoCurveFitterTests.swift
git commit -m "feat(data): add deterministic LeverToAutoCurveFitter for Schema 4 cloning"
```

---

### Task 2: `ShotConsistencyScorer`（`HoyiData`）与 `ShotPhasePortraitProjection`（`HoyiPresentation`）

**Files:**
- Create: `Sources/HoyiData/ShotConsistencyScorer.swift`
- Create: `Sources/HoyiPresentation/Chart/ShotPhasePortraitProjection.swift`
- Test: `Tests/HoyiDataTests/ShotConsistencyScorerTests.swift`
- Test: `Tests/HoyiPresentationTests/ShotPhasePortraitProjectionTests.swift`

**Interfaces:**
- Consumes: `ShotPoint`, `ShotHistoryEntry`, `ShotPhysicsDiagnostics`, `ShotPhysicsAnalysis`, `ShotPhysicsCurveReference`, `BrewJournalNotes`
- Produces:
  - `public enum ConsistencyBaselineKind: String, Codable, Equatable, Sendable { case pinnedGhost, recentCurveMedian, comparisonShot, insufficientBaseline }`
  - `public struct ConsistencyFactorScore: Equatable, Codable, Sendable`
  - `public struct ShotConsistencyReport: Equatable, Codable, Sendable`（含 `JSONKey` 静态常量供 `DomainReadOnlyQuery` 1:1 复用）
  - `public struct ConsistencyShotInput: Equatable, Sendable`
  - `public enum ShotConsistencyScorer`:
    - `public static func scoreSingle(target: ConsistencyShotInput, historyCandidates: [ConsistencyShotInput], pinnedGhostShotId: String?) -> ShotConsistencyReport`
    - `public static func scorePair(primary: ConsistencyShotInput, reference: ConsistencyShotInput) -> ShotConsistencyReport`
  - `public struct PhasePortraitPoint: Equatable, Sendable`
  - `public struct ShotPhasePortraitProjection: Equatable, Sendable`:
    - `public static func build(points: [ShotPoint], analysis: ShotPhysicsAnalysis, stageMarkers: [ShotStageMarker] = []) -> ShotPhasePortraitProjection`
    - `public func nearestIndex(forElapsedMs elapsedMs: Int64) -> Int?`
    - `public func nearestIndex(forNormalizedX normalizedX: Double) -> Int?`

- [ ] **Step 1: Write failing tests in `Tests/HoyiDataTests/ShotConsistencyScorerTests.swift` and `Tests/HoyiPresentationTests/ShotPhasePortraitProjectionTests.swift`**

编写关键测试：
- `ShotConsistencyScorerTests`：
  1. `prefersSameCurvePinnedGhostOverRecentMedian`：同时提供同曲线 Ghost 与 5 杯历史，验证 `baselineKind == .pinnedGhost`、`baselineShotIds == [ghost.id]`；
  2. `ignoresDifferentCurvePinnedGhostAndExcludesSelf`：Ghost 属于另一 `curveId` 时自动回退到同曲线最近 5 杯中位基线（优先同 `beanId`），且绝不把 `target.id` 计入基准；
  3. `returnsInsufficientBaselineHonestlyWhenNoValidPeersExist`：新曲线首杯或仅有 `.unknown`/空样本历史时，`baselineKind == .insufficientBaseline`、`score == nil`、`factors.isEmpty == true`；
  4. `identicalShotsScore100AndDriftedShotDropsMatchingFactors`：完全一致轨迹得分 `== 100`，压力偏高 2 bar 且带 2 个通道尖峰的杯在 `peak_pressure` 与 `resistance_stability` 明显扣分且总分落于 `0...100`；
  5. `scoresDualShotPairAlwaysAsComparisonShot`：`scorePair` 恒返回 `.comparisonShot` 与 4 个归因分项。
- `ShotPhasePortraitProjectionTests`：
  1. `projectsSmoothedTrajectoryWhilePreservingRawScrubValuesAndSpikes`：验证点数一致、有效区点带正阻力、通道尖峰点标记 `isChannelSpike == true`、原始 `rawPressureBar`/`rawWaterFlowMlPerSec` 不被平滑篡改、`isoResistanceLines == [2, 4, 6, 10]`；
  2. `handlesEmptySinglePointAndSubThresholdSamplesWithoutNaN`：空点/单点/全低于 `1.5 bar` 均安全返回有限范围（`maxFlowAxis >= 4.0`, `maxPressureAxis == 12.0`）；
  3. `snapsNearestIndexBidirectionallyByElapsedMs`：验证与视频时间戳对齐的 `nearestIndex(forElapsedMs:)` 精确吸附到最近观测点。

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter "ShotConsistencyScorerTests|ShotPhasePortraitProjectionTests"`
Expected: FAIL（类型未定义）。

- [ ] **Step 3: Implement `Sources/HoyiData/ShotConsistencyScorer.swift` and `Sources/HoyiPresentation/Chart/ShotPhasePortraitProjection.swift`**

严格按设计文档 §5.2 实现纯函数特征提取、中位基线聚合、4 项加权评分（`0.20 / 0.25 / 0.30 / 0.25`）与相平面投影，保持零可变全局状态与完整 `Sendable` 合规。

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter "ShotConsistencyScorerTests|ShotPhasePortraitProjectionTests"`
Expected: PASS。

- [ ] **Step 5: Commit**

```bash
git add Sources/HoyiData/ShotConsistencyScorer.swift Sources/HoyiPresentation/Chart/ShotPhasePortraitProjection.swift Tests/HoyiDataTests/ShotConsistencyScorerTests.swift Tests/HoyiPresentationTests/ShotPhasePortraitProjectionTests.swift
git commit -m "feat(data,presentation): add ShotConsistencyScorer and ShotPhasePortraitProjection"
```

---

### Task 3: `BlindCuppingStore` 与 `StorageSandbox.blindCuppingDirectory`（`HoyiData`）

**Files:**
- Modify: `Sources/HoyiData/StorageSandbox.swift`
- Create: `Sources/HoyiData/BlindCuppingStore.swift`
- Test: `Tests/HoyiDataTests/BlindCuppingStoreTests.swift`

**Interfaces:**
- Consumes: `StorageSandbox`, `DurableFileStore`, `PreferenceGroup`, `AppBackupSpec`, `CloudDriveSyncSpec`
- Produces:
  - `StorageSandbox.blindCuppingDirectory: URL`（`<root>/blind_cupping_v1/`）
  - `public enum BlindControlVariable: String, CaseIterable, Codable, Equatable, Sendable { case grind, temperature, curve, ratio }`
  - `public enum BlindSessionSourceMode: String, Codable, Equatable, Sendable { case liveBrew, historyPick }`
  - `public enum BlindSessionPhase: String, Codable, Equatable, Sendable { case setup, brewing, tasting, revealed }`
  - `public struct BlindCupShotSnapshot: Codable, Equatable, Sendable`
  - `public struct BlindCupEntry: Codable, Equatable, Identifiable, Sendable`
  - `public struct BlindCuppingSession: Codable, Equatable, Identifiable, Sendable`
  - `public struct MaskedBlindCupView: Equatable, Identifiable, Sendable`
  - `public enum BlindCuppingPresentationModel { public static func visibleCups(for session: BlindCuppingSession) -> [MaskedBlindCupView]; public static func buildBeanNoteLine(session: BlindCuppingSession, localeIsZh: Bool) -> String; public static func appendIdempotentNoteLine(_ line: String, sessionId: String, to existing: String) -> String }`
  - `public actor BlindCuppingStore { public init(sandbox: StorageSandbox); public func loadSessions() async throws -> [BlindCuppingSession]; public func saveSession(_ session: BlindCuppingSession) async throws; public func deleteSession(id: String) async throws; public func recentRevealedSessions(limit: Int = 20) async throws -> [BlindCuppingSession] }`

- [ ] **Step 1: Write failing tests in `Tests/HoyiDataTests/BlindCuppingStoreTests.swift`**

编写 5 个关键测试：
1. `sandboxHardensBlindCuppingDirectoryAndPreserves23PreferenceGroups`：验证 `blindCuppingDirectory` 权限 `0o700`、`isExcludedFromBackup == true`、Live/Mock 物理隔离、符号链接拒绝，且 `PreferenceGroup.allCases.count == 23`、不在 `AppBackupSpec` 白名单中；
2. `masksActualVariablesUntilSessionIsRevealed`：`.setup`/`.brewing`/`.tasting` 阶段 `visibleCups` 中 `revealedVariableLabel`/`revealedCurveId`/`revealedTemperatureC` 全为 `nil`，切换 `.revealed` 后完整呈现；
3. `persistsAtomicallyAcrossReloadAndRetainsSnapshotsAfterHistoryTrim`：写入含 `BlindCupShotSnapshot` 的已揭晓会话，重建新 `BlindCuppingStore` 实例重读，验证所有快照字段完整保留且最多保留最近 100 场；
4. `appendsBeanNoteLineIdempotentlyWithoutDuplicatingOrWipingExistingNotes`：向已有豆单笔记重复追加同一 `sessionId` 的结论两次，验证原有文本完整保留且仅追加一次；
5. `shufflesCupCodesDeterministicallyWhenRequested`：验证 2/3 杯初始化生成的 `blindCode` 严格为 `["A","B"]` 或 `["A","B","C"]` 无重复无遗漏。

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter BlindCuppingStoreTests`
Expected: FAIL。

- [ ] **Step 3: Modify `Sources/HoyiData/StorageSandbox.swift` and implement `Sources/HoyiData/BlindCuppingStore.swift`**

- 在 `StorageSandbox.swift` 增加 `blindCuppingDirectory`、加入 `allSubdirectories` 并在 `prepareDirectories()` 调用 `hardenBackupExcludedDirectory(blindCuppingDirectory)`；
- 在 `BlindCuppingStore.swift` 实现强类型模型、未揭晓强制脱敏投影、幂等豆单结论拼装与基于 `DurableFileStore.writeAtomicDurable`（`F_FULLFSYNC`）的 `actor BlindCuppingStore`（防符号链接与路径遍历）。

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter BlindCuppingStoreTests`
Expected: PASS。

- [ ] **Step 5: Commit**

```bash
git add Sources/HoyiData/StorageSandbox.swift Sources/HoyiData/BlindCuppingStore.swift Tests/HoyiDataTests/BlindCuppingStoreTests.swift
git commit -m "feat(data): add sandbox-isolated BlindCuppingStore and anti-spoiler projection"
```

---

### Task 4: `DomainReadOnlyQuery` 与 `AiPromptTemplates` 1:1 暴露复现度与盲测上下文（`HoyiData` + `HoyiAI`）

**Files:**
- Modify: `Sources/HoyiData/DomainBridge/DomainReadOnlyQuery.swift`
- Modify: `Sources/HoyiAI/Agent/AiPromptTemplates.swift`
- Test: `Tests/HoyiDataTests/DomainReadOnlyQueryTests.swift`（或新建 `Tests/HoyiDataTests/DomainReadOnlyExtractionLabTests.swift`）

**Interfaces:**
- Consumes: `ShotConsistencyReport`, `BlindCuppingSession`
- Produces:
  - `DomainReadOnlyQuery.consistencyReportObject(_ report: ShotConsistencyReport) -> [String: Any]`
  - `DomainReadOnlyQuery.extractionHistory(..., consistencyByShotId: [String: ShotConsistencyReport] = [:], ...)`（向后兼容默认空字典，序列化 `consistencyReport` 键）
  - `DomainReadOnlyQuery.blindCuppingSummaryPromptContext(session: BlindCuppingSession, localeIsZh: Bool) -> String`（带 `dataOnly` 边界的已揭晓盲测结构化文本，供 HOYI.AI 复盘）

- [ ] **Step 1: Write failing tests in `Tests/HoyiDataTests/DomainReadOnlyExtractionLabTests.swift`**

验证：
1. `extractionHistory` 在传入 `consistencyByShotId` 时准确输出 `consistencyReport`（含 `score`, `baselineKind`, `baselineSampleCount`, `factors`），未传入时输出 `NSNull` 不破坏任何既有字段；
2. `AiPromptTemplates.buildSystemPrompt(capabilities:localeIsZh:true/false)` 包含与 `ShotConsistencyReport.JSONKey` 完全 1:1 一致的键名（`consistencyReport`, `baselineKind`, `insufficientBaseline`）并说明冷启动为 `null` 时不得编造分数；
3. `blindCuppingSummaryPromptContext` 对未揭晓会话返回空/拒绝，对已揭晓会话生成完整且包裹在不可信数据边界内的中英摘要。

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter DomainReadOnlyExtractionLabTests`
Expected: FAIL。

- [ ] **Step 3: Implement updates in `DomainReadOnlyQuery.swift` and `AiPromptTemplates.swift`**

保持向后兼容默认参数，逐键对齐 `ShotConsistencyReport.JSONKey`。

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter "DomainReadOnlyExtractionLabTests|DomainReadOnlyQueryTests|AiPrompt"`
Expected: PASS。

- [ ] **Step 5: Commit**

```bash
git add Sources/HoyiData/DomainBridge/DomainReadOnlyQuery.swift Sources/HoyiAI/Agent/AiPromptTemplates.swift Tests/HoyiDataTests/DomainReadOnlyExtractionLabTests.swift
git commit -m "feat(data,ai): expose consistencyReport and blind cupping context to HOYI.AI"
```

---

### Task 5: `AppShellStore+V013ExtractionLab.swift` 状态编排与安全回写（`HoyiApp`）

**Files:**
- Create: `Sources/HoyiApp/Shell/AppShellStore+V013ExtractionLab.swift`
- Modify: `Sources/HoyiApp/Shell/AppShellStore.swift`（仅增加最小必要存储属性：`blindCuppingStore`、`blindCuppingSessions`、`activeBlindCuppingSession` 及沙盒切换重载钩子）

**Interfaces:**
- Consumes: `LeverToAutoCurveFitter`, `ShotConsistencyScorer`, `BlindCuppingStore`, `BeanMetadataStore`, `BrewJournalStore`, `DomainReadOnlyQuery`, `openAiWorkbench`
- Produces:
  - `func loadBlindCuppingSessions() async`
  - `func saveBlindCuppingSession(_ session: BlindCuppingSession) async`
  - `func deleteBlindCuppingSession(id: String) async`
  - `func commitBlindCuppingReveal(_ session: BlindCuppingSession, writeArchive: Bool, writeBeanNotes: Bool, writeJournalNotes: Bool) async throws -> BlindCuppingSession`
  - `func openAiBlindCuppingReview(for session: BlindCuppingSession)`
  - `func computeSingleShotConsistency(for entry: ShotHistoryEntry, samples: [ShotPoint]) async -> ShotConsistencyReport`
  - `func fitCurveFromShot(entry: ShotHistoryEntry, samples: [ShotPoint], granularity: CurveFitGranularity) throws -> CurveFitResult`
  - `func launchBlindCupBrew(for cup: BlindCupEntry, in session: BlindCuppingSession) async -> Bool`（复用既有安全控机门禁，绝不绕过固件白名单/告警掩码/连秤守卫）

- [ ] **Step 1: Inspect `AppShellStore.swift` sandbox reload & storage initialization lines before editing**

Read relevant lines of `Sources/HoyiApp/Shell/AppShellStore.swift` around `shotMediaStore` / `reconfigureForCurrentSandbox` so `blindCuppingStore` follows the exact same Live/Mock sandbox lifecycle.

- [ ] **Step 2: Implement `Sources/HoyiApp/Shell/AppShellStore+V013ExtractionLab.swift` and wire minimal properties in `AppShellStore.swift`**

确保：
- 切换 Live ↔ Mock 沙盒或备份恢复时重建 `blindCuppingStore` 并清空 `activeBlindCuppingSession`；
- `commitBlindCuppingReveal` 幂等更新豆单 `brewNotes`（保留原有文字）、合并更新 `BrewJournalStore` 各杯评分/风味（不抹除既有字段）并原子落盘快照；
- `computeSingleShotConsistency` 读取同曲线候选杯样本（最多 5 杯 + 同曲线 Ghost），零阻塞 UI，无有效同伴时返回 `.insufficientBaseline`；
- `openAiBlindCuppingReview` 通过 `openAiWorkbench(initialPrompt:)` 注入已揭晓只读上下文。

- [ ] **Step 3: Sync project & compile check**

Run: `xcodegen generate && swift test`
Expected: PASS（`HoyiData`/`HoyiPresentation`/`HoyiAI` 全量单测通过）。

- [ ] **Step 4: Commit**

```bash
git add Sources/HoyiApp/Shell/AppShellStore.swift Sources/HoyiApp/Shell/AppShellStore+V013ExtractionLab.swift
git commit -m "feat(app): wire v0.13.0 extraction lab state orchestration in AppShellStore"
```

---

### Task 6: P–Q 相平面画布（含视频双向游标）、复现度卡片及历史/双杯对比集成（`HoyiApp`）

**Files:**
- Create: `Sources/HoyiApp/History/ShotPhasePortraitCanvasView.swift`
- Create: `Sources/HoyiApp/History/ShotConsistencyCardView.swift`
- Modify: `Sources/HoyiApp/History/HistoryListAndDetailView.swift`
- Modify: `Sources/HoyiApp/History/DualShotComparisonView.swift`

**Interfaces:**
- Consumes: `ShotPhasePortraitProjection`, `ShotConsistencyReport`, `HorizontalChartScrubOverlay`, `videoCursorElapsedMs`, `chartScrubSeekRequest`
- Produces:
  - `ShotPhasePortraitCanvasView`（支持单杯模式与 A/B 双杯叠加模式、等阻力参考线、4 阶段色轨迹、通道尖峰菱形标、UIKit `HorizontalChartScrubOverlay` 横向拖动与 `externalCursorElapsedMs` / `onScrubElapsedMsChanged` 双向联动）
  - `ShotConsistencyCardView`（展示 0–100 分或诚实「待建立基准」、基准徽章、4 项非懒加载归因进度条）
  - `HistoryListAndDetailView` 新增：顶栏 `history_blind_cupping_button`、主图胶囊 `history_chart_mode_timeline` / `history_chart_mode_pq`、`history_consistency_card`、次级按钮 `history_clone_to_advanced_button`（保持「海报 / CSV」唯一主按钮与唯一 AI 按钮）
  - `DualShotComparisonView` 新增：全宽可切换 `comparison_pq_card` 与 `comparison_consistency_card`

- [ ] **Step 1: Create `Sources/HoyiApp/History/ShotPhasePortraitCanvasView.swift` and `Sources/HoyiApp/History/ShotConsistencyCardView.swift`**

严格遵守：
- 水平拖动必须复用 `HorizontalChartScrubOverlay`（禁用 SwiftUI `DragGesture`）；
- 所有固定小按钮组/网格使用非懒加载 `VStack`/`HStack`（禁用 `LazyVGrid`）；
- 每个静态分区包裹 `.hoyiTypeBoundary()`，触控区 `>= 48×48pt`；
- 使用 `HoyiTheme` 锁定语义色（`pressure`、`waterFlow`、`weight`、`alarm`、`stageColors`），严禁使用系统绿或工程黑话。

- [ ] **Step 2: Integrate into `HistoryListAndDetailView.swift` and `DualShotComparisonView.swift`**

- 单杯详情 `P–Q` 模式共享 `videoCursorElapsedMs` 与 `chartScrubSeekRequest`，视频播放自动推动 P–Q 游标，拖动 P–Q 立刻节流定位无底视频，零回环；
- 克隆入口与 `钉选为 Ghost` 并列放在次级工具行，不与「海报 / CSV」抢主按钮，不碰 `ShotVideoPlaybackPanelView` 和 `AiAutoShotReviewCardView`。

- [ ] **Step 3: Sync project & build iOS Simulator target**

Run: `xcodegen generate && xcodebuild -project OpenHOYI.xcodeproj -scheme OpenHOYI -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO`
Expected: `BUILD SUCCEEDED`。

- [ ] **Step 4: Commit**

```bash
git add Sources/HoyiApp/History/ShotPhasePortraitCanvasView.swift Sources/HoyiApp/History/ShotConsistencyCardView.swift Sources/HoyiApp/History/HistoryListAndDetailView.swift Sources/HoyiApp/History/DualShotComparisonView.swift
git commit -m "feat(ui): add video-synced P-Q phase portrait and consistency cards in History & Comparison"
```

---

### Task 7: 左拨杆神杯克隆弹窗 `LeverToAutoCloneSheetView` 与盲测实验台 `BlindCuppingLabSheetView`（`HoyiApp`）

**Files:**
- Create: `Sources/HoyiApp/Curves/LeverToAutoCloneSheetView.swift`
- Create: `Sources/HoyiApp/History/BlindCuppingLabSheetView.swift`
- Modify: `Sources/HoyiApp/History/HistoryListAndDetailView.swift`（挂载 `.sheet` 宿主：`showingCloneSheet`、`showingBlindCuppingLab` 与克隆确认后跳转 `CurveEditorSheetHost`）

**Interfaces:**
- Consumes: `AppShellStore+V013ExtractionLab`, `LeverToAutoCurveFitter`, `CurveStageSplinePlanner`, `CurveEditorSheetHost`, `BlindCuppingPresentationModel`
- Produces:
  - `LeverToAutoCloneSheetView`（三档切换 `clone_granularity_simple/balanced/detailed`、原杯 vs 拟合叠加 Canvas、误差摘要与无秤降级提示、分段列表、唯一主按钮 `clone_open_editor_button` 预填进入 `CurveEditorSheetHost`）
  - `BlindCuppingLabSheetView`（4 步闭环 `blind_step_1..4`、现场顺序/历史挑杯双模式、防剧透罩层 `blind_spoiler_shield`、盲评速记打分与偏好选择、揭晓真值与回写勾选、唯一 AI 解读按钮 `blind_ai_review_button`、历史实验归档列表）

- [ ] **Step 1: Create `Sources/HoyiApp/Curves/LeverToAutoCloneSheetView.swift`**

确保：
- 根视图挂载 `.interactiveDismissDisabled(true)`，iOS 18+ 应用 `.presentationSizing(.page)`；
- 3 档拟合按钮使用非懒加载 `HStack`，触控区 `>= 48×48pt`；
- 叠加 `Canvas` 展示原杯实测（虚线）+ 拟合段目标（恒压实线、变压虚线、限流青线、闷蒸零基线 + 切段竖线）；
- 点击主按钮后平滑交接至 `CurveEditorSheetHost`（高级模式、`prefill: fitResult.document`、`aiDraftBanner` 注明拟合来源与误差）。

- [ ] **Step 2: Create `Sources/HoyiApp/History/BlindCuppingLabSheetView.swift` and wire sheets in `HistoryListAndDetailView.swift`**

确保：
- 根视图挂载 `.interactiveDismissDisabled(true)`，全屏/大页布局尊重 iPhone 18 Pro Max 灵动岛与底部安全区；
- 第 2、3 步严格消费 `BlindCuppingPresentationModel.visibleCups(for:)`，绝不从原始 `BlindCupEntry` 读取真值变量或曲线名；
- 支持「现场顺序盲测」（Mock / 连机下点击启动该杯并在结束后自动关联 `shotId`）与「历史挑杯盲评」（从已结束历史杯选取 2–3 杯立刻匿名化为杯 A / B / C）；
- 第 4 步揭晓后默认勾选「独立落盘 + 追加豆单笔记 + 回写品鉴笔记」，提供唯一「用 HOYI.AI 深度解读本次盲测」主操作；
- 绝不修改 `AppSettingsM1View.swift` 或 `AppSettingsNavigationViews.swift`。

- [ ] **Step 3: Sync project & build iOS Simulator target**

Run: `xcodegen generate && xcodebuild -project OpenHOYI.xcodeproj -scheme OpenHOYI -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO`
Expected: `BUILD SUCCEEDED`。

- [ ] **Step 4: Commit**

```bash
git add Sources/HoyiApp/Curves/LeverToAutoCloneSheetView.swift Sources/HoyiApp/History/BlindCuppingLabSheetView.swift Sources/HoyiApp/History/HistoryListAndDetailView.swift
git commit -m "feat(ui): add LeverToAutoCloneSheetView and BlindCuppingLabSheetView"
```

---

### Task 8: 双模拟器 UI 测试、Release `arm64` 栈深审计、OpenSpec 严检与安全审计

**Files:**
- Create: `UITests/HoyiAppUITests/M9ExtractionLabUITests.swift`
- Modify: `openspec/changes/v0130-extraction-lab/tasks.md`（逐项勾选完成状态）

**Interfaces:**
- Consumes: `HoyiAppUITestBase`, 所有新增 `accessibilityIdentifier`（`history_chart_mode_pq`, `history_consistency_card`, `history_clone_to_advanced_button`, `clone_granularity_simple/balanced/detailed`, `clone_open_editor_button`, `history_blind_cupping_button`, `blind_spoiler_shield`, `blind_ai_review_button`, `comparison_pq_card`, `comparison_consistency_card`）

- [ ] **Step 1: Write `UITests/HoyiAppUITests/M9ExtractionLabUITests.swift` and run `xcodegen generate`**

覆盖双端（iPad 11" 横屏 + iPhone 18 Pro Max 竖屏）：
1. `testHistoryPhasePortraitConsistencyAndCloneToEditor`：Mock 下完成/打开历史杯 → 切 `P–Q 相平面` 验证无崩溃与游标交互 → 校验复现度卡（或诚实冷启动提示）→ 点击 `克隆为高级曲线` → 切换精简/均衡/精细三档 → 点击进入高级曲线编辑器并核对编辑器加载与防误划关；
2. `testBlindCuppingFourStepAntiSpoilerAndRevealFlow`：从历史顶栏打开 `盲测实验台` → 选历史挑杯/现萃 2 杯盲测 → 验证未揭晓阶段存在防剧透横幅且不露出真值变量 → 完成盲评并揭晓 → 验证真值呈现与唯一 AI 按钮；
3. `testDualShotComparisonPhasePortraitAndSettingsParity`：打开双杯对比验证 `comparison_pq_card` 与 `comparison_consistency_card`，再切至设置页验证 5 分组零膨胀。

- [ ] **Step 2: Run full SwiftPM tests and sharded dual-simulator UITests**

Run:
```bash
swift test
bash scripts/run_dual_sim_uitests.sh --suite M9ExtractionLabUITests,M2SettingsAndBackupUITests,M8ShotVideoCaptureUITests --workers 2
```
Expected: 100% PASS on both iPad and iPhone 18 Pro Max simulators.

- [ ] **Step 3: Run OpenSpec strict validation, Release `arm64` stack-depth audit, and public safety audit**

Run:
```bash
openspec validate --all --strict --no-interactive
python3 scripts/audit_release_stack_depth.py
python3 scripts/audit_public_safety.py
```
Expected:
- `openspec validate`: 0 errors, 0 warnings
- `audit_release_stack_depth.py`: `DEMANGLE_BAILOUTS = 0`, `MAX_DEMANGLED < 12,000`
- `audit_public_safety.py`: 0 hits

- [ ] **Step 4: Commit tests & verified spec checklist**

```bash
git add UITests/HoyiAppUITests/M9ExtractionLabUITests.swift openspec/changes/v0130-extraction-lab/tasks.md
git commit -m "test(uitest): add M9ExtractionLabUITests and verify v0.13.0 gates"
```
