# Design: v0.10.0 高级曲线全链路与首页豆单/研磨度推荐

本设计综合上游 `boolean93/openhoyi` PR #383（`67fa028d`）、PR #386（`592c646b`）与 PR #385（`f7bea476`）的技术规格（见协作板 `#6`、`#7`），适配 `openhoyi-iOS` 八模块 Swift 6 架构与单 Target Universal（iPad + iPhone 含 iPhone 18 Pro Max）自签边界。

---

## 1. 严禁引入与不可降级安全红线

### 1.1 明确排除范围（Zero Inclusion）
- **零埋点 / 零 RUM**：彻底排除腾讯 RUM/TDEM 及上游 `OpenHoyiAnalytics`、`trackRecipeImported` 等统计上报代码与依赖。
- **零实体打印**：彻底排除热敏小票（`ShotReceiptRenderer`）与硕方标签打印（`LabelPrintActivity` / AirPrint）逻辑与占位按钮。
- **单 Target 自签边界**：维持 `TARGETED_DEVICE_FAMILY = "1,2"` 单主 App Target，零额外 Entitlements（不引入 CloudKit / Push / Associated Domains）。

### 1.2 硬件安全不变量（Zero Weakening）
| 不变量 | v0.10.0 约束 |
|---|---|
| 固件门禁 | 仅 `1.1.3`–`1.1.6` 允许控制；跟随压与控流热切同样经过 `CustomCurveFirmwarePolicy.permits(_:firmware:)` |
| 告警阻断掩码 | 维持 `0xBFFF`（仅 `C16` 非阻断）；`DeviceSession.hotSwitchExtraction` 每次入队及 `beforeDispatch` 均校核 `CoffeeAlarmPolicy.permitsNewControl` |
| `Unknown` 禁重试 | `HOT_SWITCH` 收到 `.unknown` 立即清空展示去皮基线、置 `.outcomeUnknown` / `active = false`，严禁自动重试或补发热切 |
| 持久化屏障 | `F_FULLFSYNC` 恢复屏障与先 marker 后 record 语义不变；`stage-markers-<id>.tsv` 与主样本同级原子落盘与 SHA-256 绑定 |
| `0x08` 拨杆硬拦截 | `MachineLeverRecipeResolver` 对 `adv-preset-*` 与 `doc.isAdvancedMode == true` 直接返回 `nil`，绝不向机内 EEPROM 写入高级曲线 |
| 无秤禁启与断秤急停 | 含任意 `weight` 切段的高级曲线在无秤/称重控制未就绪时直接阻止启动；运行中掉秤或心跳超时 `>1500ms`（过 `4000ms` 初始宽限）立即触发 `.scaleUnavailable` 急停 |

---

## 2. Swift 模块接口契约

### 2.1 `HoyiProtocol`（纯协议、Schema 4 与 Share v3）
- **`HotSwitchFramePolicy.swift`**：
  - `public enum HotSwitchStageMode: String, Equatable, Hashable, Sendable { case pressureConstant, pressureFollow, flow, bloom }`
  - `public enum HotSwitchFrameBuilder`：常量 `slot = 7`、`maxSafetyWaterMl = 500`、`pressureFirstDurationLock = 254`、`bloomBufferSeconds = 3`、`maxBloomWireSeconds = 127`。
  - `build(mode:targetTenths:temperatureC:remainingSafetyWaterMl:bloomSeconds:) throws -> StartParameters`：校验 `temperatureC in 75...105`、`remainingSafetyWaterMl in 1...500`、`waterTenths = remainingSafetyWaterMl * 10`。
    - `pressureConstant`/`pressureFollow`：`targetTenths in 10...120`，`pressureLogic = (mode == .pressureFollow)`，`variableFlowLogic = false`，`segmentCount = 2`，`slot = 7`，`firstSegmentFlowMode = false`，`preinfusionSeconds = 0`，`target1 = target2 = targetTenths`，`target3 = target4 = 0`，`firstFlowTenths = secondFlowTenths = waterTenths`，`firstDurationSeconds = 254`，`third/fourthFlowTenths = 0`。
    - `flow`：`targetTenths in 10...100`，`pressureLogic = false`，`variableFlowLogic = true`，`firstSegmentFlowMode = true`，其余同上（`firstDurationSeconds = 254`）。
    - `bloom`：`bloomSeconds in 1...120`，`wireBloom = min(max(bloomSeconds + 3, 1), 127)`，`pressureLogic = false`，`variableFlowLogic = false`，`firstSegmentFlowMode = false`，`preinfusionSeconds = wireBloom`，`target1 = 5`，`target2 = 10`，`firstFlowTenths = 10`，`firstDurationSeconds = 0`，`secondFlowTenths = waterTenths`。
  - `HotSwitchFramePolicy.permits(_ p: StartParameters) -> Bool`：要求 `p.slot == 7 && p.segmentCount >= 2 && (1...500).contains(p.maximumWaterMl) && CustomCurveStartPolicy.permits(p)`，并分三支校验 Bloom / Pressure / Flow 字段不变量。
