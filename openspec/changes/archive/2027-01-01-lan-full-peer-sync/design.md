# Design: LAN Full Cross-Device Incremental Sync (`v0.8.0`)

## 1. Architecture Overview

本设计将现有的 `CloudDriveSyncEngine` 增量合并模型（每设备独立写目录 `devices/<deviceId>/*.json`、不可变出杯分片 `shots/<shotId>.json|.tsv`、内容寻址壁纸 `assets/bg-<sha256>.jpg` 与软删除墓碑）复用至局域网直连传输层，依托已有的 `BeanShelfSyncServerHost`（`HoyiNWHTTPServer` + `_openhoyi-sync._tcp` Bonjour 广播 + HMAC-SHA256 认证 + 6 位 PIN / 免码批准配对机制），避免重复造协议与端口。

```
[iPhone / Client]                                  [iPad / Host]
LanFullSyncCoordinator                             AppLanCoordinator + BeanShelfSyncServerHost
  ├─ LanSyncPeerBrowser (_openhoyi-sync._tcp)  <── Bonjour TXT (sid, dn, bt, app, v)
  ├─ LanFullSyncClient (URLSession ephemeral)
  │    1. GET  /v1/hello                           -> advertises "full_sync_v1"
  │    2. POST /v1/pair/request & /v1/pair/poll    -> 6-digit PIN or host approval -> Keychain HMAC token
  │    3. publishLocalSnapshot -> client mirror
  │    4. POST /v1/full-sync/index       (HMAC)    -> publishLocalSnapshot -> server mirror -> manifest[]
  │    5. POST /v1/full-sync/download    (HMAC)    -> pull changed/missing peer & shot/asset files
  │    6. POST /v1/full-sync/upload      (HMAC)    -> chunked (<=1.5 MiB raw/chunk) push + SHA-256 atomic commit
  │    7. POST /v1/full-sync/commit      (HMAC)    -> server CloudDriveSyncEngine.synchronize + reload stores
  │    8. client CloudDriveSyncEngine.synchronize  -> client merges server files + reload stores
```

## 2. Key Design Decisions

### 2.1 Private Mirror Directory & Strict Path Allowlist (`HoyiData`)
- 镜像目录固定位于 `<sandbox.rootDirectory>/lan-full-sync-mirror/`（权限 `0700`），该路径不在 `AppBackupSpec.coreFiles` / `allPreferences` 白名单中，因此绝不会混入手动或自动备份 ZIP。
- `LanFullSyncPathValidator` 仅放行三类相对路径：
  1. `devices/<validDeviceId>/<file>`，其中 `<file>` 属于 8 个允许 JSON 文件（`curves.json`、`sequences.json`、`journal.json`、`shot_reviews.json`、`prefs.json`、`beans.json`、`ai_sessions.json`、`ai_reports.json`），单文件上限 `16 MiB`。
  2. `shots/<validShotId>.json`（上限 `16 MiB`）或 `shots/<validShotId>.tsv`（上限 `ShotHistoryStore.maxSampleFileBytes`）。
  3. `assets/bg-<64-hex>.jpg`（上限 `16 MiB`）。
- 严格拒绝绝对路径、空字节、控制字符、`..`、反斜杠、隐藏文件（`.` 开头）及任何符号链接（`lstat` / `O_NOFOLLOW`）。

