# Tasks: m5f-beverage-weight-and-ai-review-polish

## 1. OpenSpec 规格先行
- [x] 1.1 创建 `openspec/changes/m5f-beverage-weight-and-ai-review-polish/`（`proposal.md`、`design.md`、`specs/m5f-beverage-weight-and-ai-review/spec.md`、`tasks.md`）并通过 `openspec validate --all --strict --no-interactive`

## 2. A — 上游对齐 `BeverageWeightEstimator` 与全仓净液重链路
- [x] 2.1 在 `Sources/HoyiData/BeverageWeightEstimator.swift` 实现与上游逐行一致的 `BeverageWeightSample` 与 `BeverageWeightEstimator`（纯展示/记录，零控机权限）
- [x] 2.2 在 `ExtractionController`、`PassiveScaleTareController`、`LiveRuntimeBridge`（`BufferedExtractionSample` + `LiveRuntimeSnapshot`）与 `MockDeviceRuntime`（`MockSnapshot`）只读透传 `confirmedBeverageHundredthsGram` 与 `scaleEpoch`（零改动控机/停泵/去皮门禁）
- [x] 2.3 全仓盘点 `ShotPoint` 构造点，在 `AppShellStore.swift` 与 `AppShellStore+M2.swift` 接入 `BeverageWeightEstimator` 及完整起停/取消/切换重置，并同步结算反馈 `.beverage`/`.rawScale` 区分与 `HistoryListAndDetailView` 分级净液重说明（保留 `history_scale_disclaimer_banner`）
- [x] 2.4 新增 `Tests/HoyiDataTests/BeverageWeightEstimatorTests.swift` 与 `LiveRuntimeBridgeTests` M5f 回归单测（对齐上游单测、sidecar 往返、`ExtractionSamplesProjection` 投影及 Live/Mock/Passive 透传测试）

## 3. B — AI 单杯分析自动交叉查阅升级
- [x] 3.1 升级 `Sources/HoyiAI/Agent/AiPromptTemplates.swift` 中/英文 `buildSystemPrompt`，明确单杯跨工具交叉查阅路径及 `beverageWeightGrams`/`scaleWeightGrams` 解释红线
- [x] 3.2 升级 `Sources/HoyiAI/Tools/AiToolRegistry.swift` 中 `.customCurveDocument`（并同步核对 `OpenMcpToolRegistry` `get_curve_document`）描述，明确支持工厂曲线与自定义曲线配方读取
- [x] 3.3 在 `Tests/HoyiAITests/M5fPromptToolAndMarkdownTableTests.swift` 补齐单测覆盖系统提示词与工具描述断言

## 4. C — Markdown 表格单元格行内格式渲染修复
- [x] 4.1 在 `Sources/HoyiAI/Agent/AiMarkdown.swift` 增加有界线性 `parseInlineSpans(_:maxTokens:)` 与表格辅助方法，保持 `AiMarkdownTable` 向后兼容
- [x] 4.2 在 `Sources/HoyiApp/AI/AiMessageBubbleViews.swift` 的 `AiMarkdownTableView` 中将 `wideGridTable` 与 `narrowKeyValueCards` 全面改用 `AiMarkdownInlineTextView` 并透传 `onRequestOpenExternalURL`，全仓核对 `Sources/HoyiApp/AI/` 无遗漏原始 Markdown 文本渲染点
- [x] 4.3 在 `Tests/HoyiAITests/M5fPromptToolAndMarkdownTableTests.swift` 补齐表格单元格行内格式、链接安全过滤与图片纯文本化单测

## 5. 验收门禁与干净提交
- [x] 5.1 运行 `openspec validate --all --strict --no-interactive`（0 报错 0 警告）
- [x] 5.2 运行 `swift test`（全部 8 个 SwiftPM target 全绿，445 项测试 0 失败）
- [x] 5.3 运行 Mock 模拟器 `xcodebuild -project OpenHOYI.xcodeproj -scheme OpenHOYI-Mock -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build`（0 报错；不提交 `OpenHOYI.xcodeproj`）
- [x] 5.4 运行 `python3 scripts/audit_public_safety.py --fast`（0 findings）并以个人身份干净 commit（不 push）