- **`AdvancedCurveProfile.swift`**：
  - 常量：`maxStages = 20`、`presetIdPrefix = "adv-preset-"`、`maxStageNameLength = 40`、`firstDropMaxHundredthsGram = 200`、液重 `50...20000`（步进 10）、时间 `1...120`、水量 `50...3000`（步进 10）、安全超时 `5...180`、安全水量 `10...300`。
  - `StageAction`（`pressureConstant("pressure_constant", 0)` / `pressureFollow("pressure_follow", 1)` / `flow("flow", 2)` / `bloom("bloom", 3)`）与 `ExitConditionType`（`weight("weight", 0)` / `time("time", 1)` / `water("water", 2)`）。
  - `Stage(name:action:targetTenths:exitType:exitValue:safetyTimeoutSeconds:safetyWaterMl:)` 与 `AdvancedCurveProfile(stages:compensationHundredthsGram:)`：校验压 `10...120`、流 `10...100`、闷蒸 `targetTenths == 0 && exitType == .time`、所有 `weight` 切段严格递增、`compensation in -10000...10000`（步进 10 且严格小于末段目标液重）。
  - 自动安全护栏公式与上游 1:1：`effectiveSafetyTimeoutSeconds(at:)`、`effectiveSafetyWaterMl(at:)`、`totalSafetyWaterBudgetMl`（钳位 `30...500`）、`buildStageParameters(stageIndex:temperatureC:remainingSafetyWaterMl:)`（钳位 `15...500`）、`permitsHotSwitchParameters(temperatureC:parameters:)`、`legacySummaryStages()`（最多取 4 段，Bloom `target = 10`，非 `water` 取 `effectiveSafetyWaterMl * 10`）、`removeStageAt(_:selectedIndex:)`、`duplicateStageAt(_:)`、`withMonotonicWeights()`。
  - `static func isPresetId(_ id: String) -> Bool`：匹配 `\Aadv-preset-[a-z0-9]+(?:-[a-z0-9]+)*\z`。
- **`AdvancedCurveCatalog.swift`**：
  - 精确 4 条只读模板（`compensationHundredthsGram = 0`）：`adv-preset-classic-9to6`、`adv-preset-flow-adaptive`、`adv-preset-blooming`、`adv-preset-turbo`；提供 `localizedProfile(for:localeIsZh:)` 抽离全部 13 个阶段名，支持中英文无残留切换。
- **`AdvancedCurveMapper.swift`**：
  - `fromTraditional(_ document: CustomCurveDocument) throws -> AdvancedCurveProfile`：无损升级传统 1–4 段曲线（含首段时长、预浸泡闷蒸插段、末段液重、补偿向下按 10 对齐）。
  - `DowngradeReason`（`tooManyStages`、`mixedPressureFlow`、`weightStageCuts`、`midTimeStageCuts`、`unsupportedBloomPosition`、`safetyGuardOverrides`）、`assessDowngrade(_:)`、`toTraditionalDocument(from:)`（输出合法 Schema 3 `draft-*` 文档）。
- **`CurveShareCodec.swift` & `CustomCurveAdapters.swift`**：
  - `CustomCurveDocument` 新增 `public let advancedProfile: AdvancedCurveProfile?`；计算属性 `isAdvancedMode`（`advancedProfile != nil`）、`isBuiltInPreset`（`AdvancedCurveProfile.isPresetId(id)`）、`isEditable`（`controlMode != .flowRaw`，写入只读防线由 `!isBuiltInPreset && isValidDraftId` 负责）。
  - Schema 4 JSON 编码/解码（与 1–3 完全兼容）：当 `advancedProfile != nil` 时输出 `schema = 4`、`configuration` 必为 `nil`、`controlMode != .flowRaw`、`stages = legacySummaryStages()`、`totalWaterLimitMl = totalSafetyWaterBudgetMl`。
  - `CustomCurveFingerprint.of(_:)` 在 Schema 4 下追加 `|advanced-v4=<comp>` 及各段 `;<ACTION>,<targetTenths>,<EXIT>,<exitValue>,<timeout|-1>,<water|-1>`。
  - `CurveShareCodec` 升级 `maxSupportedVersion = 3`：新增 Share v3（`0x03`）大端位打包编码与解码（`CRC-16/CCITT-FALSE` 先于版本检查；有效 CRC 且 `version > 3` 抛 `.unsupportedVersion(found:maxSupported: 3)`；无 UUID 时用 MD5 UUIDv3 `openhoyi-share-v3:` 生成确定性 `draft-` ID；`MAX_PAYLOAD_CHARS = 2048` 严格适配二维码）；`encodeV1Body` 强制拒绝 `document.isAdvancedMode`。
  - `CurveSequenceDocument.validate()` 显式拒绝 `AdvancedCurveProfile.isPresetId(step.sourceCurveId)` 及 `step.curve.isAdvancedMode`。
  - `CustomCurveAdapter.profile(_:scaleConnected:slot:)` 对 Schema 4 文档按 Stage 0 构造初始热切 `StartParameters`（`slot == 7`，`remainingSafetyWaterMl = totalSafetyWaterBudgetMl`），用于安全门禁校验与展示投影；**实际执行防竞态契约见 §2.2**：高阶曲线启动底层 `ExtractionController.start` 时统一传 `targetHundredthsGram = 0` + `requirePreflightTareBaseline = profile.requiresScale`，确保由 `HotSwitchExecutionController` 独占全部 1–20 段切段与末段称重停泵裁决。

