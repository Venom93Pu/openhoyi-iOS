# ai-deep-review-bg-and-video-orientation Specification

## Purpose
规范 HOYI.AI 与 Open MCP 单杯深度复盘只读历史对比与一致性评分对齐、轮内重复工具调用护栏、弹窗关闭后台运行可见性与有界保活，以及无底萃取录像的水平方向采集、自适应回放与无损旋转持久化。

## Requirements

### Requirement: Single-Shot Deep Review Read-Only History & Consistency Parity
`extraction_history`（HOYI.AI）与 `list_extraction_history`（Open MCP）SHALL 支持可选 `shotId` 精准过滤并注入由 `ShotConsistencyScorer` 计算的 `consistencyReport`。单杯深度复盘下，HOYI.AI `extraction_history` MUST 暴露 `focusedShotId` 且允许按 `beanId`/`curveId` 只读检索往期对比记录，同时 `propose_brew_review`、`propose_shot_cleanup` 与硬件控制零权限边界 MUST 保持严格单杯锁定与零直写。

#### Scenario: Focused single-shot deep review queries current shot by shotId and compares same-bean history with consistencyReport
- **WHEN** 用户从某杯进入单杯深度复盘，模型先后调用 `extraction_history(shotId: focusedId)` 与 `extraction_history(beanId: beanId, limit: 10)`
- **THEN** 两次调用均 SHALL 成功返回权威元数据、物理诊断与同曲线 `consistencyReport`（含 `focusedShotId` 标注），且写提案工具仍 MUST 拒绝针对非聚焦杯的修改或删除提案。

#### Scenario: Invalid extraction_history arguments return actionable sanitized error
- **WHEN** 模型向 `extraction_history` 传入未知参数名或非法类型
- **THEN** 工具 MUST 返回 `isError: true` 与包含脱敏允许参数说明的 `invalid_arguments` JSON，避免模型盲猜重试。

### Requirement: In-Turn Duplicate Tool Call Guard & Physics Diagnostics Caching
`AiChatEngine` SHALL 保留默认 `AiRequestBudgetConfiguration.unlimited` 配置，但在单轮内对同一只读工具使用等价规范化参数重复调用或连续参数报错达阈值时 MUST 拦截并返回可恢复引导 JSON（`dataOnly: true`），阻止死循环；`AiToolRegistry` 与 `OpenMcpToolRegistry` MUST 复用共享采样/物理诊断只读结果以减少重复读盘。

#### Scenario: Repeated identical extraction_history calls in one turn are intercepted gracefully
- **WHEN** 模型在同一轮内连续两次使用等价参数调用 `extraction_history`
- **THEN** `AiChatEngine` SHALL 仅执行首次底层查询，第二次直接返回可恢复的 `already_fetched` 引导 JSON 并允许模型正常收敛输出最终回答。

### Requirement: Background AI Turn Visibility & Bounded iOS Background Preservation
关闭 HOYI.AI 弹窗时系统 SHALL 保持进行中的推理与工具任务继续运行并在流式期间重开无参入口时保留当前 `activeContextShotId`；当弹窗关闭期间任务运行、完成或失败时，主界面及各模块 `HOYI.AI` 入口 MUST 以 `0pt` 布局抖动方式展示对应状态（适配 iPad 横屏与 iPhone 18 Pro Max 竖/横屏 `>= 48×48pt` 触控区）；App 进入 `.background` 且存在 Live 流式任务时 MUST 申请有界 `beginBackgroundTask` 并在完成或到期前幂等释放。

#### Scenario: Closing AI workbench preserves running turn and surfaces unread completion badge
- **WHEN** 用户发起深度复盘后点击 `×` 关闭弹窗且任务在后台完成
- **THEN** 正在运行的轮次 SHALL 不被取消，完整回复与报告自动落盘，主界面 `HOYI.AI` 入口显示未读完成圆点；用户再次点开 `HOYI.AI` 后圆点清除且可直接阅读完整复盘结果。

#### Scenario: Reopening HOYI.AI without explicit shot scope while streaming preserves active focus
- **WHEN** 一轮聚焦单杯的复盘正在后台运行，用户从首页点击 `HOYI.AI` 按钮重新打开弹窗
- **THEN** `activeContextShotId` MUST 保持原聚焦单杯不被清空，实时流式进度与工具步骤立即衔接显示。

### Requirement: Horizon-Level Bottomless Video Capture, Adaptive Playback & Non-Destructive Rotation
`LocalAVShotCameraSource` MUST 弃用硬编码 `90°` 旋转角，改用 `AVCaptureDevice.RotationCoordinator` 同步横竖屏取景与录制方向，并在录制活跃期冻结输出旋转角防 `AVAssetWriter` 维度跳变（真实相机硬件方向需实机验收，纯逻辑映射与状态机由单测覆盖）；`ShotMediaRecord` SHALL 向后兼容持久化 `displayRotationDegrees`（`0/90/180/270`），历史回放、AI 3×3 关键帧拼图与相册导出 MUST 一致应用该旋转并自适应横竖屏视口高度。

#### Scenario: Rotating an existing sideways clip updates playback, invalidates keyframe cache, and rotates AI contact sheet
- **WHEN** 用户在历史详情录像面板点击 90° 旋转并保存至 `ShotMediaStore`
- **THEN** `ShotMediaRecord.displayRotationDegrees` SHALL 原子更新为规范化角度（`0/90/180/270`）、清除旧关键帧缓存、在回放视口即时按新宽高比正向展示，且 `ShotVideoContactSheetRenderer` 渲染的 3×3 关键帧拼图 MUST 同步旋转至正向。

#### Scenario: Active recording freezes capture rotation angle until stop or cancel
- **WHEN** 录制进行中设备发生物理旋转
- **THEN** 录制旋转协调状态机 MUST 保持当前录制会话的编码方向锁定不变，待录制结束或取消后再应用最新水平方向角。
