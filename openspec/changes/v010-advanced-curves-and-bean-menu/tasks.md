# Tasks: v0.10.0 高级曲线全链路与首页豆单/研磨度推荐

## Wave 2A: `HoyiProtocol` 核心协议、Schema 4、映射与 Share v3
- [ ] 2A.1 新增 `Sources/HoyiProtocol/HotSwitchFramePolicy.swift`：实现 `HotSwitchStageMode`、`HotSwitchFrameBuilder`（`slot=7`、`firstDurationSeconds=254`、`bloomBuffer=3`、`firstFlowTenths=10`、`maxSafetyWaterMl=500`）与 `HotSwitchFramePolicy.permits`。
- [ ] 2A.2 新增 `Sources/HoyiProtocol/AdvancedCurveProfile.swift` 与 `AdvancedCurveCatalog.swift`：实现 1–20 段模型、自动安全超时/水量护栏、`permitsHotSwitchParameters`、`legacySummaryStages`、`removeStageAt`/`duplicateStageAt` 与 4 条中英本地化只读预设（`adv-preset-*`）。
- [ ] 2A.3 新增 `Sources/HoyiProtocol/AdvancedCurveMapper.swift`：实现 `fromTraditional` 无损升级、`DowngradeReason` 评估与 `toTraditionalDocument` 降级生成合法 Schema 3 文档。
- [ ] 2A.4 扩展 `Sources/HoyiProtocol/CurveShareCodec.swift` 与 `CustomCurveAdapters.swift`：支持 Schema 4 JSON 与指纹、Share v3（`0x03`、`maxSupportedVersion=3`、CRC 先于版本校验）、`CurveSequenceDocument.validate()` 与 `encodeV1Body` 拦截高级曲线，及 `CustomCurveAdapter` 适配 Stage 0。
- [ ] 2A.5 新增 `Tests/HoyiProtocolTests/AdvancedCurvesProtocolAndShareV3Tests.swift` 并运行 `swift test --filter HoyiProtocolTests`。

## Wave 2B: `website/curve/` Web Share v3 落地页（与 2A 并行）
- [ ] 2B.1 更新 `website/curve/curve.js`、`website/curve/curve.css`（及必要时 `index.html`）：实现 `VERSION_V3 = 3`、`MAX_SUPPORTED_VERSION = 3` 大端二进制解码、CRC 先于版本校验、`renderAdvancedChart` SVG 与 `renderAdvancedRecipe` 3 KPI + 1–20 段芯片，保留双语切换且零 RUM。
- [ ] 2B.2 新增 `scripts/test_web_curve_v3.mjs`（并在 Swift 测试或脚本中用真实 `CurveShareCodec` 编码的 v1/v2/v3 与合法 CRC v4 向量交叉验证）。

## Wave 3A: `HoyiSession` & `HoyiBluetooth` 热切执行引擎与 Mock
- [ ] 3A.1 更新 `Sources/HoyiSession/GattTypes.swift`、`DeviceSession.swift` 与 `ExtractionController.swift`：加入 `CoffeeDeliveryKind.hotSwitch`、`StopReason.stageComplete`、`hotSwitchExtraction`、`StopOwner.generation`、`requirePreflightTareBaseline`、`stopWithReason`、`hotSwitch` 及跨热切 `elapsedSeconds` 拼接（保留全部安全门禁与 `Unknown` 禁重试）。
- [ ] 3A.2 新增 `Sources/HoyiSession/HotSwitchExecutionController.swift`：实现 1–20 段调度、`onRunningStarted` 锚点、独立秒/水 `0x80` 拼接、突跳过滤（`>1.5g/400ms`）、250ms 前瞻、2 帧防抖、断秤/心跳超时急停、单杯目标液重覆写与 `buildPersistedStageMarkers`。
- [ ] 3A.3 更新 `Sources/HoyiSession/MockRuntime.swift`：实现 `hotSwitch`（120s 上限、保持压力与杯重不泄压）与 `isBloomHotSwitch` `firstFlowTenths == 0 || 10` 修复。
- [ ] 3A.4 更新 `Sources/HoyiBluetooth/LiveRuntimeBridge.swift`：集成 `HotSwitchExecutionController`（启动底层 `ExtractionController.start` 传 `targetHundredthsGram = 0` + `requirePreflightTareBaseline = profile.requiresScale` 防止单段 `ExtractionPolicy` 抢跑）、无秤禁启门禁、10Hz 秤心跳、只读 `LiveRuntimeSnapshot` 热切状态投射（不污染 `machineWritePendingBusy`）及禁止对高级曲线发起 `0x08` 写入。
- [ ] 3A.5 新增 `Tests/HoyiSessionTests/HotSwitchSessionAndEngineTests.swift` 与 `Tests/HoyiBluetoothTests/LiveRuntimeHotSwitchTests.swift`，运行 `swift test --filter "HoyiSessionTests|HoyiBluetoothTests"`。