### 2.2 `HoyiSession` & `HoyiBluetooth`（热切会话、1–20 段编排与 Mock）
- **`GattTypes.swift`**：`CoffeeDeliveryKind` 在 `.start` 与 `.stop` 间插入 `.hotSwitch`。
- **`DeviceSession.swift`**：
  - 新增 `hotSwitchExtraction(parameters:expectedAddress:expectedGeneration:beforeDispatch:callback:)`：不要求新鲜 `0x40` 空闲帧；通过 `sameActiveSession()` 校核 `role == .coffee`、`state == .ready`、`!downlinkUnresponsive`、`generation == expectedGeneration`、不区分大小写 `address`、`sleepWrite == nil`、`stopAdmissionGeneration != generation`、无阻断告警 `0xBFFF`；核验 `HotSwitchFramePolicy.permits` 与 `CustomCurveFirmwarePolicy.permits`；以 `urgent = false`、`kind = .hotSwitch` 入队，`beforeDispatch` 重算门禁，绝不重试 `.unknown`。
- **`ExtractionController.swift`**：
  - `StopReason` 新增 `.stageComplete = "STAGE_COMPLETE"`。
  - `CoffeeSessionControl.StopOwner` 绑定 `generation: UInt64` 并暴露 `hotSwitch(_:beforeDispatch:done:)`。
  - `ExtractionController.start(..., requirePreflightTareBaseline: Bool = false, ...)`：当 `targetHundredthsGram > 0 || requirePreflightTareBaseline` 时启用起萃前去皮与 `displayTareBaseline`（即使末段为时间/水量切段，中间段液重切段仍具备可靠净重基线），不错误武装底层的 `.targetWeight` 停泵，掉秤仍触发 `.scaleUnavailable`。对应 `ExtractionScaleReadout.begin(..., requireBaseline: Bool = false)` 同步保活。
  - **高级曲线单一裁决防竞态契约**：`LiveRuntimeBridge` 启动任何 Schema 4 / `adv-preset-*` 高级曲线时，调用底层 `ExtractionController.start` MUST 固定传 `targetHundredthsGram = 0` 且 `requirePreflightTareBaseline = profile.requiresScale`，绝不武装单段 `ExtractionPolicy` 的 `TARGET_WEIGHT` 抢跑停泵；1–20 段全部切段（含末段液重 + 补偿 + 突跳过滤 + 2 帧防抖）由 `HotSwitchExecutionController` 统一裁决并通过 `ExtractionController.stopWithReason(.targetWeight / .stageComplete / .scaleUnavailable)` 停泵。
  - `ExtractionController.stopWithReason(_:)`、`hotSwitch(_:beforeDispatch:done:) -> Bool`（仅 `.running && coffee.ready && !hotSwitchInFlight` 允许；`.unknown` 立即清空展示基线并进 `.outcomeUnknown`）与 `machineFrame(_:)` 中跨热切重启的 `elapsedSeconds` 单调拼接（维护 7s 最小萃取门禁）。
