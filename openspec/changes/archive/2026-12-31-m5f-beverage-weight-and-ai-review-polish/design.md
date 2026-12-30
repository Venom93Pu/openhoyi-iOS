# Design: m5f-beverage-weight-and-ai-review-polish

## Context

- 仓库内 `ShotHistoryStore`、`ExtractionSamplesProjection`、`LiveChartProjection`、`ComparisonProjection`、`LiveExtractionCanvasChart` 与 `RealExtractionClassifier` 已完整支持 `ShotPoint.beverageHundredthsGram`、`beverageSource`（`CONFIRMED` / `ESTIMATED`）与 `beverageSegmentId` 及 SHA-256 绑定 sidecar，但实时记录入口尚未运行 `BeverageWeightEstimator` 填充这些字段。
- `AiToolRegistry` 的 `custom_curve_document` 运行时已同时支持 `factory-v3-*` 与 `draft-*`，但系统提示与工具描述未充分点明工厂曲线可读性及单杯跨工具核查顺序。
- `AiMarkdown` 已具备线性单遍安全行内解析器 `parseInlines(_:maxBudget:)`，而 `AiMarkdownTableView` 仍以裸 `Text` 渲染单元格。

## Decisions

### 1. 纯展示/记录专用 `BeverageWeightEstimator` 与只读遥测透传
- 在 `Sources/HoyiData/BeverageWeightEstimator.swift` 实现 `public struct BeverageWeightSample` 与 `public final class BeverageWeightEstimator`，复用 `ShotHistoryStore.swift` 既有 `BeverageWeightSource`。
- 状态机严格遵循上游 `BeverageWeightEstimator.kt` 顺序：
  1. `scaleEpoch` 变化时清 `baseline`/`lastSource`、`segmentId += 1`、返回 `nil` 留 gap；
  2. `freshRaw == nil` 返回 `nil`；
  3. `confirmedNet != nil`：若上一点为 `.estimated` 则切 `.confirmed`、清 `baseline`、`segmentId += 1`、返回 `nil`，否则输出 `max(0, confirmedNet)` 的 `.confirmed`；
  4. `confirmedNet == nil` 且上一点为 `.confirmed`：清状态、`segmentId += 1`、返回 `nil`；
  5. `elapsedMs < 2_000` 返回 `nil`；
  6. 若 `old > 80 && (-50...50).contains(freshRaw)` 判定迟到归零/去皮，更新 `baseline = freshRaw`、`segmentId += 1`、返回 `nil`；
  7. 否则建立/沿用 `baseline` 并输出 `clamp(freshRaw - baseline, 0, Int.max)` 的 `.estimated`。
- 只读透传边界：
  - `ExtractionController.confirmedBeverageHundredthsGram(for:nowMs:)` 与 `PassiveScaleTareController.confirmedBeverageHundredthsGram(for:scaleReady:nowMs:)` 仅基于已有 `displayTareBaseline` / `confirmedBaseline` 计算非负净重，零写入、零控机。
  - `LiveRuntimeBridge` 维护单调 `scaleEpoch: Int64`（切秤 `rebuildScalePipeline`、断连/失败/重连就绪、显式 `tareScale` 成功、被动换杯重去皮世代推进时递增），并在 `BufferedExtractionSample` 与 `LiveRuntimeSnapshot` 只读透传 `scaleReady` / `scaleEpoch` / `confirmedBeverageHundredthsGram`（序列秤模式取 `sequenceScaleBaselineHundredths`，被动取 `passiveScaleTare`，主动单杯取 `extractionController`）。
  - `MockDeviceRuntime` 维护 `scaleEpoch` 与 `confirmedTareBaselineHundredths`（并在 `MockSnapshot` 透传），模拟自动/手动去皮确认及断连重连清证明。
  - `AppShellStore`（`appendLiveShotPointIfNeeded`）与 `AppShellStore+M2`（Mock 序列投影点）共用同一 `BeverageWeightEstimator` 与新鲜秤重门限（`scaleReady` + `ScaleReadingPolicy.isFresh`），确保凡写入 `beverageHundredthsGram` 必伴随有效 `weightHundredthsGram` 且满足 `ShotHistoryStore.saveSamples` 强校验；在开始、结束、取消、模式切换时调用 `reset()`。
  - 结算与本地音频反馈（`AppShellStore+M2`）按是否具备 `.confirmed` 净液重准确传入 `.beverage` 或 `.rawScale`，避免未校准原始秤重误充确认出品重。
  - `HistoryListAndDetailView` 保留 `history_scale_disclaimer_banner`，按样本实际包含 `.confirmed`、`.estimated`、两者兼具或无 beverage sidecar 展示准确说明。

### 2. AI 单杯跨工具交叉查阅与工具描述增强
- 在 `AiPromptTemplates.buildSystemPrompt`（中/英双语）增加单杯分析交叉查阅工作流，并在 `selectedHistoryId != nil` 时再次强化调用顺序与 `beverageWeightGrams` / `scaleWeightGrams` 解读红线。
- 更新 `AiToolRegistry` 的 `.customCurveDocument` 与 `OpenMcpToolRegistry` 的 `get_curve_document` 只读描述，明确点出两者均支持 `factory-v3-*` 工厂曲线与 `draft-*` 自定义曲线的目标水温、目标液重和分阶段配方读取，保持工具名与参数 Schema 100% 兼容。

### 3. 有界 Markdown 表格行内格式渲染
- 在 `AiMarkdown` 公开 `parseInlineSpans(_:maxTokens:)`（输入上限 `4,096` UTF-16 码元、token 上限钳位 `1...maxTokens`），直接复用线性单遍 `parseInlines`，天然继承 `![alt](url)` 纯文本化与 `AiWebSearch.safeUrl` 安全链接过滤。
- 在 `AiMarkdownTable` 及 `AiMarkdownTable.KeyValuePair` 提供非破坏性解析方法；`AiMarkdownTableView` 透传 `onRequestOpenExternalURL`，在 `wideGridTable` 与 `narrowKeyValueCards` 中全部复用 `AiMarkdownInlineTextView`，维持 `.hoyiTypeBoundary()` 浅类型树与零额外嵌套泛型。

## Risks / Trade-offs

- **真机硬件验收边界**：真实蓝牙咖啡机与蓝牙秤的断连重连、自动去皮与被动换杯重去皮路径本次仅通过离线单测与 Mock 模拟器编译验证，真机实测结果仍须后续真机联调确认。
- **SwiftUI 栈深度**：`AiMarkdownTableView` 复用已有 `AiMarkdownInlineTextView` 并保留 `.hoyiTypeBoundary()`，不引入泛型容器或递归视图，避免加深 Release `arm64` 类型树。
