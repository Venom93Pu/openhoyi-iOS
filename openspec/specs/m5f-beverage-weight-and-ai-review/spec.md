# m5f-beverage-weight-and-ai-review Specification

## Purpose
规范 OpenHOYI iOS / iPadOS（M5f）展示/记录专用净液重估算器 `BeverageWeightEstimator` 及其全链路只读透传、HOYI.AI 单杯跨工具交叉查阅提示与工具描述强化，以及 Markdown 表格单元格有界行内富文本渲染。所有改动严格零控机、零改写 BLE 门禁，本次经离线单测与 Mock 模拟器编译验证（真机硬件链路另待实机验收）。

## Requirements

### Requirement: Display-Only BeverageWeightEstimator Aligned With Upstream Semantics
`HoyiData.BeverageWeightEstimator` SHALL 仅用于展示与记录且 MUST 严禁下发去皮、停泵或授控机许可。每次调用 `observe(elapsedMs:freshRaw:scaleEpoch:confirmedNet:)` MUST 精确执行：`scaleEpoch` 变更时递增 `segmentId` 清状态并返回 `nil`；`freshRaw == nil` 返回 `nil`；`confirmedNet != nil` 时若上一段为 `.estimated` 则断段返回 `nil`，否则输出 `max(0, confirmedNet)` 的 `.confirmed`；从 `.confirmed` 失证时断段返回 `nil`；无确认净重须 `elapsedMs >= 2_000` 才建基线输出 `.estimated`；`old > 80 && (-50...50).contains(freshRaw)` 视作迟到去皮刷新基线并断段返回 `nil`。

#### Scenario: Confirmed baseline, 2-second fallback, late tare, and epoch reconnect preserve segment gaps
- **GIVEN** 全新 `BeverageWeightEstimator` 实例依次接收 2 秒前样本、2 秒后基线估算、迟到去皮归零、`scaleEpoch` 变更重连以及 `.confirmed` 与 `.estimated` 互切序列
- **WHEN** 依次调用 `observe(elapsedMs:freshRaw:scaleEpoch:confirmedNet:)`
- **THEN** 2 秒前无确认净重返回 `nil`，迟到去皮/epoch 变更/来源切换均返回 `nil` 并递增 `segmentId`，负差值钳位至 `0`，且可经 `ShotHistoryStore` sidecar 完整往返并投影到 `ExtractionSamplesProjection`

### Requirement: Read-Only Scale Epoch and Confirmed Beverage Propagation Across Live and Mock Paths
`ExtractionController`、`PassiveScaleTareController`、`LiveRuntimeBridge`（`BufferedExtractionSample` 与 `LiveRuntimeSnapshot`）及 `MockDeviceRuntime`（`MockSnapshot`）SHALL 只读透传 `confirmedBeverageHundredthsGram` 与单调递增 `scaleEpoch`（切秤、断连重连、显式去皮时递增），MUST 不改变任何停泵、去皮或启动门禁策略。`AppShellStore` 全部实时与序列 `ShotPoint` 构造点 MUST 统一经 `BeverageWeightEstimator` 填充净液重三元组并在起停/取消/切换模式时重置；历史详情页 MUST 保留 `history_scale_disclaimer_banner` 并按 `.confirmed`/`.estimated`/无 sidecar 展示准确文案。

#### Scenario: Live and Mock extraction telemetry propagate beverage fields without altering control gates
- **GIVEN** 主动单杯、被动拉杆或分段序列萃取在已确认去皮或未去皮条件下运行（离线单测与 Mock 模拟器验证，真机 BLE 待实机验收）
- **WHEN** 遥测经 `LiveRuntimeBridge` 或 `MockDeviceRuntime` 进入 `AppShellStore` 写入 `ShotPoint` 并落盘历史详情
- **THEN** 每个伴随新鲜秤重的采样点正确携带 `beverageHundredthsGram`、`beverageSource`、`beverageSegmentId`，历史详情按确认/估算/旧记录显示准确提示且停泵/去皮策略零变更

### Requirement: Proactive Cross-Tool Single-Shot Review Guidance and Factory Curve Tool Clarity
`AiPromptTemplates.buildSystemPrompt`（中/英双语）SHALL 指导模型在单杯复盘（含 `selectedHistoryId != nil`）得出“缺少配方/温度/豆子参数”结论前，主动交叉查阅 `extraction_history`、`extraction_samples`、`custom_curve_document`（明确支持 `factory-v3-*` 工厂曲线与 `draft-*` 自定义曲线）、`bean_detail`/`bean_inventory` 与 `machine_context`，并清晰区分 `beverageWeightGrams`（`CONFIRMED`/`ESTIMATED`、不跨 `beverageSegmentId` 连线）与老记录 `scaleWeightGrams`。`AiToolRegistry` 的 `.customCurveDocument` 描述 MUST 明确覆盖工厂曲线与自定义曲线的目标水温、目标液重和分阶段配方且保持 Schema 向后兼容。

#### Scenario: Single-shot prompt and custom_curve_document declaration explicitly cover factory curves and beverage provenance
- **GIVEN** 以中文或英文调用 `AiPromptTemplates.buildSystemPrompt`（带或不带 `selectedHistoryId`）并读取 `AiToolRegistry.toolDeclarations(for:)`
- **WHEN** 校验生成的系统提示词与 `.customCurveDocument` 工具声明
- **THEN** 提示词完整涵盖五类只读交叉查阅步骤及净液重/原始秤重区分规则，`.customCurveDocument` 描述清晰标注同时读取 `factory-v3-*` 与 `draft-*` 配方目标水温/液重/阶段且参数 Schema 兼容不变

### Requirement: Bounded Inline Markdown Formatting Inside AI Table Cells
`AiMarkdown` SHALL 提供有界、线性公开行内解析接口 `parseInlineSpans(_:maxTokens:)` 并保持 `AiMarkdownTable` 原有公开属性向后兼容。`AiMarkdownTableView` 的 `wideGridTable`（表头与单元格）与 `narrowKeyValueCards`（键与值）MUST 全部复用 `AiMarkdownInlineTextView` 并透传 `onRequestOpenExternalURL`，确保 `**粗体**`、`*斜体*`、`` `代码` `` 与安全公网链接正确渲染且走外链确认弹窗，不安全链接降级纯文本、`![img](url)` 保持原样纯文本零网络拉取，并维持扁平 `.hoyiTypeBoundary()`。

#### Scenario: Table cells render bold, italic, inline code, and safe links while keeping unsafe links and images inert
- **GIVEN** 含 `**粗体**`、`*斜体*`、`` `code` ``、`[安全](https://sca.coffee/research)`、`[恶意](javascript:alert(1))` 与 `![图](https://example.com/a.png)` 的 Markdown 表格单元格
- **WHEN** 经 `AiMarkdown.parse(_:)` 与 `AiMarkdown.parseInlineSpans(_:maxTokens:)` 解析并在 `AiMarkdownTableView` 中渲染
- **THEN** 粗体/斜体/代码与安全链接生成对应行内节点并受有界 token 限制，不安全链接降级为纯文本标签，图片语法保持原样纯文本且零网络请求