- **`HotSwitchExecutionController.swift`**：
  - 独立实现 1–20 段状态机（与 `SequenceExecutionController` 并列）：
    - `onRunningStarted(nowMs:)`：将 `shotStartedAtMs`、`stageStartedAtMs`、`lastValidWeightTimestampMs`、`lastScaleHeartbeatMs` 锚定到真实进入 `.running` 时刻，防止慢去皮消耗第 0 段计时与 `4000ms` 蓝牙秤初始宽限。
    - `projectExtractionFrame(_:nowMs:)`：独立维护 `awaitingSecReset/activeSecOffset/pendingSecOffset` 与 `awaitingWaterReset/activeWaterOffset/pendingWaterOffset`（1500ms 重置窗口），彻底防止零水闷蒸帧提前清空时间偏移；清 `brewWait` 位 `0x20` 并保 `valveOpen` 位 `0x40`。
    - `observeBeverageWeight(_:atMs:)` & `observeScaleHeartbeat(atMs:)`：`dtMs <= 400 && abs(delta) > 150` 突跳过滤；`dtMs >= 50` 计算瞬时流速（`0...6.0 g/s`）及 `0.6/0.4` EMA 平滑。
    - `evaluate(nowMs:scaleReady:)`：掉秤/超时 `>1500ms`（过 `4000ms` 宽限）即时发 `.stop(.scaleUnavailable, .scaleDisconnected)`；`weight` 切段要求新鲜称重、最小时间门（中间段 `800ms` / 末段 `2000ms`）、250ms 前瞻（中间段 `+round(smoothedFlow * 0.25 * 100)` 钳位 `0...150` cg，末段 `+compensation`）且连续 2 帧命中；依次检查 `time` / `water` 主条件与 `safetyTimeout` / 非闷蒸 `safetyWater` 护栏；末段完成触发 `.targetWeight` 或 `.stageComplete`，否则计算 `remainingSafetyWaterMl = (totalSafetyWaterBudgetMl - lastStitchedWaterTenths / 10).clamped(15...500)` 发下一段热切。
    - `effectiveFinalTargetWeightHg` 支持单杯目标液重覆写（钳位 `max(prevWeight + 50, 50)...20000`，起萃后清零）与 `buildPersistedStageMarkers(points:)`。
- **`MockRuntime.swift`**：
  - 新增 `hotSwitch(now:params:)`：累加 `singleHotSwitchPriorWaterTenths`、重置单段计时与水量、保持 `singlePressureTenths` 与 `singleWeightHundredths` 不泄压；最大运行上限由 `45s` 升至 `120s`；应用 PR #386 修复：`isBloomHotSwitch` 兼容 `firstFlowTenths == 0 || firstFlowTenths == 10` 使闷蒸阶段正确停泵零流。
- **`LiveRuntimeBridge.swift`**：
  - 在 `@HoyiSessionActor` 上集成 `HotSwitchExecutionController`：强制执行无秤禁启门禁、喂入 10Hz 秤心跳与确认净液重、在 `LiveRuntimeSnapshot` 暴露只读 `hotSwitchStatus`（当前段号/总数/段名/热切次数/切段记录）而不混入 `machineWritePendingBusy`；严格保留现有 `PostStopDripObserver` 非阻塞余滴回写与 `Unknown` 恢复隔离。

### 2.3 `HoyiData`（存储、旁路、同步兼容与研磨度引擎）
- **`CustomCurveStore` / `CurveLibrary` / `PresetSlots` / `CurveUsageLedger` / `CurveSequenceStore`**：
  - `CustomCurveStore` 持久化 Schema 4 `draft-*`，拒绝落盘 `adv-preset-*`。
  - `CurveLibrary` 挂载 4 条 `AdvancedCurveCatalog` 预设，`CurveLibraryItem` 新增 `isBuiltInAdvancedPreset` 与 `isAdvancedCurve`；`PresetSlots` 精确路由规则：`bind(id:)` 对 `adv-preset-*` 保持裸 ID（同 `seq-preset-*`，不拼 `#<uuid>`），`isRecognizedCurveReference` 识别 `AdvancedCurveProfile.isPresetId`，`route(slot:stored:library:)` 先于 factory 分支命中 `adv-preset-*` 并查库校验 `canStart` 后返回 `.ready(curveId: id, wireSlot: 7, selectCurve: true)`；`CurveUsageLedger` 接受 `adv-preset-*`；`CurveSequenceStore` 拒绝保存/导入含高级曲线的编排。
- **`MachineLeverRecipeResolver.swift`**：
  - `resolve(curveId:library:)` 遇到 `AdvancedCurveProfile.isPresetId(curveId)` 或 `customDocument?.isAdvancedMode == true` 立即返回 `nil`。
- **`ShotHistoryStore.swift`**：
  - 新增 `ShotStageMarker(stageNumber:elapsedMs:summary:)`，原样持久化 `STAGE_COMPLETE` 停机原因与 `adv-preset-*` 曲线 ID。
  - 新增旁路文件 `stage-markers-<id>.tsv`（`MAX_FILE_BYTES = 512 KiB`，头 `# openhoyi-shot-stage-markers-v1` / `# source=app-shot-hotswitch-v1` / `# raw-sha256=<samples sha256>`，行 `stageNumber\telapsedMs\tcleanSummary(<=48)`，`4...43` 行）；覆写主样本前失效、删杯同删、孤立 >30 天清理。
