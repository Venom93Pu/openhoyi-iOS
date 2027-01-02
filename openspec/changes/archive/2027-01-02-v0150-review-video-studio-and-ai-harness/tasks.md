# Tasks: v0.15.0 复盘影像工作室、Tool Harness 2.0 与单杯独立会话

## 1. Track A — Tool Harness 2.0（`HoyiData` + `HoyiAI`）
- [x] 1.1 在 `Sources/HoyiData/DomainBridge/ExtractionSamplesProjection.swift` 新增 `compactColumnarTelemetry(points:maxSamples:)`，保留首尾/首滴/峰压/通道尖峰点并压缩至 `< 14 KiB`，同时 100% 保持既有 `extraction_samples` 12 列与 `32_000` 字符分页契约。
- [x] 1.2 在 `Sources/HoyiAI/Tools/AiReadOnlyDataSource.swift` 新增 `AiShotVideoReviewMetadata` 与默认返回 `nil` 的 `shotVideoReviewMetadata(shotId:)`。
- [x] 1.3 在 `Sources/HoyiAI/Tools/AiToolRegistry.swift` 规范化 `extraction_history` 中 `<= 0` 的 `sinceMs`/`untilMs`/`updatedSinceMs` 为 `nil`，新增本地工具 `shot_review_dossier`（保留全部 23 个既有本地工具，总计 24 个本地 / 25 个 DeepSeek），自动登记已读 ID 并精简冗余工具说明。
- [x] 1.4 在 `Sources/HoyiAI/Agent/AiPromptTemplates.swift` 精简 `buildSystemPrompt`，指导单杯复盘首调 `shot_review_dossier(shotId)`，并补充已标定无底视频精确引用 `#1..#9` 秒数与未标定禁臆造对齐的视觉指导。
- [x] 1.5 新增 `Tests/HoyiAITests/M15AiHarnessTests.swift` 并同步 5 处既有工具数断言，覆盖 `<= 0` 时间戳归一化、`shot_review_dossier` 单次汇总与作用域/已读登记、`compactColumnarTelemetry` 压缩与里程碑保留、提示词与工具数断言。

## 2. Track B — 单杯独立加密会话、跨端同步图证与并发只读工具（`HoyiAI`）
- [x] 2.1 在 `Sources/HoyiAI/Agent/AiProtocolHistory.swift` 新增 `AiTranscriptAttachmentKind`、`AiTranscriptAttachmentRef` 与向后兼容解码的 `AiTranscriptMessage.attachmentPreviews`（同步扩展 `AiTurnInput`）。
- [x] 2.2 在 `Sources/HoyiAI/Security/AiSessionStore.swift` 新增 `shotScopeId` 独立加密槽 `shot-<shotIdSlug>-<slotSlug>.v1`（校验 `shotId` 防路径穿越、AAD 绑定 `":shot:<shotId>"`、`hasSession`、`hasAnySession`、`deleteSessions(forShotScopeId:)` 及可读单杯槽枚举发现），同时保持全局 `slot-<slotSlug>.v1` 100% 兼容。
- [x] 2.3 在 `Sources/HoyiAI/Security/PortableAiSessionSync.swift` 扩展跨端同步以拉平全局与单杯会话（向后兼容 `shotScopeId: String?`、`makeSlotKey(..., shotScopeId:)`、`registerKnownSlot`、接收端本地重加密与删除墓碑），并保留 `attachmentPreviews` 同步去 EXIF 有界 JPEG 预览载荷（单图 `<= 220 KB`、总文件严守 `CloudDriveSyncSpec.maxJsonFileBytes` 优先淘汰最旧图、接收端校验魔数与 `<= 260 KB` 写入 `0o700` 免备份 `<sandbox>/ai/synced_previews/<id>.jpg`），同时保持原始 `AiInlineImagePayload` 剥离与密钥脱敏全绿。
- [x] 2.4 在 `Sources/HoyiAI/Agent/AiChatEngine.swift` 实现 `activeSessionScopeShotId` 单杯会话路由、透传 `attachmentPreviews`，以及连续只读工具批的 Swift 6 `withTaskGroup` 并发执行（严格保序、保留去重与预算计账、提案类工具保持严格串行）。
- [x] 2.5 新增 `Tests/HoyiAITests/AiPerShotSessionAndAttachmentTests.swift` 并保持 `PortableAiSessionSyncTests.swift` 全绿，覆盖单杯/全局隔离、跨槽 AAD 重放拒绝、删杯级联清理、旧会话向后兼容解码、单杯会话与墓碑跨端往返、有界预览图校验/预算裁剪、敏感凭证脱敏及只读并发保序加速。