## Wave 3B: `HoyiData` 存储、旁路、同步兼容与研磨度引擎（与 3A/3C 并行）
- [ ] 3B.1 新增 `Sources/HoyiData/MachineLeverRecipeResolver.swift`（对 `adv-preset-*` 和 `isAdvancedMode` 返回 `nil`）与 `Sources/HoyiData/BeanGrindRecommendation.swift`（14d/8杯 vs 6杯、`0.82^i * ratingFactor`、归一化、意式/手冲隔离含 `adv-preset-*` 归意式、`latestNextAdjustment`）。
- [ ] 3B.2 更新 `CustomCurveStore.swift`、`CurveLibrary.swift`（`PresetSlots.bind` 保持 `adv-preset-*` 裸 ID、`isRecognizedCurveReference` 识别并路由至 `wireSlot = 7, selectCurve = true`）、`CurveUsageLedger.swift`、`CurveSequenceStore.swift` 与 `TodayBeanMenuStore.swift`（`show_card_grind` 默认 `true`）。
- [ ] 3B.3 更新 `ShotHistoryStore.swift`、`AppBackupSpec.swift`、`AppBackupEngine.swift` 与 `Sync/{CloudDriveSyncModels,CloudDriveSyncMerge,CloudDriveSyncEngine}.swift`：实现 `stage-markers-<id>.tsv` 旁路、ZIP 白名单、零破坏性 `SyncedShotShardDocument.stageMarkersSidecarTSV`（上传读取、下载校验头行/`<= 512 KiB`/防符号链接、tombstone 删除同步清除本地旁路）与 Schema 4 `draft-*` 跨端同步。
- [ ] 3B.4 新增 `Tests/HoyiDataTests/AdvancedCurvesStorageSyncAndGrindTests.swift` 并运行 `swift test --filter HoyiDataTests`。

## Wave 3C: `HoyiPresentation` 筛选、动态岛、切段对齐、扩展 CSV 与布局（与 3A/3B 并行）
- [ ] 3C.1 新增 `Sources/HoyiPresentation/CurveLibraryFilterPolicy.swift` 与 `TodayBeanMenuPresentation.swift`（`ALL -> ADVANCED -> SEQUENCE -> 烘焙度`、`customOnly` 排除 `adv-preset-*`、5+ 段双语副标、`CardGrindRowVisibility` 三态对齐）。
- [ ] 3C.2 更新 `ExtractionIslandPolicy.swift`（新增 rank 3 CRIT 断秤与 rank 6 WARN 需秤）、`BrewFeedbackPolicy.swift`（纳入 `.stageComplete`）、`ComparisonProjection.swift`（`ExtractionReference.alignMarkers`）、`ShareWorkbenchModels.swift`（6+3 安全扩展 CSV）、`CurveStageSplinePlanner.swift`（Schema 4 绘图）、`RecoveryPresentationPolicy.swift`（`HomeTopBannerLayout.todayMenuWidthPt = 96` -> `124pt` 保留区）与 `HoyiLocalization.swift`（中英零残留词条）。
- [ ] 3C.3 新增 `Tests/HoyiPresentationTests/V010AdvancedCurvesAndBeanMenuPresentationTests.swift` 并运行 `swift test --filter HoyiPresentationTests`。

