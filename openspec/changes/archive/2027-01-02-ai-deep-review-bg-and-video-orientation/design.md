# Design: AI 深度复盘历史查询根治、关窗后台保活与无底录像横竖屏修复

## 1. AI 深度复盘历史查询、复现度与防循环护栏（方案 A）

### 1.1 `DomainReadOnlyQuery.extractionHistory` 与双端对齐
- 新增可选参数 `shotId: String? = nil`（校验 `ExtractionSamplesProjection.isValidShotId`）与 `focusedShotId: String? = nil`。
- 兼容语义：
  - 若传入 `selectedHistoryId`（底层直接单测或强隔离调用方），继续保持严格过滤仅返回该 `shotId`。
  - 在 HOYI.AI 单杯深度复盘场景下（方案 A），`AiToolRegistry.executeExtractionHistory` 将 `scope.selectedHistoryId` 作为 `focusedShotId` 传入（不再静默锁死过滤），并放行可选 `shotId`、`curveId`、`beanId`、`beanQuery`、`sinceMs`、`untilMs`、`updatedSinceMs`、`offset`、`limit`：
    - 传 `shotId` 时精准返回该单杯；
    - 传 `beanId` / `curveId` / 空参时可只读翻看同豆或同曲线往期演进，同时返回 JSON 顶层带 `"focusedShotId": "<id>"`（仅聚焦时出现）方便模型区分主复盘对象与参考杯。
  - **写提案安全隔离严格不变**：`propose_brew_review`、`propose_shot_cleanup` 仍强制绑定 `scope.selectedHistoryId`，严禁越界修改或清理其他杯。
  - **`extraction_samples` 隔离**：`ExtractionSamplesProjection` 保持既有 `selectedHistoryId` 单测契约不变，同时在 `AiToolRegistry.executeExtractionSamples` 返回 `not_found` 时，若处于单杯聚焦且请求了其他 `shotId`，补充可读提示说明采样明细仅聚焦当前单杯（对比往期请使用 `extraction_history` 的摘要与 `physicsDiagnostics` / `consistencyReport`）。
- **清晰参数错误**：新增 `DomainReadOnlyQuery.invalidArgumentsJSON(detail:)`（脱敏、<= 200 字符），当 `executeExtractionHistory` 或其他只读工具遇到不支持参数（如未知键名或非法类型）时显式返回允许的参数列表与原因，杜绝黑盒重试。

### 1.2 真实注入 `consistencyByShotId` 与只读性能缓存
- 在 `AiReadOnlyDataSource` 新增默认实现方法 `pinnedGhostShotId() async -> String?`（`AppReadOnlyAiDataSource` 读取 `store.pinnedGhostShotId`），并在 `OpenMcpToolRegistry` 中同样读取 `.chartDisplay` 下的 `ghost_pinned_shot_id`。
- 在 `HoyiData` 新增共享纯逻辑工具 `ShotHistoryEnrichmentCache`（或 actor 级只读缓存，按 `(shotId, sampleCount/endedAtMs/curveId)` 缓存 `ShotPhysicsAnalysis` 与按页共享已加载 `[ShotPoint]`），避免单次或连续 `extraction_history` 调用对同批记录重复读盘与重算物理诊断：
  - 为当前页记录批量加载采样（并复用已加载采样去算 `consistencyByShotId`：每个同曲线候选最多按 `ShotConsistencyScorer.maxRecentBaselineCount` 取近 5 杯 + pinned Ghost，严格沿用 `AppShellStore.computeSingleShotConsistency` 的 2 层优先级和 `>= 2` 点有效样本门槛）。
  - HOYI.AI `extraction_history` 与 Open MCP `list_extraction_history` 共用同一份 `ShotConsistencyScorer` 计算口径，严格 1:1 对齐。

### 1.3 `AiChatEngine` 重复/无进展工具调用护栏
- 保持默认 `AiRequestBudgetConfiguration.unlimited` 不设硬次数上限。
- 在 `AiChatEngine.sendTurn` 的单轮工具循环内维护规范化调用签名计数 `(toolName, canonicalArgsJSON)`：
  - 同一轮内若对同一只读工具用完全等价的规范化参数连续/累计调用达到第 2 次起（此前结果未变化），不再重复执行底层 IO，直接返回 `status: "already_fetched"` + 温和引导语（`dataOnly: true`），提示模型前面已返回相同结果，直接基于已有证据回答；
  - 若同一工具在单轮内连续报错（`isError == true`）达 3 次，返回温和引导停止重试该工具。
- 同步更新 `AiPromptTemplates.buildSystemPrompt`（中/英双语），说明单杯深度复盘可用 `extraction_history(shotId: ...)` 查本杯权威元数据与 `consistencyReport`，并可按需 1 次查询同豆/同曲线往期记录对比趋势，严禁重复相同查询。

## 2. AI 关窗后台状态可见与短时切后台保活

### 2.1 后台运行态与入口零抖动指示
- 在 `AppAiCoordinator` 增加独立轻量状态：
  - `isWorkbenchPresented: Bool`（由 `AppShellStore.openAiWorkbench` / `closeAiWorkbench` 同步）
  - `enum AiBackgroundActivityState: Equatable, Sendable { case idle, running, unreadCompleted, unreadFailed }`
  - 当 `isStreaming == true && !isWorkbenchPresented` 时表现为 `.running`；
  - 当某轮在 `!isWorkbenchPresented` 时正常完成则置 `.unreadCompleted`，失败（非主动取消）则置 `.unreadFailed`；
  - 当用户打开 HOYI.AI 弹窗（或新建会话/切沙盒/备份恢复）时自动清零未读标记。
