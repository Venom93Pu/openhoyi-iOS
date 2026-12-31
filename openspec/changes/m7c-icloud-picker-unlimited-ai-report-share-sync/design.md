# Design: m7c-icloud-picker-unlimited-ai-report-share-sync

## 1. iCloud Drive 目录选择与异步探针根治（`HoyiApp`）

### 1.1 原生 `.fileImporter` 与防 Sheet 冲突
- 在 `CloudDriveSyncSettingsSection.swift` 移除嵌套 `.sheet(isPresented: $showFolderPicker) { BackupFolderPickerSheet(...) }`，改用 SwiftUI 原生 `.fileImporter(isPresented: $showFolderPicker, allowedContentTypes: [.folder], allowsMultipleSelection: false)`。
- 举一反三同步升级 `AppSettingsM1View.swift` 的自动备份目录选择器，避免设置页内同级 `.sheet` / `.fileImporter` 抢占。
- 在「选择 iCloud 目录」按钮下方添加简短人话引导：「请在文件选择器中进入 iCloud 云盘内的目标子文件夹（或点右上角新建），再点右上角“打开”」（同步英文文案）。

### 1.2 异步后台 `NSFileCoordinator` 与 Foundation 原子探针
- `CloudDriveSyncCoordinator.selectFolder(url:)`（与 `BackupFolderCoordinator` 对应路径）改为 `async throws`，在 `Task.detached` 执行全部文件系统与 `NSFileCoordinator` 操作，彻底消除 `@MainActor` 同步阻塞与 FileProvider XPC 超时。
- `probeFolderReadWrite(at:)` 执行顺序：
  1. 在持有 `startAccessingSecurityScopedResource()` 的作用域内，先通过 `NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: folderURL, options: .forMerging, error: &coordError)` 协调访问目标目录，促发未物化 FileProvider 目录就绪；
  2. 在协调回调内使用 Foundation `resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])` 校验目标为目录且非 symlink（严禁在协调前用裸 `lstat` 拒掉未物化 FileProvider 目录）；
  3. 通过 `FileManager.default.contentsOfDirectory(at:includingPropertiesForKeys:)` 验证可读，并使用 Foundation 原子写 `Data("ok".utf8).write(to: probeURL, options: .atomic)` + 清理探针文件验证可写（替代易被 FileProvider 拒绝的裸 POSIX `open(..., O_NOFOLLOW)`）。
- 书签创建优先 `bookmarkData(options: .minimalBookmark, ...)`，失败时降级尝试 `options: []`。
- 首次成功绑定目录时自动将 `settings.enabled = true` 并立即发起一次同步；若失败则把易懂的非敏感错误说明（含系统错误域/码）呈现给用户，不吞错也不泄露敏感路径。
- 维持零 `.entitlements`、活跃萃取（`isShotActiveOrUnsettled`）暂停自动同步及 `.mock` 沙盒零写盘隔离。

## 2. AI 分析默认无硬上限与历史查询分页提效（`HoyiAI` + `HoyiData`）

### 2.1 可选有界、默认无上限预算模型
- `AiRequestBudgetConfiguration` 6 项字段升级为可选值且默认 `nil`：
  - `maxToolCalls: Int? = nil`
  - `maxWebSearches: Int? = nil`
  - `maxModelRequests: Int? = nil`
  - `maxLoopSteps: Int? = nil`
  - `maxCumulativeToolBytes: Int? = nil`
  - `wallTimeoutSeconds: TimeInterval? = nil`
- 提供 `AiRequestBudgetConfiguration.unlimited` 作为默认配置；保留传入显式非空数值时的有界校验、优雅 `tools: []` 收尾及 `.toolLimit`/`.requestLimit`/`.timeout` 熔断语义，确保调用方按需限流兼容。
- `AiChatPolicy.readTimeoutSeconds` 由 `60s` 放宽至 `180s`，适配深度思考模型长时间推理不中断流；保留用户随时主动停止（`Task.checkCancellation()`）与 200k 自动上下文压缩机制。
- `AiChatEngine` 在 `remainingWallTimeoutSeconds() == nil` 时不注入总时长倒计时上限，单次流请求采用 `readTimeoutSeconds`（180s），只要未取消且模型未结束即持续完成多步工具查询与总结。

### 2.2 `extraction_history` 分页上限提升
- `AiToolRegistry`、`DomainReadOnlyQuery` 与 `AiPromptTemplates` 同步将 `extraction_history` 的 `limit` 默认值提升为 `50`、最大上限提升为 `200`（1:1 一致），消除大模型按小页连刷几十轮历史记录的性能瓶颈；`extraction_samples` 保持默认 `500`、范围 `1..500`。

## 3. AI 分析报告高清长截图与历史曲线双向组合分享（`HoyiApp` + `HoyiPresentation`）