## Wave 4A & 4B: HOYI.AI (`DomainBridge` + `HoyiAI`) 与 Open MCP (`HoyiNetwork`)
- [ ] 4A.1 更新 `Sources/HoyiData/DomainBridge/{DomainProposalModels,DomainReadOnlyQuery,DomainCurveProposalValidator,DomainActionProposalValidator,DomainEditorDraftTokens}.swift` 与 `Sources/HoyiAI/{Tools/AiReadOnlyDataSource,Tools/AiCurveDetail,Tools/AiCurveCard,Tools/AiToolRegistry,Agent/AiPromptTemplates}.swift`：实现 Schema 4 1–20 段只读投影（闷蒸无伪压力、放宽曲线字节上限至 `32 KiB`）、`adv-preset-*` 全链路放行与禁删（含 `DomainEditorDraftTokens.isCurveEntryAvailable` 防 `.staleRevision`）、防降级覆写拦截、`propose_curve_meta` 保留 `advancedProfile` 与双秤态热切校验。
- [ ] 4A.2 新增 `Tests/HoyiAITests/AiAdvancedCurvesSyncTests.swift` 并运行 `swift test --filter HoyiAITests`。
- [ ] 4B.1 更新 `Sources/HoyiNetwork/OpenMCP/OpenMcpToolRegistry.swift` 同步所有只读/写入/提案工具与收件箱摘要，新增 `Tests/HoyiNetworkTests/OpenMcpAdvancedCurvesTests.swift` 并运行 `swift test --filter HoyiNetworkTests`。

## Wave 5A / 5B / 5C: `HoyiApp` 原生 SwiftUI 集成与栈深防护
- [ ] 5A.1 新增 `Sources/HoyiApp/Shell/AppShellStore+V010AdvancedCurves.swift` 并轻量接入 `AppShellStore` / `AppShellStore+M5cLan.swift`；更新 `ExtractionView`、`ExtractionDynamicIslandView`、`LiveExtractionCanvasChart`、`DualShotComparisonView`、`HistoryListAndDetailView`、`ShotShareWorkbenchView` 与 `PosterCardRenderer`（切段竖线、`#1/#2` 胶囊、6+3 CSV、`.hoyiTypeBoundary()`）。
- [ ] 5B.1 新增 `Sources/HoyiApp/Curves/AdvancedCurveEditorView.swift`；更新 `CurvesM1PickerView`、`CustomCurveEditorView`、`CurveStageSparklineView`、`CurveSequenceEditorView`、`CurveShareWorkbenchView`、`CurveImportWorkbenchView` 与 AI 卡片视图（1–20 段编辑/预览/互转/分享/禁用编排/栈深隔离；局部新文案用 `strings.bi(...)` 不改 `Localizable.xcstrings`）。
- [ ] 5C.1 新增 `Sources/HoyiApp/Beans/TodayBeanMenuSheetView.swift`；更新 `HomeView`（无框「豆单 / Menu」图标与三端横幅避让）、`OneShotOverrideSheet`（高级曲线末段液重单杯覆写 `max(prevWeight+50, 50)...20000` 钳位）、`BeansWorkbenchView`、`BeanDetailBentoViews` 与 `BeanEditorSheets`（三态研磨度行、详情参考研磨卡、`show_card_grind` 开关、起始参考研磨度输入；局部新文案用 `strings.bi(...)`）。

## Wave 6: 工程同步、双模拟器回归、Release 栈深审计与安全门禁
- [ ] 6.1 运行 `xcodegen generate` 同步 `OpenHOYI.xcodeproj`，执行全量 `swift test` 与 Node `scripts/test_web_curve_v3.mjs` 跨端校验。
- [ ] 6.2 运行 `bash scripts/run_dual_sim_uitests.sh --suite <受影响测试套件>` 在 iPad 与 iPhone 18 Pro Max 双模拟器验证新交互与布局。
- [ ] 6.3 执行 Release `arm64` 构建与全符号栈深审计（确认 `DEMANGLE_BAILOUTS = 0` 且 `MAX_DEMANGLED < 12,000`）。
- [ ] 6.4 同步更新 `README.md` / `README_EN.md`（明确标注物理机实时 `0x02` 热切为 `待真机验收`），执行 `openspec validate --all --strict --no-interactive` 与 `python3 scripts/audit_public_safety.py`（均 0 报错 0 违规）。