- **保留运行中聚焦上下文**：在 `AppShellStore.openAiWorkbench` 中，当 `contextShotId == nil && completionShotId == nil && aiCoordinator?.isStreaming == true` 时，保留当前 `activeContextShotId` 不清空，避免切回小窗丢失聚焦单杯胶囊。
- **通用紧凑入口提示（`0pt` 几何稳定）**：
  - 在 `HomeView`、`BeansWorkbenchView`、`CurvesM1PickerView`、`ExtractionHeaderBarView` 复用统一轻量指示逻辑：
    - `.running`：用 `ProgressView().controlSize(.mini)` 替换或叠加在星标位（固定 `14×14pt` 槽位，零宽度跳动）；
    - `.unreadCompleted` / `.unreadFailed`：在星标右上角叠加 `6pt` 语义圆点（成功绿 / 琥珀警报），点击打开即自动清零。

### 2.2 有界 `UIApplication.shared.beginBackgroundTask` 保活
- 参照 `AppLanCoordinator.beginBackgroundGracefulDrain()`，在 `AppAiCoordinator` 新增 `handleScenePhaseChange(isActive: Bool, isBackground: Bool)`（由 `HoyiAppMain` 的 `.onChange(of: scenePhase)` 路由调用）：
  - 仅在 `isBackground && isStreaming`（且非 Mock）时申请 `UIApplication.shared.beginBackgroundTask(withName: "OpenHOYI.AiActiveTurn")`；
  - 轮次结束、取消、切回 `.active`、切沙盒或系统回调 expiration handler 时幂等调用 `endBackgroundTask` 并置回 `.invalid`；
  - 严格遵守单 Target 零多余后台权限，系统配额耗尽前安全交还句柄，不强行取消仍在收尾的请求，如网络被系统挂起中断则展示清晰可重试的中文/英文提示。

## 3. 无底萃取录像全链路横竖屏修复

### 3.1 录制与预览端：iOS 17+ `AVCaptureDevice.RotationCoordinator`
- 在 `LocalAVShotCameraSource` 引入封装好的方向协调逻辑：
  - 为当前活跃 `AVCaptureDevice` 与可选绑定 `AVCaptureVideoPreviewLayer` 创建 `AVCaptureDevice.RotationCoordinator`（在 `@MainActor` 维护并 KVO 监听 `videoRotationAngleForHorizonLevelPreview` 与 `videoRotationAngleForHorizonLevelCapture`）。
  - 预览层实时应用 `videoRotationAngleForHorizonLevelPreview`；`videoOutput` 连接在**非录制态**实时同步 `videoRotationAngleForHorizonLevelCapture`（外部 UVC 或不支持角度时安全兜底为 `0°` / 界面方向），并在 `capturePreviewSnapshot` 与 `startRecording` 前主动同步一次最新角度。
  - **录制期角度锁定不变量**：一旦 `activeWriter != nil`，冻结 `videoOutput.connection.videoRotationAngle`，防止录制中途旋转手机导致 `CVPixelBuffer` 宽高翻转触发 `AVAssetWriter` 报错；`stopRecording` / `cancelRecording` 结束后立即补应用待更新角度。
- 在 `ShotCameraCompanionView` 的 `ShotCameraPreviewUIView`（以及 `ExtractionCameraPillView` 复用的同一组件）绑定 `LocalAVShotCameraSource` 的预览层；同时为 `ShotCameraQRScannerViewController` 补齐界面方向同步，解决 iPad 横屏扫码侧向问题。

### 3.2 持久化旋转元数据、自适应回放与 AI 关键帧联动
- `ShotMediaRecord` 增补向后兼容字段 `displayRotationDegrees: Int`（规范化为 `0 / 90 / 180 / 270`，自定义 `Codable` 解码缺省时回退 `0`，兼容既有 `.media.json`）。
- `ShotMediaStore` 新增 `updateDisplayRotation(degrees:forShotId:)`：原子持久化新角度并清理该杯缓存关键帧（`removeKeyframesLocked`），确保后续 AI 复盘重新生成正向 3×3 拼图。
- `ShotVideoPlaybackPanelView`：
  - 加载视频时异步读取轨道 `naturalSize` 与 `preferredTransform` 得到原生显示尺寸，结合 `record.displayRotationDegrees` 计算真实显示宽高比；
  - 视口高度按真实方向自适应（横屏 16:9 紧凑饱满，竖屏适当增高至 `compactLandscape ? 216 : 320`，严守 iPad 与 iPhone 18 Pro Max 440pt 矮横屏不裁切）；
  - 播放器层内按 `displayRotationDegrees` 做精确居中缩放旋转变换（无黑边裁切丢失），在工具栏新增一键 `旋转 90°` 按钮（`>= 48×48pt`），支持即时修正已有错向或平放拍摄的视频；
  - `ShotVideoPhotoLibraryExporter` 当 `displayRotationDegrees != 0` 时，通过无损 `AVMutableComposition` 叠加旋转 `preferredTransform` + `AVAssetExportPresetPassthrough` 导出正向视频至系统相册。
- `ShotVideoContactSheetRenderer` 新增可选 `additionalRotationDegrees: Int = 0`（旋转 `CGImage` 后再做居中裁方与 CoreText 水印绘制），`AppAiCoordinator` 将 `record.displayRotationDegrees` 写入 `StagedShotVisualContext.signature` 并传入渲染器。
