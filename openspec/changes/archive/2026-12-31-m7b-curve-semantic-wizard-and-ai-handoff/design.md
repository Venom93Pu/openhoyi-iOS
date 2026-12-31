# Design: m7b-curve-semantic-wizard-and-ai-handoff

## 1. 语义编译与反解架构（`Sources/HoyiProtocol/CurveSemanticProfile.swift`）

### 1.1 四套冲煮风格与参数模型
定义 `CurveSemanticStyle` 四套内置风格：
1. `classicNineBar`（经典 9 bar）：3 段进阶压力控制（预浸 → 9.0 bar 主萃 → 尾段微降）。
2. `leverDecline`（模拟拉杆渐降）：4 段进阶压力控制（预浸 → 峰值主压 → 中段过渡降压 → 尾段渐降）。
3. `lightRoastBloomFlow`（浅烘长焖高流）：3 段变流控制（`variableFlowLogic = true`、`firstSegmentFlowMode = true`，轻柔注水长焖 → 高流主萃 → 尾段降流）。
4. `gentleLowPressure`（低压柔和）：3 段进阶压力控制（柔和预浸 → 6.0 bar 主萃 → 柔和尾段）。

`CurveSemanticParameters` 封装：
- `style`: `CurveSemanticStyle`
- `preinfusionSeconds`: `0...127`（秒）
- `preinfusionIntensityTenths`: 压力风格 `10...45`（`1.0...4.5 bar`），变流风格 `10...40`（`1.0...4.0 mL/s`）
- `mainPeakTargetTenths`: 压力风格 `30...120`（`3.0...12.0 bar`），变流风格 `15...100`（`1.5...10.0 mL/s`）
- `tailDeclinePercent`: `0...60`（`0%...60%`，尾段下限钳位 `>= 10` 即 `1.0 bar` 或 `1.0 mL/s`）
- `temperatureC`: `75...105`（°C）
- `targetWeightTenthsG`: `0...2000`（`0.0...200.0 g`，`0` 表示按水量停机）
- `doseTenthsG`: 可选 `50...400`（`5.0...40.0 g`）与 `brewRatioTenths`: 可选 `10...60`（`1:1.0...1:6.0`），用于粉液比联动计算目标液重并在需要时安全抬升总水量上限防止过早水停
- `totalWaterLimitMl`: `20...800`（mL），按风格比例确定性分配到 3–4 个阶段（每段 `>= 1 mL` 且合计等于总水量上限）

### 1.2 协议与安全校验保证
`compile(...)` 输出 Schema 3 `CustomCurveDocument`（`configuration != nil`、`inactiveStages.count == 4 - stages.count`、所有 `waterTenthsMl` 与 `targetHundredthsGram` 为 10 的整数倍、若启用目标重则确保 `compensationHundredthsGram < targetHundredthsGram`），保证：
- `document.validate()` 100% 通过；
- `CustomCurveAdapter.profile(document, scaleConnected: false/true, slot: 7)` 双态均返回合法 `CurveProfile` 且通过 `CustomCurveStartPolicy.permits(...)`；
- `CoffeeCommands.start(profile.parameters).frame` 100% 通过 `OutboundWritePolicy.authorizeCoffeeWrite(_:)`。

### 1.3 诚实反解与非破坏性编辑约定
`extract(from document: CustomCurveDocument) -> CurveSemanticExtraction`：
- 依据控制模式、段数与峰值特征推断最接近风格与语义参数；
- 将提取参数重新编译后与原 `CustomCurveDocument` 逐项比对（控制模式、Schema 形态、高级硬件标志 `pressureLogic`/`firstDurationSeconds`/`firstSegmentFlowMode`、段数、每段目标/水量、总水量与温度/液重）；
- 只要存在任何失真或差异即诚实置位 `isApproximate = true` 并给出原因列表；由 `compile(...)` 产出的文档往返 `extract` 严格满足 `isApproximate == false`。
- 编辑器切换到「语义向导」后，**在用户实际修改任一语义控件或切换风格卡片之前，绝不覆写原曲线的精确 4 段数值与高级标志**。

### 1.4 阶段与语义区双向映射
`CurveSemanticSection`（`.preinfusion` / `.mainExtraction` / `.tailDecline` / `.temperatureAndYield`）与预览图阶段索引双向映射：
- `stageIndices(for:stageCount:)` 与 `semanticSection(forStageIndex:stageCount:)` 保证点击 3–4 段曲线任意段均能精准高亮并定位到对应阶段或语义卡片（4 段拉杆的第 3、4 段共同映射至 `.tailDecline`）。

## 2. 预览图点选切段（`CurveStageSplinePlanner` + `CurveStageSparklineView`）
- `CurveStageSplinePlanner.stageIndex(atNormalizedX:in:)` 基于与样条完全一致的阶段归一化区间 `[startX, endX]` 进行纯函数命中解析。
- `CurveStageSparklineView` 与 `CustomCurveSparklineView` 仅增加默认值为 `nil` / `[]` 的可选参数 `selectedStageIndex`、`highlightedStageIndices` 与 `onSelectStage`，保持所有既有只读调用 100% 零变更。
- 仅在 `onSelectStage != nil` 时附加 `SpatialTapGesture(coordinateSpace: .local)`；严禁使用 `DragGesture`，避免在 iOS `ScrollView` 内抢占纵向滚动。
- 选中阶段绘制柔和背景高亮带、顶部标识条与曲线节点标记，色板严格遵循固定语义压力蓝/流速青与阶段色。

## 3. 双模编辑器与 HOYI.AI 三向联动
- `CustomCurveEditorView` 顶部增加「语义向导 ⇄ 专业分段」分段切换：
  - 新建空白曲线默认进入语义向导，即开即用且初始状态校验通过；
  - 编辑已有曲线、打开 AI 草稿提案或编辑序列步骤默认保留专业分段视图展示完整参数，支持一键点图切段或切换语义向导直观微调。
- 所有数值控件复用 `HoyiNumericStepperRow`，所有 4 风格卡片与粉液比快选均使用非懒加载 `VStack`/`HStack`（严禁 `LazyVGrid`），全部触控区域 `>= 48×48pt`，全部数字使用 `Text(verbatim:)`，复杂区块加 `.hoyiTypeBoundary()`。
- **三向 AI 联动与 Sheet 协调**：
  1. `CurveAiHandoffPromptBuilder`（位于 `HoyiAI`）生成自然双语、脱敏且限长的「按当前豆子推荐曲线」与「复核优化当前草稿」提示词，绝不包含内部枚举词或原始路径；
  2. `AppShellStore+CurveAiHandoff` 解析当前默认豆（含烘焙度、产地、处理法、风味与默认粉重）与 AI 就绪态（`isAiReadyForCurveHandoff`）；
  3. 从曲线库打开编辑器触发 AI 时，先平滑关闭编辑器 Sheet，再在 `onDismiss` 回调弹出 `AiWorkbenchView` 并预填提示词，避免 iOS 双 Sheet 冲突；从 `AiEditorHandoffSheetHost`（工作台内）触发「请 AI 复核优化当前草稿」时，直接关闭子编辑 Sheet 并把提示词写入已打开的工作台输入框；
  4. 未配置 AI Key 时展示清晰友好的引导提示并支持一键跳转供应商管理页，离线语义编辑与点图切段完全不受影响；
  5. 全部联动严格复用现有 `propose_custom_curve` → `awaiting_editor` 人工保存路径，零静默写盘、零自动启萃。
