# Design: m5c-lan-beanshelf-and-open-mcp

## Context

参见 `proposal.md` 的动机与范围。当前仓库（提交 `27aaf9f`）已完成 M5a 与 M5b 归档并具备以下可直接复用的基础设施：
- `Sources/HoyiData/DomainBridge/`：已落地 `DomainReadOnlyQuery`、`ExtractionSamplesProjection`（固定 12 列）、`DomainProposalModels`、`DomainCurveProposalValidator`、`DomainActionProposalValidator`、`DomainEditorDraftTokens` 与 `ShotReviewAttemptsStore`（`files/ai_automatic_shot_review_attempts_v1.json`）。
- `Sources/HoyiData/StorageSandbox.swift`：已实现 `hardenBackupExcludedDirectory(_:)`（`0o700` + `isExcludedFromBackup = true` + 拒绝 symlink）用于 `aiDirectory`。
- `Sources/HoyiData/AppBackupSpec.swift` 与 `PassthroughDocumentStores.swift`：已将 `files/bean_sync_links_v1.json` 列入 `coreFiles` 并具备 `PassthroughDocumentValidator.validateBeanSyncLinks` 与 `CanonicalJSONChecksum`；`PreferenceGroup` 精确 23 组且含 `beanshelfSyncPrefs`。
- `Sources/HoyiBluetooth/LiveRuntimeBridge.swift`：已实现 `LiveRuntimeSnapshot.hasRawUnconfirmedMachineWriteForRemoteControl`、`canAcceptRemoteSleepCommand() -> Bool` 与 `enterSleep(cancelPreheatFirst: Bool, allowSilentRecoveryClear: Bool = true) -> String?`。
- `Config/Info.plist`：已包含 `NSLocalNetworkUsageDescription` 与 `NSBonjourServices`（`["_openhoyi-sync._tcp", "_openhoyi-mcp._tcp"]`），但 `NSBluetoothAlwaysUsageDescription` 仍残留 `"and label printer"` 需移除。
- 验证工具链：`scripts/run_dual_sim_uitests.sh`、`-UITEST_DISABLE_ANIMATIONS`、`scripts/audit_release_stack_depth.py` 与 `scripts/audit_public_safety.py --fast` 已全部就绪。

## Goals / Non-Goals

**Goals:**
- 以纯 Swift 6 + Apple 原生 `Network.framework`（零第三方网络 SDK）新增 `HoyiNetwork` 模块与 `HoyiNetworkTests`，支持 macOS/iOS 真实环回（loopback）E2E 测试。
- 100% 对齐上游 BeanShelf 9 端点协议（`v=1`）与 `files/bean_sync_links_v1.json` 跨端备份格式，以及 Open MCP `2025-03-26` 全量 26 工具、7 级 Scope、2 个订阅资源与 App 内提案审批箱。
- 保持 `HoyiNetwork` 与 `HoyiAI`、`HoyiBluetooth` 零直接编译依赖，统一经 `HoyiData/DomainBridge/` 与 `HoyiNetworkDeviceBridge` 解耦。
- 将 `.scale` Tab 升级为无打印机双组 `DeviceHubWorkbenchView`，保持单 Target Universal 自签（`1,2`）、6-Tab 不变式与 Release `arm64` 1 MB 主线程栈安全。

**Non-Goals:**
- 严禁引入方向 4 打印机（Supvan BLE 标签打印 / AirPrint & ESC-POS 小票）UI 或蓝牙连接逻辑。
- 严禁经由 MCP 暴露加热、启停萃取、紧急停止、机设修改、杯数清零、快捷槽位绑定、电子秤去皮或凭据读取。
- 严禁使用任何后台违规保活或新增付费 Entitlements / App Extensions。

## Decisions

### 1. 模块依赖拓扑与零环依赖解耦
- **决定**：`Package.swift` 新增 `HoyiNetwork`（依赖 `["HoyiProtocol", "HoyiSession", "HoyiData", "HoyiDiagnostics"]`）与 `HoyiNetworkTests`；`project.yml` 将 `HoyiNetwork` 挂到单一 `HoyiApp` Target。
- **解耦边界**：
  - `HoyiNetwork` 与 `HoyiAI` 并列依赖 `HoyiData/DomainBridge/`，彼此零编译耦合；
  - `HoyiNetwork` 通过纯 Swift `Sendable` 协议 `HoyiNetworkDeviceBridge` 读取设备原始快照、执行 `disconnectCoffee`/`disconnectScale` 与 `sleepCoffeeMachine`，在 `HoyiApp` 层由 `AppShellStore` 桥接 `LiveRuntimeBridge`（Live）或 `MockDeviceRuntime`（Mock）。
