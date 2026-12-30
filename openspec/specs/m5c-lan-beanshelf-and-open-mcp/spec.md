# m5c-lan-beanshelf-and-open-mcp Specification

## Purpose
规范 OpenHOYI iOS / iPadOS M5c（`HoyiNetwork` 局域网 BeanShelf 同步、Open MCP 服务端与无打印机双组 `DeviceHub` 工作台）的原生 `Network.framework` 传输与线协议解耦、非备份目录隔离、BeanShelf 9 端点一致性、Open MCP 26 工具与 7 级 Scope、12 项硬件保守安全门禁、前台常亮与备份恢复互斥、Universal 适配及验证边界。

## Requirements

### Requirement: Native Network.framework Transport, Wire-Identity Decoupling, and Sandbox Isolation
`StorageSandbox` SHALL 新增 `0o700` + `isExcludedFromBackup` 的 `networkDirectory`（`<root>/network/`），`AppBackupSpec` MUST 排除 `"network/"`、`open_mcp_*`、`open_mcp_service`、`lan_device_identity` 与同步密钥并保持 23 组备份及 `beanshelf_sync_prefs`；`Info.plist` MUST 清理 `"and label printer"`。`HoyiNetwork` MUST 纯用 `Network.framework`（零第三方库），限头 `<=16 KiB/64`、体 `4/2 MiB`、禁 `Transfer-Encoding`、拒路径穿越、15s 超时、8 路 SSE；线协议解耦 Bundle ID（Live `:19731/:19733` vs Mock `:19732/:19734`）并支持 `<=32B` 展示名别名。

#### Scenario: Sandbox isolation excludes network state and credentials while keeping 23-group backup
- **GIVEN** `.live` 与 `.mock` 沙盒分别运行局域网服务并写入 `<root>/network/` 与 Keychain/内存凭据
- **WHEN** `StorageSandbox.prepareDirectories()` 与 `AppBackupEngine.exportBackup()` 执行
- **THEN** `networkDirectory` 为 `0o700` 且 `isExcludedFromBackup == true`，备份 ZIP 保持 23 组且永不含 `network/`、`open_mcp_service`、`lan_device_identity` 或任何密钥，同时无损往返 `files/bean_sync_links_v1.json` 与 `beanshelf_sync_prefs`

#### Scenario: Wire identity decouples from self-signed Bundle ID and handles port or permission faults
- **GIVEN** 个人自签 `PRODUCT_BUNDLE_IDENTIFIER` 为任意值，或首选端口占用 / 本地网络权限被拒（`EACCES`/`-65570`）
- **WHEN** `HoyiNWHTTPServer` 启动监听并广播 Bonjour TXT
- **THEN** 线协议严格输出 Live `io.openhoyi.mobile`/`release` 或 Mock `io.openhoyi.mobile.mock`/`mock` 与 UTF-8 截断 `<=32B` 别名；端口冲突自动降级临时端口，权限被拒进入持久错误态供 UI 展示引导卡

### Requirement: BeanShelf 9-Endpoint LAN Sync Protocol and Backup-Compatible Link Store
BeanShelf 服务端 SHALL 经 `_openhoyi-sync._tcp` 实现 9 端点（`hello`、`pair/request`、`pair/poll` 一次性交接、`session/begin`、`reconcile-links`、`beans`、`ledger`、`brews`、`commit`），配 6 位 PIN（`60s` TTL / `clientId`+`IP` 5 错锁 5m）与白底 QR。同步端点 MUST 过 HMAC-SHA256 常量时间验签（±300s + 4096 条 5m Nonce）与串行 `syncTxLock`，落实 P0 防重扣、`>=0g` 保底、禁导备豆、PR #327 补偿温、历史回填与 `/commit` ACK 写 `files/bean_sync_links_v1.json`；`.live` 密钥仅存 Keychain，`.mock` 存内存仓。

#### Scenario: HMAC replay, clock skew, and brute-force PIN attempts are rejected fail-closed
- **GIVEN** 客户端提交超 ±300s 时间戳、重复 Nonce、错误签名或连续 5 次错误 PIN
- **WHEN** `BeanShelfSyncServerHost` 校验入站请求
- **THEN** 分别返回 `401 CLOCK_SKEW`、`401 REPLAY_NONCE`、`401 UNAUTHORIZED` 与 `429 RATE_LIMITED`（按 `clientId` 与 `IP` 锁定 5 分钟），不触碰本机豆仓数据