- **`AppBackupSpec` / `AppBackupEngine` & iCloud Drive / LAN 全量同步兼容性**：
  - **ZIP 备份**：`AppBackupSpec.isAllowedShotSampleFileName` 新增白名单 `\Astage-markers-[A-Za-z0-9_-]{1,80}\.tsv\z`，与上游 Android 备份包双向互通。
  - **iCloud Drive & LAN 全量同步（零 `schemaVersion` 破坏性升级）**：
    - `SyncedShotShardDocument`（位于 `shots/<shotId>.json`，同时服务 iCloud Drive 与 LAN 全量同步镜像）新增向后兼容可选字段 `public let stageMarkersSidecarTSV: String?`（`decodeIfPresent` 默认 `nil`，老端可无损忽略，新端完整双向同步，无需改 `LanFullSyncPathValidator` 路径白名单与 `schemaVersion = 1`）。
    - `CloudDriveSyncEngine` 同步闭环：上传分片时读取本地 `stage-markers-<id>.tsv` 写入 `stageMarkersSidecarTSV`；下载落盘前 MUST 校验头行 `# openhoyi-shot-stage-markers-v1`、字节上限 `<= 512 KiB` 及 `rejectSymlinkIfPresent`；收到删除 tombstone 清理本地单杯文件时，同步移除 `stage-markers-<deletedId>.tsv` 防止孤立文件残留。
    - `CloudDriveSyncMerge.mergeCurves` 接受 Schema 1–4 且仅放行用户 `draft-*`（显式过滤 `!decoded.isBuiltInPreset`），防止内置预设污染跨端同步记录。
    - `TodayBeanMenuStore` 新增偏好键 `show_card_grind`（默认 `true`），落于既有同步白名单组 `today_bean_menu`，自动随 ZIP / iCloud Drive / LAN 全量同步传播。
- **`BeanGrindRecommendation.swift`**（零存储 Schema 变更）：
  - 精确移植 PR #385 算法：窗口 `14d` 最多 `8` 杯（`>=3` 生效）否则回退近 `6` 杯；`normalizeKey`（trim + 全角空格/空白折单空格 + 全角 ASCII `\uFF01...\uFF5E` 转半角 + lowercase ROOT，桶内保留最新原拼写与 `latestRating`）；权重 `0.82^index * ratingFactor(>=4: 1.35, 3/nil: 1.0, <=2: 0.25)`；差值 `<= 1e-9` 平票取更新（更小 `mostRecentIndex`）；意式/手冲方向隔离（**整合点：`adv-preset-*` 显式归 `.espresso`**）与定向空集安全回退全集；出处标签 `.frequent(Int)` / `.satisfied` / `.recent` / `.initialReference`；`latestNextAdjustment` 仅从含任一笔记字段的最新 1 条定向记录提取，最新已清空时返回 `nil` 不复活旧建议。

### 2.4 `HoyiData/DomainBridge`、`HoyiAI` 与 `HoyiNetwork/OpenMCP`（PR #386 P0 闭环）
- **`DomainReadOnlyQuery` & `AiCurveDetail`**：
  - `curves` 列表顺序：`custom + advancedPresets + factory`；`curveNames` 与 `presetSlots` 补查 `advancedPresets`（`origin/kind = "advanced_preset"`）。
  - Schema 4 只读投影输出 `isAdvanced: true`、`mode: "advanced"`、`stageCount = adv.stages.count`、嵌套 `recipe`（`valueKind: "recipe_settings_not_live_readings"`、`mode: "advanced"`、`schema: 4`、`controlMode: "mixed"|"flow"|"pressure"|"bloom"`、`requiresScale`、`weightCompensationGrams`、`totalSafetyWaterBudgetMl`、完整 1–20 段 `stages`，其中 `bloom` **严禁**输出 `targetBar` 或 `targetMlPerSecond`）。
  - `custom_curve_document` / MCP `get_curve_document`：`draft-*` 高级曲线附 `isAdvanced: true`；`adv-preset-*` 返回 `advancedPresetCurveDocument`（`origin: "advanced_preset"`, `readOnly: true`, `isAdvanced: true`, `sourceId`, `sourceFingerprint`, `copyTemplate` 去 `id` Schema 4 JSON, `dataOnly: true`）。为避免 20 段含中文段名的 Schema 4 JSON 触发 `unavailable` / `payloadTooLarge`，放宽 `DomainReadOnlyQuery.maxCurveDocumentBytes = 32_768` 及 `DomainCurveProposalValidator.maxCurvePayloadBytes = 32 * 1_024`、`maxArgumentBytes = 36 * 1_024`。
  - `DomainEditorDraftTokens`（`isCurveEntryAvailable`）与 `AiReadOnlyDataSource` 同步补齐 `adv-preset-*` 来源解析与校验辅助，防止 `copy_from_factory` 从内置高级模板复制时误抛 `.staleRevision`。
