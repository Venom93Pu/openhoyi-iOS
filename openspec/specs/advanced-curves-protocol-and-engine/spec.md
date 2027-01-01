# advanced-curves-protocol-and-engine Specification

## Purpose
定义液重优先 1–20 段高级曲线的协议模型（Schema 4、`adv-preset-*`、Share v3、`HotSwitchFrameBuilder` / `HotSwitchFramePolicy`）与运行时热切执行引擎（`HotSwitchExecutionController`、9 档动态岛无秤/断秤护栏、拨杆保护及离线 Mock 仿真）规范。

## Requirements

### Requirement: Hot-Switch Frame Builder and Protocol Policy
`HoyiProtocol` 中的 `HotSwitchFrameBuilder` 与 `HotSwitchFramePolicy` MUST 构造并校验槽位 7 的 20 字节 `0x02` 热切帧（覆盖 `pressureConstant`、`pressureFollow`、`flow`、`bloom`）。压力与控流帧 SHALL 设 `segmentCount = 2`、`target1 == target2`、`firstDurationSeconds = 254` 且 `remainingSafetyWaterMl` 位于 `1...500`；闷蒸帧 SHALL 设 `preinfusionSeconds = clamp(bloomSeconds + 3, 1, 127)`、`target1 = 5`、`target2 = 10`、`firstFlowTenths = 10` 且 `firstDurationSeconds = 0`。

#### Scenario: Pressure constant and bloom frames pass policy while mutated frames reject
- **WHEN** `HotSwitchFrameBuilder.build` 生成 `pressureConstant(90, 93, 80)` 与 `bloom(0, 94, 50, bloomSeconds: 18)`
- **THEN** 两帧均通过 `HotSwitchFramePolicy.permits`，闷蒸帧输出 `preinfusionSeconds = 21` 与 `firstFlowTenths = 10`，且将恒压帧篡改为 `firstDurationSeconds = 30`、`segmentCount = 1`、`target2 = 60`、`slot = 1` 或 `maximumWaterMl = 501` 时 MUST 被拒绝。

### Requirement: Advanced Curve Schema 4, Built-In Presets, and Bidirectional Mapping
`AdvancedCurveProfile` SHALL 支持 `1...20` 段液重优先配方、严格递增 `weight` 切段（`50...20000` cg 步进 10）、`time`（`1...120` s）、`water`（`50...3000` dml 步进 10）、自动安全护栏（`totalSafetyWaterBudgetMl` 位于 `30...500`）及 4 条双语只读 `adv-preset-*` 预设。`CustomCurveDocument` MUST 兼容 Schema 1–4 编解码，`AdvancedCurveMapper` SHALL 支持无损升级与带 `DowngradeReason` 告警的降级。

#### Scenario: Schema 4 round-trips cleanly and downgrade reports lossy reasons
- **WHEN** 一条 6 段压流闷蒸混搭 Schema 4 `CustomCurveDocument` 完成编码、解码、指纹计算与 `AdvancedCurveMapper.assessDowngrade` 评估
- **THEN** Schema 4 JSON 完整保留全部阶段且 `configuration == nil`，`CustomCurveFingerprint` 追加 `|advanced-v4=` 后缀，降级评估报告 `.tooManyStages` 与 `.mixedPressureFlow` 并生成合法 Schema 3 `draft-` 文档。

### Requirement: Share v3 Binary Codec and Sequence Exclusion
`CurveShareCodec` MUST 支持 Share v3（`0x03`、`maxSupportedVersion = 3`、`MAX_PAYLOAD_CHARS = 2048`），采用大端位打包、可选 16 字节 UUID（缺省按 `openhoyi-share-v3:` 生成确定性 MD5 UUIDv3）、可选分类索引（`0...3`），并 MUST 先校验 `CRC-16/CCITT-FALSE` 再判版本。`CurveSequenceDocument.validate()` 与 `encodeV1Body` MUST 拒绝所有高级曲线及 `adv-preset-*`。

