# Change Proposal: m4-real-device-ux-and-ble-resilience

## Why

首轮真机验收（iPhone + iPad 实连 HOYI 咖啡机与蓝牙电子秤）暴露出五类高频交互与 BLE 稳定性痛点，且举一反三审计确认存在多处同源缺陷：

1. **遥测闪断与蒸汽读数缺失**：`LiveRuntimeBridge.handleCoffeeFrame` 无条件将 `0x83` 设置帧与睡眠计划帧覆写进 `lastCoffeeFrame`，导致每次回读时所有仪表瞬间闪回 `"—"` 并触发误报；同时萃取态 `0x80` 帧不含蒸汽锅炉字节，直接显示裸 `"—"` 易被误判为断连。
2. **设置回读迟滞与连点冲突**：`LiveRuntimeBridge` 缺少独立高频驱动与事件推送，完全依赖 `AppShellStore` 每 `250ms` 慢轮询（既放大回读延迟至 ~800ms，又丢弃 60% 的 10Hz 萃取帧）；快速连点 `±1°C` 缺少意图合并队列；静置 180s 后无后台刷新；`0x01` 回读后实机短暂 `0x40` 空窗未宽限。
3. **设备每次需手动重连**：冷启动与回前台均未记忆设备并自动重连咖啡机与蓝牙秤。
4. **曲线与序列编辑器无法直接键入数字**：`CustomCurveEditorView`（8 处）与 `CurveSequenceEditorView`（13 处）全部仅支持 `−`/`+` 步进。
5. **自定义曲线退化为折线 & 混合逻辑曲线断裂**：`CustomCurveSparklineView` 未接入单调三次样条；混合压力段与流速段的曲线在模式切换处断裂留白。

## What Changes

- **BLE 遥测稳定性与回读流畅度（`HoyiSession` / `HoyiPresentation` / `HoyiBluetooth` / `HoyiApp`）**：隔离 `0x83`/睡眠帧不再污染 `lastCoffeeFrame`；区分 `0x41` 蒸汽暂停上报与真实超时；为 `LiveRuntimeBridge` 增加内部高频驱动、事件推送与全量 10Hz 萃取点缓冲；引入 `BoilerTargetSteps` 连点合并队列、`AutomaticSettingsRefresh` 180s 后台刷新及 `settingsReadbackGap` / 延迟起萃宽限。
- **咖啡机与蓝牙秤自动连接（`HoyiSession` / `HoyiData` / `HoyiBluetooth` / `HoyiApp`）**：在本机非备份 `devices` 组持久化已连接设备身份与开关（密码仍仅存 Keychain），新增 `AutomaticConnectionGate` 与手动断开 5 分钟暂停机制，并在 `DeviceConnectionView` 提供开关与状态展示。
- **曲线/序列编辑器数字直输（`HoyiApp`）**：抽离可复用 `HoyiNumericStepperRow`，覆盖自定义曲线与多段序列全部 21 处数值行，支持点击直接键盘输入、自动范围钳位与异常回滚。
- **自定义与混合曲线统一平滑渲染（`HoyiPresentation` / `HoyiApp`）**：抽离 `CurveStageSplinePlanner` 供工厂曲线与自定义曲线共用；混合压力/流速边界绘制蓝→青渐变 C¹ S 型过渡桥与交接节点，大图开启双单位坐标标注。

## Non-Goals / Out-of-Scope

- 不改变固件 `1.1.3`–`1.1.6` 安全门禁、`0xBFFF` 告警掩码、GATT 写成功≠设备生效、`UNKNOWN` 禁自动重发与 `F_FULLFSYNC` 恢复屏障。
- 不将设备 CoreBluetooth UUID 写入跨设备可移植备份 ZIP（保持 `PreferenceGroup` 22 组不变）。
- 不新增后台常驻保活蓝牙扩展或第二 App Target，保持单 Target Universal 自签边界。
- 实机 BLE 自动重连、连点调温与 `0x01` 空窗期真实时序仍标为「待真机验收」，单测与模拟器仅覆盖协议、状态机与 UI。