- **防降级写保护与全工具放行**：
  - `DomainCurveProposalValidator`（HOYI.AI 与 MCP `save_custom_curve` / `propose_custom_curve` 共用）：
    - `replace` 命中 `before?.isAdvancedMode == true && !after.isAdvancedMode` 直接拒绝并返回含 `"schema 4"` 提示的错误；
    - `after.isAdvancedMode` 走 `advanced.validate()` + 双秤态 `permitsHotSwitchParameters`（不再被旧 `CustomPressureStartPolicy` 误拒首段控流/闷蒸/跟随压）；
    - `copy_from_factory` 允许 `factory-v3-*` 或 `adv-preset-*`。
  - `DomainActionProposalValidator` / `OpenMcpToolRegistry`：`propose_curve_meta` 保留 `advancedProfile`；`propose_delete_curve_or_sequence` 显式拒绝 `adv-preset-*`；`propose_preset_slot` / `propose_bean_entry` / MCP `upsert_bean_batch` 放行 `adv-preset-*`；`propose_curve_sequence` 拒绝高级曲线；MCP 收件箱摘要为 `"<temp>°C · advanced · <N> stages"`。
  - `AiCurveCard` / `AiCurveCardCollector`：扩展 `source = "advanced-preset"` 与 `expectedOrigin = "advanced_preset"`，完整展示 1–20 段 Diff 与确认文案。
  - `AiPromptTemplates` & Tool Schemas：同步更新 Schema 4、1–20 段、`adv-preset-*` 与禁降级约束，且严格遵守语言跟随设置。

### 2.5 `HoyiPresentation`、`HoyiApp` 与 `website/curve/`
- **筛选与展示（`HoyiPresentation`）**：
  - `CurveCategoryFilter` 顺序：`all` → `advanced` → `sequence` → `dark` → `medium` → `light` → `super`；`customOnly` 排除 `isBuiltInAdvancedPreset`。
  - `ExtractionIslandPolicy`：插入 `p1AdvancedScaleDisconnected`（rank 3，`.crit`，不可关闭）与 `p2AdvancedScaleRequired`（rank 6，`.warn`），动态岛优先级表由 7 档扩展为 9 档，待机时仍严格 `0pt`。
  - `BrewFeedbackCompletion.allowed` 纳入 `.stageComplete`。
  - `ExtractionReference.alignMarkers(raw:markersMs:)` 对齐首条 `brewing == true`（退化 `brewing == nil`）并输出去重升序 `>= 0` 切段时间戳；`ShareWorkbenchModels` 实现 6+3 安全扩展 CSV（在固定 6 列后按存在性依次附加 `beverage_weight_g`、`stage`、`lever_opening_pct`）。
  - `HomeTopBannerLayout`：`todayMenuWidthPt` 由 `48` 调整为 `96`（`96 + 16 + 12 = 124pt` 保留区；`pageSide = 22` 额外 `102pt`，`pageSide = 12` 额外 `112pt`；手机竖屏与紧凑横屏返回 `0pt`）。
  - `TodayBeanMenuPresentation`：`CardGrindRowVisibility` 三态（`.visible` / `.invisiblePlaceholder` 仅宽屏横排且同屏任一卡有研磨推荐时齐底占位并隐藏无障碍 / `.gone`）。
- **UI 与栈深防护（`HoyiApp`）**：
  - 所有新建/改造视图（`AdvancedCurveEditorView`、`TodayBeanMenuSheetView`、`HomeView`、`ExtractionView`、`DualShotComparisonView`、`ShotShareWorkbenchView`、`BeansWorkbenchView`）严格遵守：
    - 每个静态分区边界包裹 `.hoyiTypeBoundary()`，共享容器不暴露深层泛型；
    - 数值步进一律复用 `HoyiNumericStepperRow`（`>= 48×48pt` 步进 + 键盘直输）；
    - 横滑图表继续复用 UIKit `HorizontalChartScrubOverlay`；
    - 4 阶段色、4 指标色、告警红、急停红严禁随品牌色板变化；
    - 首页无框「豆单 / Menu」按钮采用极简细线豆卡矢量图标、`30pt` 视觉高 + `>= 48×48pt` 触控热区、四套高对比前景、仅照片壁纸时叠半透圆角护底；宽屏右上悬浮、手机竖屏与短横屏停靠机器区右上角并设 `studioBadge` 右侧防挤内边距（`78pt` / `96pt`）；
    - `AddBeanBatchSheet` / `EditBeanMetadataSheet` 升级 `lastGrind` 标签为「起始参考研磨度 / Initial reference grind」（`<= 80` 字）。
    - `OneShotOverrideSheet` 对末段为 `WEIGHT` 的高级曲线支持单杯目标液重覆写，严格按 `max(previousWeightExitBefore(lastIndex) + 50, 50)...20000` cg 钳位并在起萃后清零，避免与前序液重切段冲突。