#### Scenario: Share v3 round-trips and rejects future version or advanced curve in sequence
- **WHEN** `CurveShareCodec` 编码含负重量补偿与安全覆写的 Schema 4 曲线、解码合法 CRC 的 `0x04` 载荷，并校验引用 `adv-preset-*` 的 `CurveSequenceDocument`
- **THEN** v3 载荷在 2048 字符二维码预算内无损还原，合法 CRC v4 载荷抛出 `.unsupportedVersion(found: 4, maxSupported: 3)`，序列校验直接失败。

### Requirement: Session Hot-Switch Delivery and Hardware Safety Gates
`DeviceSession.hotSwitchExtraction` SHALL 无需新鲜 `0x40` 帧即可发送 `CoffeeDeliveryKind.hotSwitch`，并 MUST 保持 `1.1.3`–`1.1.6` 固件门禁、`0xBFFF` 阻断告警、`expectedAddress`/`expectedGeneration` 绑定与 `.unknown` 零重试。`ExtractionController` MUST 支持 `StopReason.stageComplete`、跨热切 `elapsedSeconds` 拼接及 `.unknown` 转 `.outcomeUnknown`；高级曲线调用 `start` MUST 传 `targetHundredthsGram = 0` + `requirePreflightTareBaseline = profile.requiresScale`，防止单段 `ExtractionPolicy` 抢跑停泵。

#### Scenario: Hot-switch verifies session and alarm gates and never retries Unknown
- **WHEN** 固件 `1.1.4` 处于 `.running` 时调用 `ExtractionController.hotSwitch`，随后某次热切返回 `.unknown` 或遇到 `0xBFFF` 阻断告警
- **THEN** 合法热切递增 `hotSwitchCount` 并拼接 `elapsedSeconds`，收到 `.unknown` 立即清空展示去皮基线并进入 `.outcomeUnknown` 且零重试，阻断告警在 GATT 出队前即被拦截。

### Requirement: 1–20 Stage Hot-Switch Execution Engine, Scale Safety, and Mock Parity
`HotSwitchExecutionController` MUST 将计时与 4000 ms 蓝牙秤宽限锚定至 `.running` 入口、独立拼接 `0x80` 秒数与水量（防止零水闷蒸漂移）、过滤 `> 1.50 g / 400 ms` 突跳、`weight` 切段采用 250 ms 前瞻（`0...1.50 g`）与连续 2 帧命中，无秤时 MUST 阻断需秤高级曲线启动，运行中掉秤或心跳超时 `> 1500 ms` 立即触发 `.scaleUnavailable` 急停。`MockDeviceRuntime` SHALL 支持 `hotSwitch`（120 s 上限、`firstFlowTenths == 0 || 10` 闷蒸修复）；实机 `0x02` 热切须标为 `待真机验收`。

#### Scenario: Scale disconnect aborts running advanced shot and Mock bloom stops flow
- **WHEN** 需秤高级曲线在过 4000 ms 初始宽限后失去蓝牙秤就绪态，且 `MockDeviceRuntime.hotSwitch` 收到 `firstFlowTenths = 10` 的 `bloom` 帧
- **THEN** `HotSwitchExecutionController` 立即输出 `.stop(.scaleUnavailable, .scaleDisconnected)` 禁止盲跑，`MockDeviceRuntime` 进入闷蒸停泵阶段且 `flowTenthsMlPerSecond == 0`。

### Requirement: Hard Block on 0x08 Lever EEPROM Writes for Advanced Curves
`MachineLeverRecipeResolver` 与所有机内拨杆配方写入入口 MUST 在目标曲线 ID 匹配 `adv-preset-*` 或对应 `CustomCurveDocument.isAdvancedMode == true` 时直接返回 `nil` 并阻断 `0x08` EEPROM 写入。

#### Scenario: Advanced curve cannot be written to machine 0x08 lever EEPROM
- **WHEN** 以 `adv-preset-classic-9to6` 或用户 Schema 4 `draft-*` 高级曲线调用 `MachineLeverRecipeResolver.resolve`
- **THEN** 返回 `nil` 且零 `0x08` GATT 帧被编码或入队。
