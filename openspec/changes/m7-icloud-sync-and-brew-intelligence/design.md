# Design: m7-icloud-sync-and-brew-intelligence

## 1. 总体架构与安全边界

M7 在保持单 Target（`TARGETED_DEVICE_FAMILY = "1,2"`，免费个人 Apple ID 自签、零 iCloud/CloudKit Entitlement、零第三方埋点）与既有硬件安全门禁（固件 `1.1.3`–`1.1.6`、告警掩码 `0xBFFF`、`OutboundWritePolicy`、持久化恢复屏障、Mock 沙盒物理隔离 `mock-sandbox/`）零降级的前提下，分四个垂直领域演进：

| 模块 | 能力域 | 核心新增代码位置 | 主要测试目标 |
|---|---|---|---|
| A | `icloud-drive-incremental-sync` | `HoyiData/Sync/`、`HoyiAI/Security/PortableAiSessionSync.swift`、`HoyiApp/Devices/CloudDriveSync*.swift` | `HoyiDataTests`、`HoyiAITests` |
| B | `adaptive-bbw-and-oneshot-override` | `HoyiSession/OneShotBrewOverride.swift`、`HoyiSession/PredictiveStopPolicy.swift`、`HoyiData/AdaptiveStopLagStore.swift`、`HoyiApp/Home/OneShotOverrideSheet.swift` | `HoyiSessionTests`、`HoyiDataTests` |
| C | `ghost-shot-and-physics-diagnostics` | `HoyiData/ShotPhysicsDiagnostics.swift`、`HoyiPresentation/Chart/GhostShotProjection.swift`、`HoyiPresentation/Chart/ShotPhysicsSummaryCard.swift` | `HoyiDataTests`、`HoyiPresentationTests`、`HoyiAITests` |
| D | `community-interop-and-care-guidance` | `HoyiNetwork/Visualizer/`、`HoyiProtocol/ExternalCurveImporter.swift`、`HoyiData/MaintenanceScheduleStore.swift`、`HoyiPresentation/BoilerStabilityTracker.swift`、`HoyiApp/Devices/MaintenanceWizardSheet.swift`、`HoyiApp/Extraction/PostShotQuickReviewBar.swift` | `HoyiProtocolTests`、`HoyiDataTests`、`HoyiNetworkTests`、`HoyiPresentationTests` |

## 2. 模块 A：方案 A 零 Entitlement iCloud Drive 自动增量同步

### 2.1 目录授权与文件协调
- 复用 `BackupFolderCoordinator` 成熟的 `.folder` `UIDocumentPickerViewController(asCopy: false)` 与 Security-Scoped Bookmark（`minimalBookmark`）；bookmark 数据仅保存在本机，永不进入同步目录或跨设备备份。
- 每次读写前执行 `lstat` 拒收符号链接（`S_IFLNK`）与路径穿越（`..`、绝对路径、控制字符），并通过 `NSFileCoordinator` 执行原子读写。
- 读取目录或文件若遇到 `.icloud` 占位符，调用 `FileManager.startDownloadingUbiquitousItem(at:)` 并设置有限等待超时，超时则优雅降级记录摘要状态而不阻塞 UI 或破坏本地数据。

### 2.2 无冲突目录布局（`schemaVersion = 1`，明文可读 JSON）
```text
<AuthorizedFolder>/
├── devices/
│   └── <deviceId>/
│       ├── curves.json
│       ├── sequences.json
│       ├── journal.json
│       ├── shot_reviews.json
│       ├── prefs.json
│       ├── beans.json
│       └── ai_sessions.json
├── shots/
│   ├── <shotId>.json
│   └── <shotId>.tsv (+ 可选 sidecar)
└── assets/
    └── bg-<sha256>.jpg
```
- **防冲突原则**：每台设备只写入自己的 `devices/<deviceId>/` 子目录，彻底规避多端同写单文件导致的 iCloud Drive 冲突副本；读取时扫描并确定性聚合全部 `devices/*/` 目录。
- **单杯分片**：`shots/<shotId>.*` 写入后不可变，跨端按 `shotId` 并集 + `SyncTombstone` 软删合并。
- **确定性合并**：
  - 曲线、序列、冲煮日志、AI 自动点评：按对象 ID + `updatedAtMs` LWW + `SyncTombstone` 合并。
  - 豆仓库存：按账本事件/扣减流水 ID 去重并集 + 余额 `>= 0g` 保底，确保 iPad 与 iPhone 各自出杯扣豆互不覆盖。
  - 偏好设置：覆盖 `AppBackupSpec.allPreferences` 全部跨设备偏好组（`PreferenceGroup`，不含 `"devices"`），其中外观/壁纸组受 `syncAppearanceAndWallpaper` 开关控制；自定义壁纸按内容哈希 `assets/bg-<sha256>.jpg` 去重。