#### Scenario: End-to-end 9-endpoint loopback sync converges inventory without double-deduction
- **GIVEN** 环回测试通过有效 6 位 PIN 配对获取一次性 `authToken` 并按序执行 5 步同步
- **WHEN** 入站包含同会话历史流水、超余额扣减及笔记更新，本机存在暂存备豆与已完成出杯
- **THEN** 同会话历史流水被 P0 防重扣忽略、负余额触发 `sync-floor-clamp` 保底 `>=0g`、暂存备豆不被导出、仅 `/commit` ACK 后落盘 `files/bean_sync_links_v1.json`（校验 `CanonicalJSONChecksum` 0 偏差）

### Requirement: Open MCP Streamable HTTP + SSE Server, 7-Level Scopes, 26 Tools, and Proposal Inbox
Open MCP 服务端 SHALL 经 `_openhoyi-mcp._tcp` 实现 MCP `2025-03-26`（兼容 `2025-06-18`/`2024-11-05`）Streamable HTTP + SSE，支持 PIN/QR 与手动 `ohmcp_<48hex>`（`.live` 仅存 Keychain SHA-256 常量时间比对，`.mock` 存内存仓），限 16 会话（30m）与 8 路 SSE（64 帧、遥测丢旧保新、25s 心跳），在 `<root>/network/` 持久化 200 事件（`Last-Event-ID`）、20 提案与 200 审计，暴露 `openhoyi://events` 与 `openhoyi://telemetry/live`。7 级 Scope MUST 默认仅勾 `read`，复用 `DomainBridge` 提供 26 工具（提案经原生编辑器保存），严禁加热/启停/急停/改机设。

#### Scenario: Scope gating filters tools/list and blocks unauthorized tools/call with -32003
- **GIVEN** 新授权 MCP 客户端仅持有默认 `read` Scope（未授 `propose`/`write:*`/`control:*`）
- **WHEN** 客户端调用 `tools/list` 并尝试越权调用 `update_brew_review` 或 `sleep_coffee_machine`
- **THEN** `tools/list` 仅返回 13 个 `read` 工具，越权 `tools/call` 一律返回 JSON-RPC `-32003 Forbidden` 且零副作用

#### Scenario: Proposal tools queue to inbox and require explicit manual Save in native editor
- **GIVEN** 持有 `propose` Scope 的客户端调用 `propose_custom_curve` 或 `propose_bean_entry` 并断线重连带 `Last-Event-ID`
- **WHEN** 服务端入队 `OpenMcpProposalInbox` 后用户在原生编辑器手动保存或点击拒绝
- **THEN** 提案入队时返回 `saved: false` 不落盘主库，仅手动保存或拒绝后标记 `accepted`/`dismissed` 并经 SSE 推送 `proposal.resolved`；源数据变更时标记 `expired` 阻断覆写

### Requirement: Open MCP Conservative Hardware Safety Gates and Device State Normalizer
`disconnect_device`（`control:device`）SHALL 仅蓝牙断连 `coffee`/`scale` 并暂停自动重连 5m（`label_printer`/`receipt_printer` 幂等空操作）。`sleep_coffee_machine`（`control:power`）MUST 过 12 项原始门禁并直查 `LiveRuntimeBridge.canAcceptRemoteSleepCommand()`（禁复用 `#371` 过滤字段或远程静默清恢复），仅调 `enterSleep(cancelPreheatFirst: false, allowSilentRecoveryClear: false)`（Mock 调 `sleepNow()`）。状态去噪器 MUST 屏蔽过渡态、落实 10s 离线防抖、15s 休眠/离线消歧，且 `0x80` 帧绝不误发 `alarm.cleared`。

#### Scenario: Remote sleep refuses quiet non-safety recovery residuals and active preheat
- **GIVEN** 咖啡机存在 `#371` UI 已静默隐藏的原始 `.setting` 恢复记录，或处于预热/手动拨杆萃取/固件不支持/阻断告警（`alarmBits & 0xBFFF != 0`）态
- **WHEN** 持有 `control:power` 的 MCP 客户端调用 `sleep_coffee_machine`
- **THEN** 一律保守拒绝并返回精确错误码（如 `recovery_required`/`preheat_active`/`manual_extraction_active`/`firmware_unsupported`/`blocking_alarm`），且严禁触发 `clearQuietNonSafetyRecoveryIfIdle` 或隐式取消预热

#### Scenario: State normalizer suppresses transient states and prevents 0x80 false alarm clear
- **GIVEN** 设备处于活动告警并进入 `0x80` 萃取帧，或意外断连 5s 后恢复，或 `sleep=1` 后静默 16s
- **WHEN** `OpenMcpDeviceStateNormalizer` 依据注入单调时钟推进状态
- **THEN** `0x80` 帧绝不发射 `alarm.cleared`；5s 内恢复不发 `device.offline`；`sleep=1` 静默超 15s 收敛 `ASLEEP` 而不误报离线；手动断连立即收敛 `disconnected`