- **备选与权衡**：若让 `HoyiNetwork` 直接依赖 `HoyiBluetooth`，会引入 CoreBluetooth 耦合、阻碍 macOS 纯环回单测；接口注入可让 12 项门禁与状态去噪在毫秒级单测中覆盖 100% 分支。

### 2. 存储隔离、Keychain 凭证零落盘与 23 组备份不变量
- **决定**：
  - `StorageSandbox` 新增 `networkDirectory`（`<root>/network/`），加入 `allSubdirectories` 并在 `prepareDirectories()` 中调用既有 `hardenBackupExcludedDirectory(networkDirectory)`（`0o700` + `isExcludedFromBackup = true` + 拒绝 symlink）。
  - Open MCP 3 份非敏感本机运行态（`open_mcp_events_v1.json`、`open_mcp_proposals_v1.json`、`open_mcp_audit_v1.json`）统一存于 `networkDirectory`；BeanShelf 权威映射由新增 `BeanSyncLinkStore` actor 原子写入 `files/bean_sync_links_v1.json`（沿用 `CanonicalJSONChecksum.sha256Hex` + `DurableFileStore.writeAtomicDurable` `F_FULLFSYNC`）。
  - 凭证零磁盘明文副本：`.live` 下 BeanShelf `serverId`/HMAC `authToken` 与 Open MCP `serverId`/客户端列表（仅存 Bearer `SHA-256` 哈希与脱敏前缀）独占写入 `KeychainCredentialVault(service: "io.openhoyi.ipad.live")`（`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` + `kSecAttrSynchronizable = false`）；`.mock` 走内存隔离 `InMemoryCredentialVault()`。
  - `AppBackupSpec.excludedArtifacts` 补录 `"network/"`、`"beanshelf_sync_secrets_v1.json"`、`"open_mcp_clients_v1.json"`、`"open_mcp_proposals_v1.json"`、`"open_mcp_audit_v1.json"`、`"open_mcp_events_v1.json"`、`"open_mcp_service"` 与 `"lan_device_identity"`；保持 `PreferenceGroup` 精确 23 组（`beanshelf_sync_prefs` 保留纳入备份，`open_mcp_service` 排除防新机零客户端误开监听）。

### 3. 线协议身份解耦与本机非备份展示名
- **决定**：严禁读取 `Bundle.main.bundleIdentifier`。在 `LanWireIdentity` 中硬编码按 `AppRuntimeMode` 映射：
  - `.live`：`serverAppId = "io.openhoyi.mobile"`, `serverBuildType = "release"`, BeanShelf 端口 `19731`, Open MCP 端口 `19733`；
  - `.mock`：`serverAppId = "io.openhoyi.mobile.mock"`, `serverBuildType = "mock"`, BeanShelf 端口 `19732`, Open MCP 端口 `19734`。
- **iOS 16+ 泛化设备名应对**：非备份本机偏好 `"lan_device_identity"` 保存可选展示名别名（默认 `"OpenHOYI iPad"` / `"OpenHOYI iPhone"`），Bonjour TXT `dn` 做严格 UTF-8 字节截断 `<=32B`。