### 2.3 AI 会话跨密钥安全可移植同步
- 导出端通过本地 `AiSessionStore` 解密可读会话后，转换为可移植结构化载荷（保留纯文本消息、工具调用摘要与结构化曲线/序列提案），**彻底剥离所有截图/图片二进制与 PDF 原文件**，仅保留轻量占位描述。
- 同步非敏感 `provider_profiles_v1.json`（模型、BaseURL、思考档位），绝不包含任何 API Key 或 `credentialEpoch`。
- 导入端合并后使用本机 `AiKeyStore.loadOrCreateMasterKey` 与本机 `credentialEpoch` 重新 AES-256-GCM 加密写回本地 `AiSessionStore`，维持 fail-closed 密文保护语义。

### 2.4 严格排除项与触发时机
- **严禁进入同步目录**：BLE 咖啡机密码、所有 AI API Keys、`credentialEpoch`、BeanShelf HMAC 密钥、Open MCP Token/客户端密钥、Visualizer Basic Auth 凭证、本机 `"devices"` BLE UUID 映射、`mock-sandbox/` 与本机 bookmark 数据。
- **触发与暂停**：在应用启动、返回前台、萃取结算后及本地写盘去抖 `4s` 时自动同步；当 `isShotActiveOrUnsettled == true` 或处于 `.mock` 沙盒模式时严格暂停一切同步写盘与自动同步触发。

## 3. 模块 B：首页原地微调、粉液比算重与自适应预测停机

### 3.1 一次性临时覆盖（`OneShotBrewOverride`）
- 覆盖模型包含：`temperatureC`（`75...105°C`）、`yieldMode`（`.weightGrams` / `.ratio(doseGrams, ratio)` / `.disabledManualStop`）。选择粉液比模式时联动 `DefaultBeanResolver` 当前默认豆粉重，自动计算目标百分克（`round(dose * ratio * 100)`）。
- 纯函数 `apply(to: StartParameters, ...)` 同时支持工厂曲线（`factory-v3-*`）与自定义曲线（`draft-*`），绝不改写原始文档；若用户提高目标液重导致原 `maximumWaterMl`（扣除估算粉吸水约 `2 × dose` 后）可能提前撞停，在 `CustomCurveStartPolicy` / `CustomPressureStartPolicy` 合法范围内安全放宽本次 `maximumWaterMl` 并同步调整末段水量配额，同时返回清晰提示文案。
- 衔接 `1.1.4` 固件 Studio 预热 `0x11` 上限 `96°C`（`ThermalCommandGovernor.maxPreheatC`），超过时沿用既有预热限制并明确提示。
- `OneShotOverrideSheet` 底部明确区分「仅本次生效」与「同步写回模板」（后者仅对用户自定义曲线显示），顶部固定说明「仅对 App 启动生效，左拨杆手动萃取不受影响」；萃取结算后自动清除一次性覆盖。

### 3.2 自适应预测到重停机（`PredictiveStopPolicy` + `AdaptiveStopLagStore`）
- `VolumetricRateCalculator` 维护 `1.5–2.0s` 滑动时间窗，对 `(timestampMs, netWeightHundredthsGram)` 做最小二乘线性回归计算流速斜率，负斜率钳位为 `0`，**去皮确认瞬间强制清空窗口**以消除去皮前瞬态残影。
- `ExtractionPolicy` 保留向后兼容的静态补偿，并支持启用预测模式：`predictedAddedHundredthsGram = clamp(rate * effectiveLagMs, 0, 600)`（硬上限 `6.0g` 防秤盘抖动误停）。
- **不可降级的硬件安全边界**：
  - 保留 `minimumBrewMs = 7_000ms` 最小萃取保护与 `maxSampleAgeMs = 1_500ms` 断秤自动停机（`scaleUnavailable`）。
  - 预测停机与静态 BBW 仅对 App 发起萃取及右拨杆自动萃取（`slot 9`）生效；左拨杆手动（`slot 6/7`）严守 `observeOnly`，绝不发送 `0x02` 停机帧。