### Requirement: Foreground Lifecycle, Screen-Awake Coordination, and Backup-Restore Concurrency Barrier
局域网服务 SHALL 履行「仅前台常亮活跃」契约（禁后台保活）：**仅** `scenePhase == .background` 触发 `beginBackgroundTask` 排空（`<=15s`）、发 `: server-suspending-background\n\n` 并停毁监听（`.inactive` 权限弹窗/控制中心 MUST 不停服），回 `.active` 按挂起态重建；沙盒切换先停服清态；常亮开启时计入 `IdleTimerPolicy`。`exportBackup` 期间 MUST 暂停新局域网写并排空防跨文件撕裂；`restoreBackup` 前停服失效草稿令牌，成功重载且 `catch` 回滚必解除挂起。

#### Scenario: Inactive system prompt preserves listeners while background drains cleanly
- **GIVEN** BeanShelf 与 Open MCP 均在前台运行且存在活跃 SSE 与在途同步写
- **WHEN** 系统因本地网络权限弹窗或下拉控制中心进入 `.inactive`，随后再切入 `.background` 并返回 `.active`
- **THEN** `.inactive` 期间 `NWListener`、Bonjour 与 SSE 保持完好不被拆毁；仅 `.background` 拒新写排空（`<=15s`）并广播 `: server-suspending-background\n\n` 后停毁监听；回 `.active` 自动重建

#### Scenario: Export write pause and restore rollback keep backup and LAN state consistent
- **GIVEN** Open MCP 运行中且存在待审外部提案草稿令牌，或正在执行手动/自动 `exportBackup` 与 `restoreBackup`
- **WHEN** 执行导出备份，或 `restoreBackup` 正常完成 / 校验失败抛错回滚
- **THEN** 导出期间暂停新入站写并排空在途写（不断 SSE）防跨文件撕裂；恢复前停服排空并失效 `DomainEditorDraftTokens`，成功则重载 `BeanSyncLinkStore` 与核心库并校验过期提案，失败回滚同样必调 `reloadLanAfterBackupRestore()` 恢复服务

### Requirement: Printer-Free Dual-Group DeviceHub UI, Universal Responsiveness, Stack Safety, and Verification Boundaries
应用 SHALL 保持 6 项顶层导航不变，将 `.scale` Tab 升级为无打印机双组 `DeviceHubWorkbenchView`（设备：咖啡机/电子秤；局域网联动：豆仓同步/开放 MCP；零打印机占位，保留设置页快捷入口，带暖金待审角标且预热卡维持 `0pt` 不变式）。界面 MUST 适配 iPad 11" 横屏双栏（`>=840×360pt`）与 iPhone 18 Pro Max 竖屏/横屏安全区，所有触控区 `>=48×48pt`、审批箱统一左 `拒绝`/右 `审阅并确认`、禁用安全类瞬态 Toast、零内部枚举文案；扁平视图 + `VStack` 短列表 + `.hoyiTypeBoundary()` MUST 过 Release `arm64` 栈审（`DEMANGLE_BAILOUTS = 0`, `MAX_DEMANGLED < 12,000`）与公开安全审计；单测/Mock/双模拟器 UITest 与真实局域网/真机休眠 MUST 如实区分「已验」与「待真机验收」。

#### Scenario: Dual-device Mock UITest verifies printer-free DeviceHub and proposal inbox workflow
- **GIVEN** iPad Pro 11" 横屏与 iPhone 18 Pro Max 竖屏运行 Mock 模式（`-UITEST_DISABLE_ANIMATIONS`，端口 `19732`/`19734`）
- **WHEN** 通过 `scripts/run_dual_sim_uitests.sh` 验证双组 `DeviceHub`、BeanShelf 与 Open MCP 开关/QR/PIN/手动客户端及提案审批箱进原生编辑器保存
- **THEN** 全界面零打印机项、全部按钮 `>=48×48pt`、无安全区遮挡、既有设置页与预热卡 `0pt` 断言零回归

#### Scenario: Release stack depth, OpenSpec strict, and public-safety gates pass
- **GIVEN** M5c 全部实现、单测与双端 UITest 完成
- **WHEN** 运行 `openspec validate --all --strict --no-interactive`、`swift test`、`scripts/audit_release_stack_depth.py` 与 `python3 scripts/audit_public_safety.py`
- **THEN** 全部门禁 0 报错、0 警告、`DEMANGLE_BAILOUTS = 0`、`MAX_DEMANGLED < 12,000` 且 0 公开安全违规