- **网页分享落地页（`website/curve/`）**：
  - `curve.js` 升级 `VERSION_V3 = 3`、`MAX_SUPPORTED_VERSION = 3`，完整解码 v3 大端流并校验 `CRC-16/CCITT-FALSE` 先于版本检查（有效 CRC v4 抛 `UNSUPPORTED_VERSION(4, 3)`）；SVG `renderAdvancedChart`（恒压实蓝 / 跟随压虚蓝 / 控流深灰 / 闷蒸虚底线 + 按段数自适应标号）与 `renderAdvancedRecipe`（3 KPI + 1–20 段芯片 + 保留现有中英双语切换与零 RUM）；安全水量预览按上游 `clamp(sum, 30, 800)` 展示（注：App 下发硬件帧始终按 `HotSwitchFramePolicy` 钳位 `1...500 mL`）。

---

## 3. 验证边界矩阵（Offline / Mock / Simulator vs 真机）

| 验证域 | 自动化手段 | 验收状态口径 |
|---|---|---|
| `HotSwitchFramePolicy` / Schema 4 / Share v3 / `AdvancedCurveMapper` | `swift test --filter HoyiProtocolTests` | 单测全覆盖 |
| `website/curve/curve.js` v1/v2/v3 跨端无损互解 | Swift 编码向量 + Node 实跑 `curve.js` | 离线跨端实测 |
| `DeviceSession.hotSwitchExtraction` / `HotSwitchExecutionController` / `MockDeviceRuntime` | `swift test --filter HoyiSessionTests` & `HoyiBluetoothTests` | 单测 + Mock 闭环 |
| 存储 / `stage-markers` / 备份 / iCloud+LAN 同步 / `BeanGrindRecommendation` | `swift test --filter HoyiDataTests` | 单测全覆盖 |
| HOYI.AI & Open MCP Schema 4 / `adv-preset-*` / 防降级 | `swift test --filter HoyiAITests` & `HoyiNetworkTests` | 单测全覆盖 |
| 筛选 / 动态岛 / 切段竖线 / 6+3 CSV / 横幅避让 / 豆单三态 | `swift test --filter HoyiPresentationTests` + 双模拟器分片 XCUITest (`--suite ...`) | 单测 + 模拟器 UI |
| Release `arm64` 栈深审计 & 开源安全审计 | `nm -U` + `swift demangle` (`DEMANGLE_BAILOUTS=0`, `MAX_DEMANGLED<12000`) & `python3 scripts/audit_public_safety.py` | 强门禁 0 违规 |
| 实体咖啡机固件 `1.1.3`–`1.1.6` 实机 `0x02` 热切不断泵、无泄压、物理断秤急停 | 物理真机实测（离线单测/Mock 不可替代） | **`待真机验收`** |

---

## 4. 并行编码波次与严格文件归属矩阵

每波次内各并行 Worker 拥有**严格互斥的文件集合**，严禁跨界编辑他人文件：

