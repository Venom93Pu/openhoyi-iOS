# Proposal: m5f-beverage-weight-and-ai-review-polish

## Why

在 M5e 完成后，用户针对萃取净液重完备性、HOYI.AI 单杯复盘深度与 Markdown 表格可读性批准了三项 M5f 体验与数据升级：
1. 当前实时记录路径在构造 `ShotPoint` 时未接入 `BeverageWeightEstimator`，导致新记录缺少 `beverageHundredthsGram` / `beverageSource` / `beverageSegmentId` 及对应 sidecar，图表与 AI 分析难以区分去皮确认净液重与 2 秒后估算净重，历史详情页也始终仅展示“秤读数未经杯重校准”静态文案。
2. HOYI.AI 在单杯复盘（尤其是绑定工厂曲线 `factory-v3-*` 的记录）时，因工具名 `custom_curve_document` 字面容易被误解为仅支持自定义曲线，模型有时未主动交叉查阅配方目标温度、目标液重、豆仓详情或机器温补即得出“缺少配方参数”结论。
3. HOYI.AI 气泡中的 Markdown 表格（`wideGridTable` 与 `narrowKeyValueCards`）目前使用纯 `Text` 渲染表头与单元格，导致 `**粗体**`、`*斜体*`、`` `代码` `` 与安全链接以原始符号形式裸露。

## What Changes

- **A. 上游对齐 `BeverageWeightEstimator`（纯展示/记录，零控机权限）**：
  - 在 `HoyiData` 新增 `BeverageWeightEstimator` 与 `BeverageWeightSample`，逐行对齐上游 `BeverageWeightEstimator.kt` 语义（`scaleEpoch` 变更断段、确认/估算切换断段、2 秒 fallback 门限、迟到去皮断段、负值钳位）。
  - 在 `ExtractionController`、`PassiveScaleTareController`、`LiveRuntimeBridge`（`BufferedExtractionSample` + `LiveRuntimeSnapshot`）与 `MockDeviceRuntime`（`MockSnapshot`）只读透传 `confirmedBeverageHundredthsGram` 与 `scaleEpoch`，绝不改变任何停泵、去皮或启动门禁策略。
  - 全仓审计 `ShotPoint` 构造点，将 Live 单杯/被动拉杆/多段序列与 Mock 单杯/手动拉杆/多段序列统一接入 `BeverageWeightEstimator`（并在萃取开始、结束、取消、模式切换时重置），同时在历史详情页按 `.confirmed` / `.estimated` / 混合 / 无 sidecar 展示准确说明（保留 `history_scale_disclaimer_banner` 标识），并在结算与反馈侧按真实证据区分 `.beverage` 与 `.rawScale`。
- **B. AI 单杯分析自动交叉查阅升级**：
  - 升级 `AiPromptTemplates.buildSystemPrompt`（中/英双语），指导模型在单杯复盘得出“缺少配方/温度/豆子参数”前主动交叉查阅 `extraction_history`、`extraction_samples`、`custom_curve_document`（明确支持 `factory-v3-*` 与 `draft-*`）、`bean_detail`/`bean_inventory` 与 `machine_context`，并清晰区分 `beverageWeightGrams`（`CONFIRMED`/`ESTIMATED` 与不跨 `beverageSegmentId` 连线）及老记录 `scaleWeightGrams`。
  - 升级 `AiToolRegistry` 中 `.customCurveDocument`（并同步核对 Open MCP `get_curve_document`）描述，明确覆盖工厂曲线与自定义曲线的目标水温、目标液重及分阶段配方。
- **C. Markdown 表格单元格行内格式渲染修复**：
  - 在 `AiMarkdown` 新增公开、有界、线性的 `parseInlineSpans(_:maxTokens:)` 及表格单元格解析辅助接口，保持原有 `AiMarkdownTable` 公开属性 100% 向后兼容。
  - 在 `AiMessageBubbleViews` 的 `AiMarkdownTableView` 中，将 `wideGridTable` 与 `narrowKeyValueCards` 的表头/键值/单元格全部改用 `AiMarkdownInlineTextView` 并透传 `onRequestOpenExternalURL`，保持外链弹窗确认、`![img](url)` 纯文本零拉取与扁平 `.hoyiTypeBoundary()`。

## Non-Goals (Out of Scope)

- 绝不修改任何 BLE 硬件控机门禁、固件版本白名单、告警掩码、`OutboundWritePolicy`、去皮/停泵策略或持久化恢复屏障。
- 不修改 `UITests/`、`scripts/run_dual_sim_uitests.sh` 或向 git 提交 `OpenHOYI.xcodeproj`。
- 不新增或破坏既有 22/23 组偏好备份枚举、工具名称与参数 JSON Schema 兼容性。

## Capabilities

### New Capabilities
- `m5f-beverage-weight-and-ai-review`: 上游对齐的展示/记录专用净液重估算管道、AI 单杯跨工具交叉查阅提示与工具描述强化，以及有界 Markdown 表格行内富文本渲染。

### Modified Capabilities
- （无破坏性修改既有主规格；所有新增接口均保持向后兼容。）

## Impact

- 影响模块：`HoyiData`、`HoyiSession`、`HoyiBluetooth`、`HoyiAI`、`HoyiNetwork`（仅 `get_curve_document` 只读描述同步）、`HoyiApp` 与对应 SwiftPM 单测目标。
- 验收范围：离线 SwiftPM 全量单测、Mock 模拟器 App Target 编译、OpenSpec 严格校验与公开安全审计；真实咖啡机与蓝牙秤端到端记录另行标注待真机验收。
