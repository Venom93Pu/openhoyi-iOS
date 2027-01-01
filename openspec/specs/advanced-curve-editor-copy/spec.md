# advanced-curve-editor-copy Specification

## Purpose
定义高级与传统曲线编辑器统一顶栏模式切换胶囊、内置模板一键套用、2×2 概要格、对齐上游的自然中英阶段与切段文案、可折叠安全兜底（非零末段补偿自动展开）及常规/AI 分轨保存底栏规范。

## Requirements

### Requirement: Unified Mode Switch Capsule, Template Picker, and 2x2 Summary Bento
`AdvancedCurveEditorView` 与 `CustomCurveEditorView` SHALL 在顶栏统一提供紧凑分段胶囊 `传统 | 高级`（`Classic | Advanced`），分别保留 `advanced_curve_switch_to_traditional_button`、`custom_curve_upgrade_to_advanced_button` 与传统编辑器内 `语义向导 | 专业分段` 控件以兼容双端 XCUITest。高级编辑器顶栏下方 MUST 提供 `[ 未分类 ▾ ]`、`[ 套用模板 ▾ ]`（4 套 `AdvancedCurveCatalog` 模板，套用前二次确认替换全部阶段）与 `[ 仅 App ⓘ ]` 说明弹窗，并以 2×2 概要格清晰展示设定温度（附整杯单温硬件说明）、阶段数、切段方式与本杯目标，在 iPad 横屏与 iPhone 18 Pro Max 竖/横屏下控件热区均 `>= 48×48pt`。

#### Scenario: Switching modes and applying a built-in advanced preset preserves controls and confirms replacement
- **WHEN** 用户在传统编辑器点 `高级` 进入高级编辑器、点 `[ 套用模板 ▾ ]` 选择内置模板并在弹窗确认，随后点 `传统` 切回
- **THEN** 既有辅助标识全部可用，模板确认后整套阶段被一键替换，有损切回传统时弹出 `assessDowngrade` 确认提示且不破坏传统 `语义向导 | 专业分段`。

### Requirement: Clear Stage Card Copy Without Dot-Matrix Target Readout and Stratified Cut Conditions
`AdvancedCurveEditorView` SHALL 通过 `AdvancedCurveEditorCopyPolicy` 提供对齐上游的中英自然文案：卡头展示 `第 X / N 段`、`复制本段`、`删除本段`；`本段动作` 旁显示实时一句释义并配 4 等分胶囊 `[ 恒压 | 跟随 | 恒流 | 闷蒸 ]`；目标区 MUST 不引入大号点阵目标数值，继续采用紧凑 `HoyiNumericStepperRow`（`目标压力`/`目标流速` + 范围胶囊 + 键盘直输）。切段区 MUST 区分非末段 `满足以下条件切入下一段` 与末段 `满足以下条件结束萃取`，按情境显示 `停机目标`/`累计出液重`/`持续时长`/`闷蒸静置时长`/`本段注水` 及单行上下文提示（含 `<= 2.0g` 首滴与前段最低液重提示）。

#### Scenario: Non-final first-drop stage and final weight stage display distinct natural copy without dot-matrix target
- **WHEN** 用户先后编辑一条高级曲线的第 1 段（恒压、出液重 `1.5g`）与末段（恒流、出液重 `36.0g`）
- **THEN** 第 1 段显示 `满足以下条件切入下一段`、`累计出液重` 与首滴提示，末段显示 `满足以下条件结束萃取`、`停机目标` 与防双重冲突提示，且全程使用紧凑 `HoyiNumericStepperRow` 无大号点阵目标数值。

### Requirement: Collapsible Safety Fallback With Auto-Expanded Non-Zero Final Compensation
高级编辑器每段安全上限 SHALL 收折为单行摘要 `安全兜底：超时 Xs / 上限 YmL（自动兜底 / 已微调） · 微调 ▾`，展开后提供 `单段安全超时`、`单段安全水量上限` 与 `恢复自动推算`。在末段且切段类型为 `.weight` 时，`末段液重补偿`（`HoyiNumericStepperRow`，`-100.0...+100.0g`）MUST 内嵌于该展开区；当存量或导入曲线携带 `compensationHundredthsGram != 0` 时，`shouldAutoExpandSafetySection` MUST 返回 `true` 自动展开并在折叠摘要展示补偿值，防止校验失败时入口被隐藏。

#### Scenario: Non-zero compensation curve auto-expands safety section while zero compensation stays compact
- **WHEN** 打开一条末段 `compensationHundredthsGram == 0` 的新建高级曲线，再打开一条导入的末段补偿 `+2.0g` 高级曲线
- **THEN** 零补偿曲线默认收起为单行安全兜底；`+2.0g` 补偿曲线自动展开安全兜底区并显露 `末段液重补偿` 步进器，折叠摘要同样显示补偿信息。

### Requirement: Dual Save-and-Use Action Bar, AI Handoff Boundary, and Stack-Depth Safety
常规编辑（`customSaveAction == nil` 且非嵌入步骤编辑器）时，高级与传统曲线编辑器底部 SHALL 并排提供 `创建曲线`/`保存` 与 `保存并使用 →`（通过 `selectAndSaveCustomCurve(..., activateAfterSave: true)` 保存并立即激活）；AI 或 Open MCP 草稿审核交接（`customSaveAction != nil`）MUST 保持原有单确认提交按钮，防止绕过审核直接切曲线。`CurvesM1PickerView` 须同步对齐 `仅 App` 与 `0x08` 拨杆受限措辞。编辑器全部分区 MUST 包裹 `.hoyiTypeBoundary()` 且零 `LazyVGrid`，经 `scripts/audit_release_stack_depth.py` 验证 `DEMANGLE_BAILOUTS == 0` 且 `MAX_DEMANGLED < 12,000`（单测与双模拟器 UI 已验）。

#### Scenario: Regular editor exposes Save-and-Use while AI draft review keeps single confirm button
- **WHEN** 分别以 `customSaveAction == nil` 常规打开与以 AI 提案审阅弹窗（`customSaveAction != nil`）打开 `AdvancedCurveEditorView`
- **THEN** 常规模式显示 `保存` 与 `保存并使用 →` 且后者保存后立即激活曲线；AI 审阅模式仅保留单确认提交按钮；Release `arm64` 栈深审计 0 违规。