| 波次 | Worker 角色 | 依赖前置 | 独占新增/修改文件范围 |
|---|---|---|---|
| **Wave 2A** | `protocol-core` | OpenSpec 批准 | `Sources/HoyiProtocol/{HotSwitchFramePolicy,AdvancedCurveProfile,AdvancedCurveCatalog,AdvancedCurveMapper}.swift`、`Sources/HoyiProtocol/{CurveShareCodec,CustomCurveAdapters}.swift`、`Tests/HoyiProtocolTests/AdvancedCurvesProtocolAndShareV3Tests.swift` |
| **Wave 2B** | `web-share-v3` | OpenSpec 批准（与 2A 并行） | `website/curve/{curve.js,curve.css,index.html}`、`scripts/test_web_curve_v3.mjs` |
| **Wave 3A** | `session-engine` | Wave 2A | `Sources/HoyiSession/{HotSwitchExecutionController.swift,GattTypes.swift,DeviceSession.swift,ExtractionController.swift,MockRuntime.swift}`、`Sources/HoyiBluetooth/LiveRuntimeBridge.swift`、`Tests/HoyiSessionTests/HotSwitchSessionAndEngineTests.swift`、`Tests/HoyiBluetoothTests/LiveRuntimeHotSwitchTests.swift` |
| **Wave 3B** | `data-sync-grind` | Wave 2A（与 3A/3C 并行） | `Sources/HoyiData/{BeanGrindRecommendation.swift,MachineLeverRecipeResolver.swift,CustomCurveStore.swift,CurveLibrary.swift,CurveUsageLedger.swift,CurveSequenceStore.swift,ShotHistoryStore.swift,AppBackupSpec.swift,AppBackupEngine.swift,TodayBeanMenuStore.swift}`、`Sources/HoyiData/Sync/{CloudDriveSyncModels,CloudDriveSyncMerge,CloudDriveSyncEngine}.swift`、`Tests/HoyiDataTests/AdvancedCurvesStorageSyncAndGrindTests.swift` |
| **Wave 3C** | `presentation-policy` | Wave 2A（与 3A/3B 并行） | `Sources/HoyiPresentation/{CurveLibraryFilterPolicy.swift,TodayBeanMenuPresentation.swift,ExtractionIslandPolicy.swift,BrewFeedbackPolicy.swift,ComparisonProjection.swift,ShareWorkbenchModels.swift,RecoveryPresentationPolicy.swift,HoyiLocalization.swift}`、`Sources/HoyiPresentation/Chart/CurveStageSplinePlanner.swift`、`Tests/HoyiPresentationTests/V010AdvancedCurvesAndBeanMenuPresentationTests.swift` |
| **Wave 4A** | `ai-domain-bridge` | Wave 3B | `Sources/HoyiData/DomainBridge/{DomainProposalModels,DomainReadOnlyQuery,DomainCurveProposalValidator,DomainActionProposalValidator,DomainEditorDraftTokens}.swift`、`Sources/HoyiAI/Tools/{AiReadOnlyDataSource,AiCurveDetail,AiCurveCard,AiToolRegistry}.swift`、`Sources/HoyiAI/Agent/AiPromptTemplates.swift`、`Tests/HoyiAITests/AiAdvancedCurvesSyncTests.swift` |
| **Wave 4B** | `open-mcp-sync` | Wave 4A | `Sources/HoyiNetwork/OpenMCP/OpenMcpToolRegistry.swift`、`Tests/HoyiNetworkTests/OpenMcpAdvancedCurvesTests.swift` |
| **Wave 5A** | `app-shell-extraction` | Wave 3A/3B/3C + 4B | `Sources/HoyiApp/Shell/{AppShellStore+V010AdvancedCurves.swift,AppShellStore.swift,AppShellStore+M2.swift,AppShellStore+BrewOverrides.swift,AppShellStore+M5bAI.swift,AppShellStore+M5cLan.swift}`、`Sources/HoyiApp/Extraction/{ExtractionView,ExtractionDynamicIslandView,LiveExtractionCanvasChart}.swift`、`Sources/HoyiApp/History/{DualShotComparisonView,HistoryListAndDetailView,ShotShareWorkbenchView}.swift`、`Sources/HoyiApp/Media/PosterCardRenderer.swift` |
| **Wave 5B** | `app-curves-editor` | Wave 5A 接口稳定后并行 | `Sources/HoyiApp/Curves/{AdvancedCurveEditorView.swift,CustomCurveEditorView.swift,CurveStageSparklineView.swift,CurveSequenceEditorView.swift,CurveShareWorkbenchView.swift,CurveImportWorkbenchView.swift}`、`Sources/HoyiApp/Home/CurvesM1PickerView.swift`、`Sources/HoyiApp/AI/{AiCurveProposalCardView,AiActionProposalCardView,AiEditorHandoffSheets}.swift` |
| **Wave 5C** | `app-home-beans` | Wave 5A 接口稳定后并行 | `Sources/HoyiApp/Beans/{TodayBeanMenuSheetView.swift,BeansWorkbenchView.swift,BeanDetailBentoViews.swift,BeanEditorSheets.swift}`、`Sources/HoyiApp/Home/{HomeView.swift,OneShotOverrideSheet.swift}` |
| **Wave 6** | `verify-and-release` | Wave 5A/5B/5C | `xcodegen generate`、全量 `swift test`、Node v3 交叉测试、局部双模拟器 XCUITest、Release `arm64` 栈深审计、`audit_public_safety.py`、`README.md`/`README_EN.md` 同步 |

> **并行本地化防冲突规则**：Wave 3C 统一在 `HoyiLocalization.swift` 预置 v0.10.0 共享词条；Wave 5B 与 Wave 5C 并行开发时新增局部 UI 文案统一使用 `strings.bi(zh, en)`，严禁并发修改 `HoyiLocalization.swift` 或 `Localizable.xcstrings`。