### 4. Apple `Network.framework` 原生 HTTP/1.1 + 独立 8 路 SSE 池
- **决定**：`HoyiNWHTTPServer` 使用 `NWListener` + `NWConnection` + `NWListener.Service`（Bonjour）+ `LANAddressMonitor`（`NWPathMonitor` + `getifaddrs` 优先 `en*` RFC1918，过滤 `utun`/`pdp_ip`/`awdl`/`llw`）。
- **容错与限幅**：
  - 优先绑定固定端口，遇 `EADDRINUSE` 自动降级临时端口 `0` 并回写实际端口给 UI 与 QR；
  - 捕获 `.waiting(EACCES / -65570)` 映射 `.localNetworkPermissionDenied` 并在 UI 呈现常驻引导卡；
  - `HoyiHTTPParser` 限制请求头 `<=16 KiB`/`<=64` 条、体 BeanShelf `<=4 MiB`/MCP `<=2 MiB`、禁 `Transfer-Encoding`、拒绝 `..`/`\`/`\0` 路径穿越、短请求读超时 `15s`、短连接并发 `<=16`/处理槽 `<=4`；
  - Open MCP `GET /v1/mcp` 写完响应头后移交 `NWConnection` 至独立 `OpenMcpSseHub` actor（`<=8` 路、`64` 帧缓冲、遥测/心跳丢旧保新、业务事件溢出断连、被动读 EOF 实时回收、`25s` 心跳），绝不饿死短请求槽位。

### 5. BeanShelf 9 端点一致性与串行事务锁
- **决定**：`BeanShelfSyncServerHost` 统一强制 HMAC-SHA256（5 行规范串常量时间比对 + ±300s + `4096` 条 5m 滑窗 `NonceCache`）、6 位 PIN 状态机（`60s` TTL / `clientId`+`IP` 双维 5 错锁 5m / `/pair/poll` 首轮一次性返回 `authToken` 后销毁），所有 `/v1/sync/*` 端点经串行 `syncTxLock` actor 互斥。
- **核心同步不变式**：`SyncMatcher` 处理中英全半角归一化、1 天日期容差、风味 `、` ↔ ` · ` 桥接与字段级 LWW；`ledger` 执行对称 P0 双重防重扣、先正后负 + `>=0g` 保底（`sync-floor-clamp:<eventId>`），**绝不导出 `BeanPreparationStore` 暂存备豆**；`brews` 输出 PR #327 补偿均温、历史回填（`deductedDoseMg=0`）并暂存 `pendingNewBrews` 至 `/commit` ACK 后落盘 `BeanSyncLinkStore`。

### 6. Open MCP 26 工具、12 项保守硬件门禁与状态去噪
- **决定**：
  - `OpenMcpToolRegistry` 复用 `HoyiData/DomainBridge/` 提供 13 只读 + 5 提案 + 6 策略直写 + 2 控机，共 26 工具，按 7 级 Scope 动态裁剪 `tools/list` 并在 `tools/call` 二次鉴权（未授权 `-32003`）。
  - 4 类提案入 `OpenMcpProposalInbox`（20 条），点击「审阅并确认」时经 `DomainEditorDraftTokens.shared` 复用 M5b 已验证的原生编辑器手递交体系（泛化 `AiEditorHandoffSheetHost` 为共享手递交宿主），仅在用户手动点「保存」时落盘并广播 `proposal.resolved`（若源数据已变更标记 `expired`）。
  - **`sleep_coffee_machine` 保守安全红线**：在 `LiveRuntimeBridge` 补充只读 `remoteSleepGateSnapshot()`（与 `canAcceptRemoteSleepCommand()` 1:1 同源共享判定，将 `boilerTargetSteps.active` 与 `autoRefreshInFlight` 折叠进 `anyControlWriteInFlight`、`pendingIdleFreshStart != nil` 折叠进 `extractionActive`、`downlinkRecovery.snapshot.isControlUnresponsive` 折叠进 `downlinkUnresponsive`，并暴露 `sleepWriteInProgress = MachineRecoveryActivity.isBusy(sleepNowTracker.state) || coffeeSession.sleepWriteBusy`），精准覆盖全部 12 项拒绝码（`service_unavailable`/`firmware_unsupported`/`not_connected`/`extraction_active`/`manual_extraction_active`/`preheat_active`/`machine_write_busy`/`sleep_in_progress`/`recovery_required`/`telemetry_stale`/`not_idle`/`sleep_state_unknown`/`blocking_alarm`）且与真实门禁 0 分歧；严格禁止读取 `#371` 静默过滤后的 UI `unknownWriteKind`，实际下发前二次核验 `canAcceptRemoteSleepCommand()` 并调用 `enterSleep(cancelPreheatFirst: false, allowSilentRecoveryClear: false)`；Mock 路径走 `MockDeviceRuntime.sleepNow()`。
  - `disconnect_device` 对 `coffee`/`scale` 走手动断连并暂停自动重连 5m；对 `label_printer` 幂等返 `already_disconnected`、对 `receipt_printer` 幂等返 `no_persistent_connection`。
  - `OpenMcpDeviceStateNormalizer` 纯 Swift 可注入单调时钟：屏蔽过渡态、10s 离线防抖、手动断连立即收敛、15s 休眠（`ASLEEP`）/离线（`OFFLINE`）消歧、`0x80` 帧禁发 `alarm.cleared`。

### 7. 前台生命周期、防熄屏协同与备份恢复并发互斥
- **决定**：
  - `HoyiAppMain` 的 `scenePhase` 严格区分 `.inactive` 与 `.background`：`handleBackgroundTransition()`（申请 `beginBackgroundTask` 排空在途写 `<=15s` → SSE 广播 `: server-suspending-background\n\n` → 取消 `NWListener`/Bonjour → 状态置 `.suspendedInBackground`）**仅在 `scenePhase == .background` 触发**；`.inactive`（含首次弹出 iOS 本地网络权限弹窗、控制中心/通知中心、来电横幅）**绝不拆毁 `NWListener`/Bonjour**；回 `.active` 仅当此前已 `.suspendedInBackground`（或未运行且开关为开）才重建监听并刷新 IP/QR；`.live`↔`.mock` 切换前强制 `teardownForSandboxSwitch()`。
  - 扩展 `IdleTimerPolicy.shouldDisableIdleTimer(..., isLanServiceRunning: Bool = false)`，`AppShellStore.shouldDisableIdleTimer` 传入 `isAnyLanServiceRunning`。
  - **备份导出与恢复双屏障**：
    - `AppShellStore.isDeviceBusyForBackup` 纳入 `hasLanInFlightWriteTransaction`；`exportBackup`（含手动导出与 `HoyiAppMain` 自动备份）执行期间经 `lanCoordinator.pauseWritesForBackupExport()` 拒绝新入站 BeanShelf/MCP 写并等待在途写排空（无需拆毁监听或断开 SSE），`defer` 必调 `resumeWritesAfterBackupExport()`，严防 `bean_inventory_v1.bin` 与 `files/bean_sync_links_v1.json` 跨文件撕裂。
    - `AppShellStore.restoreBackup(from:)` 在 `AppBackupEngine.restoreBackup` 前同步调用 `prepareAiForBackupRestore()` + `prepareLanForBackupRestore()`（拒绝新写、排空在途写、SSE 发 `: server-reloading-backup\n\n`、停毁 `NWListener`/Bonjour、失效 `DomainEditorDraftTokens`）；成功路径在 `reloadAllM2StoresAfterRestore()` 重载 `BeanSyncLinkStore` 与核心库、校验审批箱过期提案并调 `reloadLanAfterBackupRestore()`，**`catch` 异常回滚路径同样必调 `await reloadLanAfterBackupRestore()`**（与 `reloadAiAfterBackupRestore()` 对称），杜绝校验失败后 LAN 永久卡死于挂起态。

### 8. 无打印机双组 `DeviceHubWorkbenchView` 与 1 MB 真机栈安全
- **决定**：
  - 保持 6-Tab（`brew/curves/history/beans/scale/settings`），将 `.scale` Tab 主视图升级为 `DeviceHubWorkbenchView`（iPad 横屏双栏 `268pt` 目录 + 右侧详情；iPhone 竖屏/窄屏概览分组 + `NavigationStack` Push；两组共 4 项：设备[咖啡机/电子秤] + 局域网联动[豆仓同步/开放 MCP]，零打印机占位）。
  - 既有设备连接与机器设置视图拆入独立子视图复用，完整保留既有无障碍 ID（`coffee_auto_connect_toggle`、`scale_auto_connect_toggle`、`device_connection_downlink_danger_banner` 等）；`AppSettingsM1View` 左栏底部 `AiSettingsSectionCard` 之后追加轻量快捷入口卡，确保既有设置页 UITest 0 位移 0 回归。
  - `.scale` Rail/Bottom 按钮叠加暖金待审角标（不改变按钮尺寸与 `preheat_rail_card` `0pt` 几何）。
  - 所有新面板拆为独立扁平 `struct` + `.hoyiTypeBoundary()`，短列表（`<=20` 项）用 `VStack` 规避 iOS 26 主题切换缓存冻结。

## Risks / Trade-offs

- **[Risk] iOS 切后台超过系统宽限导致端口/连接异常** → Mitigation：`beginBackgroundTask` 设置 `15s` 上限及 `expirationHandler` 兜底，切后台主动广播 SSE 注释帧并彻底 `cancel()` `NWListener` 与连接，回前台重建并支持 `EADDRINUSE` 自动降级临时端口。
- **[Risk] BeanShelf 与 Open MCP 写操作并发修改豆仓/历史或与备份恢复竞态** → Mitigation：BeanShelf 全部写路径过串行 `syncTxLock` actor，MCP 直写经各 `HoyiData` actor 串行化并通过 `inFlightWriteCount` 向 `LanEcosystemCoordinator` 汇报，接入 `isDeviceBusyForBackup` 与 `suspendForBackupRestore()` 排空停服屏障。
- **[Risk] Open MCP 审批箱与 HOYI.AI 提案共享原生编辑器产生 ABA 覆写** → Mitigation：统一通过 `DomainEditorDraftTokens.shared` 签发一次性令牌，在 `restoreBackup`、沙盒切换或目标记录变更时立即失效并提示用户过期。
- **[Risk] 新增复杂工作台视图拉高 SwiftUI 泛型符号深度触发真机 1 MB 栈闪退** → Mitigation：每个面板/行/弹窗严格拆为非泛型扁平 `struct` + `.hoyiTypeBoundary()`，在 Wave 4 用 `scripts/audit_release_stack_depth.py` 强制验证 `DEMANGLE_BAILOUTS = 0` 且 `MAX_DEMANGLED < 12,000`。
- **[Risk] 模拟器无法替代真实局域网多设备与硬件休眠验证** → Mitigation：在单测中用真实 `NWListener` 环回跑通 9 端点 + 26 工具 + SSE + 12 项门禁，并在文档与计划中将真实 iOS 本地网络弹窗、真实豆仓 App、局域网 Mac MCP 客户端及真机 `sleep_coffee_machine`/`disconnect_device` 如实标注为「待真机验收」。