### 2.2 Backward-Compatible HTTP Wire Protocol (`HoyiNetwork`)
- 保持 `HoyiHTTPLimits.beanShelfMaxBodyBytes = 4 MiB` 与 `SyncProtocol.defaultCapabilities` / `allPaths` / `syncPaths` 常量不变，零破坏既有 Android BeanShelf 兼容与单测。
- 当 `BeanShelfSyncServerHost` 绑定了 `fullSyncDelegate` 时，`/v1/hello` 动态在 `capabilities` 追加 `"full_sync_v1"`。
- 全部 4 个新端点均使用 `POST`（命中既有 `defaultAllowedMethods`，且将路径与校验和纳入 HMAC-SHA256 签名请求体），统一复用 `authenticateRequest`（HMAC-SHA256 + ±300s 时钟窗口 + 4096 条 Nonce 防重放）、`acceptingWrites`（`503` 写暂停门禁）、`inFlightWriteCount` 排空屏障与 `syncTxLock` 串行事务锁：
  - `POST /v1/full-sync/index` -> `{ schemaVersion, deviceId, deviceName, files: [{ path, sizeBytes, sha256 }] }`
  - `POST /v1/full-sync/download` -> 请求 `{ path }`，返回原始字节（`application/octet-stream`，响应头 `X-HOYI-File-SHA256`）
  - `POST /v1/full-sync/upload` -> 请求 `{ uploadId, path, offset, totalBytes, sha256, isFinal, dataBase64 }`。客户端按 `1_500_000` 字节分块（Base64 约 `2 MB`，远低于 `4 MiB` 限制），服务端写入 `.staging/<uploadId>.part`，校验偏移连续与总字节数；收到 `isFinal == true` 后全量校验 SHA-256，校验通过再原子替换目标文件，失败即清理暂存并返回 `400`。
  - `POST /v1/full-sync/commit` -> 请求 `{ clientDeviceId, syncAppearanceAndWallpaper }`，在服务端执行 `CloudDriveSyncEngine.synchronize` 并触发服务端存储与 UI 刷新，返回 `{ summary: CloudDriveSyncSummary }`。

### 2.3 Safety, Privacy & Hardware Gates
- **Mock 隔离**：`.mock` 模式下 `LanFullSyncHostBridge` 与 `LanFullSyncCoordinator` 严格拒绝对正式目录读写，且禁止跨模式（`release` vs `mock`）配对与发现。
- **萃取互斥**：主/从任一端处于 `isDeviceBusyForCloudDriveSync`（萃取中、手动/右拨杆运行中、未结算、备份中或模式切换中）时暂停同步；主机侧返回 `503 SERVICE_UNAVAILABLE`，从机侧自动延后至出杯结算后重跑。
- **零密钥泄漏**：客户端 HMAC `authToken` 仅存入 `CredentialVault`（`.live` 使用 `KeychainCredentialVault` 非同步项，`.mock` 使用内存 Vault）；同步负载复用 `CloudDriveSyncEngine` 的白名单与 `PortableAiSessionSync` 脱敏模型（无 API Key 的对端亦可完整浏览历史 AI 会话与 AI 分析报告）。
- **局域网地址约束**：`LanFullSyncClient` 仅允许连接私有局域网 IPv4（RFC 1918 / `169.254.0.0/16`）、`.local` 主机名或本地回环地址（供自动化测试），禁止重定向与向公网发送凭据。

### 2.4 UX & SwiftUI Stack Safety (`HoyiApp`)
- 在设置页「iCloud Drive 同步」上方新增「局域网全量同步」卡片（`LanFullSyncSettingsSection`），将「本机作为同步主机（通常用 iPad）」与「连接到主机（通常用 iPhone）」分离为清晰简洁的扁平子视图，每块加 `.hoyiTypeBoundary()` 防深层泛型栈溢出。
- 支持三种零门槛配对：Bonjour 附近设备一键配对（支持 6 位配对码或主机弹窗点「批准配对」）、系统相机扫 `openhoyi://sync-pair?...` 二维码直达配对弹窗（保持 `pendingIncomingCurveImport` 不受污染）、手动输入 `IP:端口` 与配对码或粘贴配对链接。
- 自动同步触发：启动、切回前台、出杯结算完成、本地数据变更 4 秒防抖；离开家庭 Wi-Fi 无法访问主机时仅更新状态文字为「主机当前不在同一局域网」，不弹打断式报错框。
- 所有交互控件 `>= 48×48pt`，IP/端口/配对码/统计数字全部使用 `Text(verbatim:)`，文案通俗自然且中英双语一致。