- **非阻塞只读 `3.5s` 余滴自学习**：停泵确认后在独立只读观测器内持续观察 `3.5s` 净液重，**严格与 `isShotActiveOrUnsettled` 及 `machineWritePendingBusy` 解耦**（不阻塞待机屏、预热或下一次控制）。稳定终重与 `overshoot` 经异常拒收（拿杯负跳变或离群极大值）后按 `curveId` 分桶移动平均更新 `lagMs`（硬钳位 `[150, 2500]ms`）并落盘当前 `StorageSandbox`。

## 4. 模块 C：实时 Ghost 参考曲线与粉饼物理诊断

### 4.1 实时 Ghost 参考曲线（`GhostShotProjection`）
- 按 `elapsedSeconds` 将历史参考杯投影为半透明虚线参考轨道（压力 / 流速 / 净液重），在 `LiveExtractionCanvasChart` 底层渲染；严格按 `beverageSegmentId` 断段、禁止跨段插值。
- 支持从历史单杯手动钉选参考杯，或自动匹配「当前默认豆 + 当前活动曲线最近一条好评（`rating == 5`）」记录；纯展示开关零 BLE 交互，保持 60fps 渲染。

### 4.2 纯软件粉饼物理诊断（`ShotPhysicsDiagnostics`）
- 只读消费单杯 `ShotPoint` 序列（不改动原始 TSV），先做滑动居中低通 / Savitzky-Golay 平滑以抑制 HOYI `0x80` 传感器 `0.1 bar` / `0.1 mL/s` 量化阶梯噪声。
- 仅在有效主萃取区（`P >= 1.5 bar && Q_in >= 0.3 mL/s`）计算并做防除零安全钳位：
  - 粉饼阻力 `puckResistanceBarPerMlS`（`P / Q_in`）
  - 导流度 `conductanceMlSPerBar`（`Q_in / P`）
  - 导流度变化率 `conductanceDerivative`（`dC/dt`）及正向通道尖峰计数 `transientChannelSpikeCount`、最大尖峰时刻 `peakChannelSpikeSeconds`
- 摘要结构 `ShotPhysicsSummary` 严格区分有无秤口径：
  - `firstDripSeconds: Double?`（仅连秤且存在净液重时，首次连续稳定 `>= 0.5g` 的时刻；无秤必为 `nil`）
  - `machinePlusPuckRetentionMl: Double?`（`max(V_in) - finalNetBeverageG`，明确标注为机内管路 + 粉饼总滞留趋势；无秤必为 `nil`）
  - `meanPuckResistance: Double?`、`resistanceSlopePerSec: Double?`、`steadyStateTempMeanC: Double?`、`steadyStateTempDriftC: Double?`
  - `estimatedStageTransitions: [EstimatedStageTransition]`（依据 `totalWaterTenthsMl` 与曲线各段水量门槛反推估算段切时刻与各段均压/均流/均温，明确标明估算口径）

### 4.3 1:1 序列化接入复盘、HOYI.AI 与 Open MCP
- 单杯详情页增加可折叠「物理诊断」开关与 `ShotPhysicsSummaryCard`，复用 UIKit `HorizontalChartScrubOverlay` 保持纵滑不冲突，无秤指标诚实显示 `—`。
- `DomainReadOnlyQuery` 统一序列化 `physicsDiagnostics` 键块；`AiPromptTemplates`（中英双语）逐键 1:1 引用相同字段名并附 `0.1` 量化与滞留口径提示；`OpenMcpToolRegistry` 共用 `DomainReadOnlyQuery` 单一数据源自动透出。

## 5. 模块 D：社区生态互通、设备保养与冲煮微体验

### 5.1 Visualizer.coffee 直传与 Shot JSON 导出
- `VisualizerUploadClient` 将 `0x80` 10Hz 遥测、净液重、曲线元数据、豆种/研磨度与 1/3/5 评分（映射为 `espresso_enjoyment`）序列化为标准 Visualizer Shot JSON，支持本地 `.json` 导出与 `https://visualizer.coffee/api/shots/upload` Basic Auth 直传并展示分享链接。
- Visualizer 凭证仅存入 `CredentialVault`（`.live` 走 `KeychainCredentialVault` 且 `kSecAttrSynchronizable = false`，`.mock` 走 `InMemoryCredentialVault`）并列入 `AppBackupSpec.excludedArtifacts`，严禁入备份 ZIP、iCloud 同步目录或日志；`.mock` 模式下模拟成功且零真实外网请求。