### 3.1 `AiReportPosterRenderer` 动态高高清渲染引擎
- 复用 `PosterCardRenderer` 瓷白（`.porcelain`）与深黑（`.obsidian`）Studio 视觉体系及 6+1 萃取曲线绘制逻辑（固定 4 阶段色与 4 实时指标色不随品牌色板漂移）。
- 定义 `AiReportShareOptions`（`theme`、`includeShotCurve`、`includeBeanAndTasting`、`includePhysicsSummary`、`includeSignature`）与 `AiReportShareInput`。
- 固定 `1080px` 宽度，按 Markdown 正文与已勾选模块动态计算画布高度（设置安全上限 `<= 16000px` 防止极端长文引发内存峰值 OOM，并在超限时优雅收束提示）：
  - 抬头区：OpenHOYI 标识、报告标题、日期时间、模型标签；
  - 可选萃取曲线区：6+1 曲线图 + 核心参数（曲线名/时长/液重/水温/峰值压力）；
  - 可选豆种与品鉴区：豆种/烘焙商/研磨度/评分/品鉴笔记；
  - 可选粉饼状态区：首滴时间、阻力均值、通道提示与滞留参考（自然人话表述）；
  - 主体正文区：通过 CoreText / `NSAttributedString` 渲染结构化 Markdown（标题、加粗、列表、键值表格、分隔线与段落间距），绝不残留原始 `**`/`###` 符号；
  - 底部区：可选吧台署名与克制水印。
- 提供 `renderLongImage(input:options:) -> UIImage`、`pngData(for:) -> Data?` 与 `plainTextExport(input:options:) -> String`。

### 3.2 `AiReportShareWorkbenchView` 与双向入口
- 实时异步离屏渲染预览，点击支持全屏可滚查看长图；提供「分享长图」（`ShareLink` PNG）、「保存到相册」（`UIImageWriteToSavedPhotosAlbum` + 清晰结果/权限反馈）与「复制文字」。
- 双向入口：
  - **入口 A（AI 对话助手气泡）**：在有正文内容的助手分析气泡操作区新增「分享长图」，默认绑定当前聚焦的 `selectedHistoryId`；若未绑定可直接在工作台从最近历史杯列表选一杯拼入。
  - **入口 B（历史曲线分享页 `ShotShareWorkbenchView` + `PosterCardRenderer`）**：新增可选开关「附带 AI 分析报告」，当该杯有自动点评或持久化分析报告时展示（多份报告支持切换选择），勾选后直接在原萃取海报下方无缝延展排入报告正文生成一体化长图。
  - **入口 C（单杯详情页 AI 点评卡 / 历史报告区）**：新增「分享报告」快捷入口直达 `AiReportShareWorkbenchView`。
- 严格遵循 UI 底线：所有可点击控件 `>= 48×48pt`、数字/ID 使用 `Text(verbatim:)`、无 `LazyVGrid`、复杂分区加 `.hoyiTypeBoundary()`，适配 iPad 横屏与 iPhone 18 Pro Max 竖/横屏安全区。

## 4. AI 分析报告独立持久化与 iCloud 增量同步（`HoyiData` + `HoyiAI` + `HoyiApp`）

### 4.1 `AiAnalysisReportStore` 独立落盘与备份纳入
- 新建 `Sources/HoyiData/AiAnalysisReportStore.swift`，数据落盘 `<root>/files/ai_analysis_reports_v1.json` 并纳入 `AppBackupSpec.coreFiles`（继续保持 23 组偏好备份结构不变）。
- `AiAnalysisReport`（`Codable, Equatable, Identifiable, Sendable`）仅存非敏感结构化字段：`id`、`shotId`、`title`、`markdownBody`、`curveId`、`curveName`、`beanName`、`modelId`、`createdAtMs`、`updatedAtMs`、`isPinned`，严禁包含 API Key、凭证或图片二进制。
- 支持 `upsert`、`delete`（记录软删除墓碑）、`reports(forShotId:)`、`allReports()`、`reloadFromDisk()` 及最近 500 条容量上限保护；Mock 模式隔离落盘至 `mock-sandbox/files/`。

### 4.2 iCloud Drive `devices/<deviceId>/ai_reports.json` 同步与无 Key 对端可读
- `CloudDriveSyncModels` / `CloudDriveSyncMerge` / `CloudDriveSyncEngine` 新增每设备文件 `devices/<deviceId>/ai_reports.json`，按 `report.id` + `updatedAtMs` LWW 与 `SyncTombstone` 确定性合并，同步摘要计入报告数。
- `AppAiCoordinator` 在 AI 助手产出有效分析回复完成时，按 message/turn ID 自动 `upsert` 至 `AiAnalysisReportStore` 并通知 `AppShellStore` 触发增量同步；同步完成后自动 `reloadFromDisk()` 并刷新历史详情/分享入口。
- 核查并放行 `PortableAiSessionSync`：对端设备即使未配置任何 AI API Key，也能正常落盘同步来的 `ai_sessions.json` 与 `ai_reports.json`，保证跨设备无 Key 阅读与分享长图畅通无阻。
