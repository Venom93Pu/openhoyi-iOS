# Proposal: M1 咖啡台核心中控（Universal iPad + iPhone）

## Why
建立独立私有的纯 Swift 6 / SwiftUI 仓库（不向外部上游 `boolean93/openhoyi` 推送），在个人自签单 Target 约束下交付 OpenHOYI M1 核心冲煮能力，兼顾 iPad 横屏常亮桌面中控与 iPhone（含 iPhone 18 Pro Max）随身竖/横屏体验，并确保与上游咖啡机、12 款蓝牙电子秤协议及硬件安全门禁逐字节/逐场景一致。

## What Changes
- **M1-A（纯 SwiftPM 硬件与数据内核，本机 `swift test` 直接可验）**：
  - 独立仓脚手架、只读上游资产同步脚本（3,519 条中英双语文案、100 条原厂曲线、14 音频、字体与黄金向量）。
  - `HoyiProtocol`：HOYI 咖啡机编解码、`1.1.3..1.1.6` 固件白名单、`0xBFFF` 告警策略、`OutboundWritePolicy`、`CurveShareCodec`、12 款实时秤 + 3 款离线解码器与 `ScaleReadingPolicy`。
  - `HoyiSession`：`DeviceIdentity`（UUID + 旧版 MAC 只读兼容）、单在途 `GattQueue`、`DeviceSession`、`F_FULLFSYNC` 两阶段持久化屏障、萃取/预热/被动/右拨杆/下行自愈/写追踪状态机、`ThermalCommandGovernor`（固件 PI + 卡尔曼观测器）、`SequenceExecutionController` 与物理隔离 `MockDeviceRuntime`。
  - `HoyiDiagnostics`（有界 JSONL/gzip 轮转、6 规则脱敏、诊断 ZIP）与 `HoyiData` M1 基础存储（`live/` 与 `mock-sandbox/` 隔离、原厂曲线、基础历史 TSV、类型化偏好、Keychain）。
  - `HoyiPresentation`：纯 Swift 响应式布局断点（覆盖 iPad 横竖屏/分屏与 iPhone 18 Pro Max `440×956pt` / `956×440pt`）、不可变语义色板、独立三档字号、跨页预热 `0pt` 状态与 7 级灵动岛优先级模型。
- **M1-B（CoreBluetooth 驱动与 Universal SwiftUI 应用，需 Xcode 编包自签）**：
  - `HoyiBluetooth`：`CoreBluetoothGattDriver` 与单槽位 `CentralManagerCoordinator`。
  - `HoyiApp`：单 Target Universal 工程配置（`TARGETED_DEVICE_FAMILY=1,2`、`LocalSigning.xcconfig` 隔离、`Info.plist` 权限），自适应主壳层与首页、实时四指标 `Canvas` 曲线 + 灵动岛、基础历史、设备连接与机器设置页面。

## Out of Scope（Non-Goals）
- 不向 `boolean93/openhoyi` 推送；不接腾讯云 RUM；不做应用内 APK 自更新；不建 App Extension。
- M2（自定义曲线与序列编辑、豆仓账本与今日豆单、海报工作台与 CSV、壁纸与语音反馈、双向与沙盒外自动备份）与 M3（Supvan BLE 纯 C LZMA1 打印、AirPrint 小票、DeviceHub、HOYI.AI、BeanShelf/Open MCP）在独立后续 OpenSpec 变更中交付。

## Impact
- 新增独立仓库 `openhoyi-iOS`（`as-built` 记录已完成并验收的 Task 1–2，驱动后续 Task 3–10 实施与验收）。