### 5.2 多格式社区曲线近似导入（`ExternalCurveImporter`）
- 自动识别并解析 Decent Espresso `.tcl`/JSON、GaggiMate JSON 与 Meticulous JSON，映射到符合 HOYI `0x02` 20B 协议边界的 `CustomCurveDocument`（压缩拟合至 `<= 4` 段、单次单温、水量推进、合法压/流组合与范围钳位）。
- 强制返回结构化 `ExternalCurveImportResult` 含 `lossyWarnings: [String]`，逐条列明段数压缩、变温均值化及条件跳步/限幅/自适应锁值退化情况；UI 必须先展示警告清单并经用户显式确认后才允许写入 `CustomCurveStore`。

### 5.3 保养周期、半自动安全向导、秤低电、锅炉温稳与 3 秒快评
- `MaintenanceScheduleStore` 持久化日常清水反冲、药粉深洗、除垢、换滤芯四类保养项的上次完成时间、基准 `cupCount`、基准水量及双维度周期阈值（天数 + 杯数/水量），计算到期态并支持一键打卡。
- `MaintenanceWizardSheet` 提供分步半自动引导：除垢前强制检查 `CoffeeSettings.steamHeating` 与实时 `IdleTelemetry.steamTemperatureHundredthsC`，高于安全冷却阈值时阻断推进并引导关闭蒸汽降温；每步诚实标注需人工操作物理阀/盲碗的动作并内置倒计时，绝不绕过 `OutboundWritePolicy` 或伪造蒸汽/热水阀控制。
- `BoilerStabilityTracker` 纯函数 `20s` 滑动窗评估 `0x40` 冲煮锅炉温度是否连续维持在目标 `±0.5°C` 内，UI 明确标注为 **「锅炉温稳」**。
- 复用已有 `latestScaleBatteryPercent`（`ScaleObservation.batteryPercent`），`<= 20%` 时显示低电提醒，`nil` 时静默隐藏。
- `PostShotQuickReviewBar` 在 `ExtractionView` 萃取结算态底部呈现轻量非阻塞快评条（1/3/5 星快评、`±0.5` 研磨度微调、快捷风味标签，直写 `BrewJournalStore`），支持一键折叠且绝不遮挡急停按钮或 Home Indicator 安全区。

## 6. Universal 响应布局、栈深度与验证边界

- **布局与防闪退红线**：全量新增视图在 iPad 横屏 Rail（`width >= 600pt`）与 iPhone 18 Pro Max 竖/横屏（`440×956pt` / `956×440pt`）均保持可用；点击热区实测 `>= 48×48pt`；数字/ID/端口使用 `Text(verbatim:)`；`440pt` 横屏禁止 `LazyVGrid`；复杂视图边界均加 `.hoyiTypeBoundary()` 并过 Release `arm64` 栈深度审计（`DEMANGLE_BAILOUTS == 0 && MAX_DEMANGLED < 12,000`）。
- **验证边界矩阵**：
  - **单测已验（`swift test`）**：合并算法、墓碑与豆仓防重扣、AI 跨密钥脱敏重加密、最小二乘预测与去皮清窗、`6.0g` 钳位、左拨杆保护、物理诊断平滑/除零/无秤 `nil`、AI/MCP 字段 1:1 断言、三格式外部曲线导入与有损警告、保养与高温拦截、20s 温稳窗、Visualizer Mock 零外网。
  - **Mock / 双模拟器 UI 已验（XCUITest）**：设置同步面板、首页原地微调、Ghost 叠加与物理诊断卡、保养向导与冲后快评条在 iPad Pro 11" 与 iPhone 18 Pro Max 的交互与安全区布局。
  - **待真机验收**：真实 iPad/iPhone 间 iCloud Drive 文件协调与 `.icloud` 下载体验、真实 HOYI 固件 `1.1.3`–`1.1.6` 控机下自适应停机余滴滞后收敛、真实蓝牙秤低电量上报与真实 Visualizer.coffee 外网上传。
