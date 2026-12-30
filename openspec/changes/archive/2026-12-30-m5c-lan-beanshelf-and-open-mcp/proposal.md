# Proposal: m5c-lan-beanshelf-and-open-mcp

## Why

M5a（共享 `HoyiData/DomainBridge/` 与底层安全门禁）与 M5b（`HoyiAI`）已归档就绪。为让 iPad 桌面中控与 iPhone（含 iPhone 18 Pro Max）融入局域网咖啡生态，需落地 M5c：以零第三方库的纯 Swift 6 + Apple `Network.framework` 实现 BeanShelf 局域网双向同步与 Open MCP 服务端，并将 `.scale` Tab 升级为无打印机的双组 `DeviceHub` 工作台。

## What Changes

- **沙盒隔离、备份边界与清理**：`StorageSandbox` 新增 `0o700` + `isExcludedFromBackup = true` 的 `networkDirectory`（`<root>/network/`）；`AppBackupSpec.excludedArtifacts` 补录 `"network/"`、`open_mcp_*`、`open_mcp_service`、`lan_device_identity` 与 `beanshelf_sync_secrets_v1.json`（保持 23 组跨端备份不变且保留 `beanshelf_sync_prefs`）；新增 `BeanSyncLinkStore` 读写 `files/bean_sync_links_v1.json`；清理 `Config/Info.plist` 蓝牙说明中 `"and label printer"` 残留。
- **纯 Swift 6 `HoyiNetwork` 模块**：基于 `NWListener`/`NWConnection`/`NWListener.Service`（Bonjour）/`NWPathMonitor` 实现受限 HTTP/1.1 与独立 8 路 SSE 池；线协议身份与个人自签 Bundle ID 解耦（Live `io.openhoyi.mobile`/`release` `:19731/:19733`，Mock `io.openhoyi.mobile.mock`/`mock` `:19732/:19734`）并提供本机非备份「局域网展示名」别名。
- **BeanShelf 局域网同步（`_openhoyi-sync._tcp`）**：完整 9 端点、6 位 PIN 锁（60s TTL / 5 错锁 5m）、纯白托底离线 QR、HMAC-SHA256 + ±300s + 4096 Nonce 防重放、串行 `syncTxLock`、P0 防重扣与 0g 保底收敛、PR #327 补偿温度与历史回填；`.live` 密钥仅存 Keychain，`.mock` 走内存仓。
- **Open MCP 服务端（`_openhoyi-mcp._tcp`）**：Streamable HTTP + SSE（`2025-03-26`）、7 级最小权限 Scope（默认仅 `read`）、全量 26 工具（复用 `HoyiData/DomainBridge/`）、2 个可订阅资源（`openhoyi://events` 含 200 条 `Last-Event-ID` 补推、`openhoyi://telemetry/live` ~1Hz）、App 内提案审批箱（走 `DomainEditorDraftTokens` 手动保存）、200 条审计日志、状态去噪器，以及 `disconnect_device` 与走 `LiveRuntimeBridge.canAcceptRemoteSleepCommand()` / `enterSleep(cancelPreheatFirst: false, allowSilentRecoveryClear: false)` 12 项保守门禁的 `sleep_coffee_machine`。
- **前台生命周期与双组 `DeviceHub` UI**：诚实「仅前台常亮活跃」契约（切后台 `beginBackgroundTask` 排空停服，回前台自动重建，开启服务计入 `IdleTimerPolicy` 防熄屏）；`AppBackupEngine.restoreBackup` 前后停服排空/令牌失效/重载互斥；保持 6-Tab 不变式，升级 `.scale` Tab 为双组 `DeviceHubWorkbenchView`（含暖金待审角标与 `.hoyiTypeBoundary()`）。

## Non-Goals (Out of Scope)

- 严格排除方向 4（Supvan BLE 标签打印与 AirPrint / ESC-POS 小票）：全应用零打印机 UI 占位，仅 Open MCP `disconnect_device` 对 `label_printer`/`receipt_printer` 保留安全幂等空操作。
- 严禁远程加热、启停萃取、紧急停止、改机设/温控/周计划/快捷槽、杯数清零、电子秤去皮或凭证读取。
- 严禁后台违规保活、新增 `UIBackgroundModes`、App Extension、CloudKit、付费 Multicast Entitlement、第三方 HTTP 库或任何第三方统计/RUM 埋点。
- 不改动 `../openhoyi` 上游仓，不新增第 24 组备份偏好。

## Capabilities

### New Capabilities
- `m5c-lan-beanshelf-and-open-mcp`: 纯 Swift 6 `Network.framework` 传输与线协议身份解耦、BeanShelf 9 端点局域网同步、Open MCP 26 工具与 7 级 Scope 服务端、前台防熄屏/备份恢复并发互斥、无打印机双组 `DeviceHub` 工作台与真机验收门禁。

### Modified Capabilities
- （无既有主规格破坏性变更；23 组跨端备份与硬件安全门禁 100% 保持兼容。）

## Impact

- 影响目标：`Package.swift`、`project.yml`、`Config/Info.plist`、`HoyiData`、`HoyiPresentation`、`HoyiBluetooth`、新增 `HoyiNetwork` + `HoyiNetworkTests`、`HoyiApp` 与 `HoyiAppUITests`。
- 单 Target Universal 自签（`TARGETED_DEVICE_FAMILY = "1,2"`）与 6 项主导航不变式零破坏。
