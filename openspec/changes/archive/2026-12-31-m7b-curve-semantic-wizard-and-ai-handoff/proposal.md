# Change Proposal: m7b-curve-semantic-wizard-and-ai-handoff

## Why
当前 `CustomCurveEditorView` 仅提供底层多段压力/流速与水量参数表单，新手或日常调豆用户较难直接按风味意图配置曲线；顶部预览图仅作只读展示，无法点击某一段快速跳至对应参数区；同时曲线编辑与 HOYI.AI 顾问之间缺少直达的「按豆推荐」与「复核草稿」闭环。本变更在严格保持硬件安全门禁、零静默写盘与零自动启萃的前提下，引入语义向导、预览图点选切段与 HOYI.AI 三向联动。

## What Changes
- **语义编译与反解引擎（`HoyiProtocol`）**：新增 `CurveSemanticProfile`、`CurveSemanticStyle`（经典 9 bar、模拟拉杆渐降、浅烘长焖高流、低压柔和）、`CurveSemanticParameters` 与 `CurveSemanticExtraction`，支持将语义参数确定性编译为 3–4 段合法 Schema 3 曲线（100% 通过 `validate()`、`CustomCurveAdapter` 与 `OutboundWritePolicy`），并支持对既有或 AI 草稿曲线反向解析且诚实标记 `isApproximate`（未调整语义控件前绝不覆写原精确参数）。
- **预览图点选切段（`HoyiPresentation` + `HoyiApp`）**：在 `CurveStageSplinePlanner` 新增归一化 X 命中查询，在 `CurveStageSparklineView` / `CustomCurveSparklineView` 增加可选 `selectedStageIndex`、`highlightedStageIndices` 与 `onSelectStage`，使用 `SpatialTapGesture` 实现高亮区间与点选切段（严禁使用 `DragGesture` 干扰外层纵滑）。
- **双模曲线编辑器与 HOYI.AI 三向联动（`HoyiAI` + `HoyiApp`）**：在 `CustomCurveEditorView` 新增「语义向导 ⇄ 专业分段」切换、`CurveSemanticEditorSection`（含可选粉液比联动与 `HoyiNumericStepperRow`）及 `ScrollViewReader` 点图定位；新增 `CurveAiHandoffPromptBuilder` 与 `AppShellStore+CurveAiHandoff`，打通「按当前豆子请 AI 推荐并起草」「AI 草稿进编辑器语义/点图微调」「请 AI 复核优化当前草稿」三向闭环，未配置 AI Key 时优雅引导且离线零阻塞。

## Non-Goals / Out-of-Scope
- 不更改 HOYI BLE 协议字节格式、固件 `1.1.3`–`1.1.6` 白名单、告警掩码 `0xBFFF` 或 23 组备份 Schema。
- 不赋予 HOYI.AI 任何直接写盘或自动启动/停止萃取权限，所有草稿仍严格走 `awaiting_editor` 人工确认保存。
- 不改动只读 `flow-raw` 曲线的只读保护策略，不引入新 App Target 或第三方依赖。

## Impact
- 受影响模块：`HoyiProtocol`、`HoyiPresentation`、`HoyiAI`、`HoyiApp`、`HoyiProtocolTests`、`HoyiAITests`。
- 兼容与安全：所有只读预览图调用零破坏；既有 UITest 标识全部保留；真机实网 AI 与硬件实萃边界在交付时如实区分。
