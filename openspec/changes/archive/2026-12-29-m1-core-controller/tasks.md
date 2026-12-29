# Tasks: M1 咖啡台核心中控（Universal iPad + iPhone）

## M1-A: 纯 SwiftPM 硬件内核与验证（本机 `swift test` 直接可跑）

- [x] **Task 1 (as-built):** 初始化独立私有仓 `openhoyi-iOS`、配置 `Package.swift` 六大 SwiftPM 目标与 `scripts/sync_upstream_assets.py`，同步 3,519 条双语文案、100 条原厂曲线、14 音频、字体与黄金向量（commits `e3ee418..f6d9bbd`，已评审通过）。
- [x] **Task 2 (as-built):** 实现 `HoyiProtocol` 咖啡机编解码、`1.1.3..1.1.6` 固件白名单、`0xBFFF` 告警表、`OutboundWritePolicy`、`CurveShareCodec` 与黄金向量 0 字节差异对拍（commits `463f02e..23617df`，9/9 测试通过，已评审通过）。
- [x] **Task 3:** 实现 `HoyiProtocol` 全部 12 类实时蓝牙秤 + 3 类离线解码器、`ScaleAdvertisementClassifier` 与 `ScaleReadingPolicy`（commits `d71d7b2..b5b10a0`，16/16 测试通过，已评审通过）。
- [x] **Task 4:** 实现 `HoyiSession` `DeviceIdentity`（UUID + 旧 MAC 只读）、`GattQueue`、`GuardedGattDriver`、`DeviceSession` 与 `F_FULLFSYNC` 两阶段持久化屏障及 `Ownership` 令牌（commits `7dfe07a..38e6671`，24/24 测试通过，已评审通过）。
- [x] **Task 5:** 实现 `HoyiSession` 萃取、预热、被动/右拨杆、下行自愈、四类写追踪器与 `shots.tsv` 回放安全门禁测试（commits `4963d79..f10674e`，36/36 全量测试通过，已评审通过）。
- [x] **Task 6:** 实现 `HoyiSession` `ThermalCommandGovernor`（固件 PI + 0.2s RK2 卡尔曼观测器）、`SequenceExecutionController` 与物理隔离 `MockDeviceRuntime` / `MockExtractionScenario`（commits `dc0ba0f..bf4af02`，42/42 全量测试通过，已评审通过）。
- [x] **Task 7:** 实现 `HoyiDiagnostics`（JSONL/gzip 流式 ZIP/6 规则脱敏）与 `HoyiData` M1 基础存储（`live/` 与 `mock-sandbox/` 隔离、100 条原厂曲线、基础历史 TSV、类型化偏好、Keychain）（commits `9633bf1..a229d2e`，61/61 全量 M1-A 测试通过，已评审通过）。

## M1-B: CoreBluetooth 与 Universal SwiftUI 应用（iPad + iPhone 18 Pro Max）

- [x] **Task 8:** 实现 `HoyiBluetooth`（`CoreBluetoothGattDriver`、`CentralManagerCoordinator`）及单 Target Universal 工程配置（`project.yml` `TARGETED_DEVICE_FAMILY: "1,2"`、`Config/Info.plist` 权限与方向、`Config/App.xcconfig` + `LocalSigning.xcconfig.example`）（commits `79513ed..7e8fc4a`，77/77 全量测试通过、`plutil -lint` OK；Xcode 27.3 + `xcodegen` 实测已验，修复 `HoyiData` `.process("Resources")` 浅层包签名与 `project.yml` `info` 覆写问题）。
- [x] **Task 9:** 实现 `HoyiPresentation` 布局/主题/字号/预热策略（含 iPhone 18 Pro Max `440×956pt` / `956×440pt` 断点单测）与 `HoyiApp` 自适应主壳层、安全区避让、应用内双语与 Mock 沙盒切换（commits `14d7354..48f43ee`；Xcode 27.3 双端模拟器实测已验，修复保活 `ZStack` 切 Tab 键盘残留与 iPhone 横屏键盘双栏卸载问题）。
- [x] **Task 10:** 实现 `HoyiPresentation` 7 级灵动岛策略、`HoyiBluetooth` `LiveRuntimeBridge`（含回归单测）与 `HoyiApp` M1 核心冲煮界面（首页锅炉原位回读表盘、原厂曲线选单、实时 60fps 四指标曲线与灵动岛、基础历史、设备连接与机器设置），通过整分支复审、Xcode 27.3 双端模拟器编译与 `HoyiAppUITests` 全流程 Mock 验收（`swift test` 109/109 全通过、`HoyiApp` + `OpenHOYI-Mock` 0 Swift 告警编译通过、iPad Pro 13-inch 与 iPhone 18 Pro Max 模拟器 Mock 端到端与逐像素视觉 QA 通过；真机自签与 HOYI 实机硬件控制路径仍标注为**待真机验收**）。