## 3. Track C — 复盘时刻提取器与长图关键帧模型（`HoyiData` + `HoyiPresentation`）
- [x] 3.1 新增 `Sources/HoyiData/ShotMedia/ShotReviewMomentExtractor.swift`（`ShotReviewMomentTone`、`ShotReviewVideoMoment`、`extractMoments`），实现中英时间戳提取、非时间单位过滤、`1,200ms` 优先级去重、越界跳过不 `clamp`、未标定返回 `[]` 及物理/阶段锚点回退。
- [x] 3.2 在 `Sources/HoyiPresentation/AiReportShareModels.swift` 新增 `AiReportShareOptions.includeShotVideoKeyframes`（默认 `true`）、`AiReportPosterKeyframeSpec` 与 `selectPosterKeyframes(from:maxCount:)`。
- [x] 3.3 在 `Tests/HoyiDataTests/ShotMediaStoreTests.swift` 与 `Tests/HoyiPresentationTests/AiReportShareFormattingTests.swift` 补齐 `ShotReviewMomentExtractor`（含 Plan B 精对齐回归）及长图关键帧选帧/默认开关单测。

## 4. Track D — 影像工作室 UI、关键帧长图渲染与历史原生报告阅读器（`HoyiApp`）
- [x] 4.1 在 `AppAiCoordinator` / `AppShellStore+M5bAI` / `AppShellStore+ShotCamera` 接入 `shotVideoReviewMetadata`、单杯独立会话 `shotScopeId` 路由、删杯级联清理单杯会话与本地/跨端同步 `attachmentPreviews`（含 `ai/synced_previews/`）加载。
- [x] 4.2 在 `Sources/HoyiApp/History/ShotVideoPlaybackPanelView.swift` 增加时间轴可点击 AI 锚点图钉与 `±1.2s` 底部实时诊断字幕，保留 `HorizontalChartScrubOverlay` 纵滑让渡与零 BLE 写入。
- [x] 4.3 在 HOYI.AI 气泡与证据条（`AiMessageBubbleViews.swift`、`AiTranscriptListView.swift`、`ShotVideoMomentReviewViews.swift`）实现原位 `0.5× ±2.0s` 片段慢放复核弹窗与 1-tap 可缩放关键帧/同步预览图灯箱，全部包裹 `.hoyiTypeBoundary()` 并满足 `>= 48×48pt` 与安全区要求。
- [x] 4.4 在 `Sources/HoyiApp/Media/AiReportPosterRenderer.swift` 与 `Sources/HoyiApp/AI/AiReportShareWorkbenchView.swift` 接入 `includeShotVideoKeyframes` 开关（无就绪已标定本地视频时自动隐藏/禁用），渲染最多 4 张应用 `displayRotationDegrees` 的去 EXIF 关键帧并维持 `1080px` 宽与 `<= 16000px` 高度防 OOM 上限。
- [x] 4.5 在 `Sources/HoyiApp/History/HistoryListAndDetailView.swift` 将「已保存的 AI 分析报告」升级为页内可展开原生 Markdown 阅读器（可选中文本与表格、无底图证缩略条），清晰分离「展开/收起」「继续本杯对话」「导出长图」三动作，并运行 `xcodegen generate`。

## 5. 验证、审计与收尾门禁
- [x] 5.1 运行 `openspec validate --all --strict --no-interactive` 与归档校验，确认 0 错误、0 警告。
- [x] 5.2 运行 `swift test`，8 个 Target 全量 **812 / 812 PASS**（48 XCTest + 764 Swift Testing，0 告警）。
- [x] 5.3 执行 `xcodegen generate` 与 `HoyiApp` iOS Simulator 编译（0 错误 0 警告），并通过双模拟器 XCUITest（iPad Pro 11" M5 + iPhone 18 Pro Max：`M8ShotVideoCaptureUITests`、`M5bAiWorkbenchUITests`、`M2BeansAndHistoryUITests` 共 10/10 用例 PASS）及 `test_web_curve_v3.mjs`（17/17 PASS）。
- [x] 5.4 Release `arm64` 符号栈深度审计（`scripts/audit_release_stack_depth.py`）与全历史公开安全审计（`scripts/audit_public_safety.py`，Phase 2 复核 0 findings）纳入 `v0.15.0` 发布打包门禁执行。
- [x] 5.5 真实多 Provider API 并发调用延迟、真机双端 LAN/iCloud 单杯会话与图证实时同步、真机相册写入授权及物理相机/无线伴侣端到端校准复盘已在文档与发布说明中如实区分为「待真机/真实 Key 验收」。
