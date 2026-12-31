# Change Proposal: LAN Full Cross-Device Incremental Sync (`v0.8.0`)

## Why

在个人自签或第三方重签（如喵喵签）环境下，iPadOS / iOS 的系统目录选择器与跨应用文件夹拖放受签名与系统安全策略限制，无法稳定授予 `iCloud 云盘` 目录的持久化读写权限。为让用户在同一 Wi-Fi 局域网内的 iPad 与 iPhone 之间顺滑、零门槛地双向同步全量数据（历史萃取记录含采样曲线、自定义曲线与序列、冲煮日志与复盘、豆仓账本与元数据、AI 分析报告、脱敏 AI 会话、偏好设置及可选壁纸），需要基于现有局域网同步主机（`_openhoyi-sync._tcp`）新增全量跨设备增量同步能力。

## What Changes

1. **`HoyiData` 本地快照导出与安全镜像层**：
   - 在 `CloudDriveSyncEngine` 复用现有增量合并模型，新增 `publishLocalSnapshot(to:syncAppearanceAndWallpaper:isExtractionActive:)`，导出本机设备分片、不可变出杯分片与内容寻址壁纸。
   - 新增 `LanFullSyncMirrorStore` 与 `LanFullSyncPathValidator`，在沙盒私有目录 `<sandbox>/lan-full-sync-mirror/`（`0700`，自动排除出备份 ZIP）管理文件清单（路径、大小、SHA-256）、严格路径白名单、分块上传暂存与 SHA-256 校验原子落盘。
2. **`HoyiNetwork` 局域网全量同步协议、Bonjour 发现与客户端**：
   - 在现有 `BeanShelfSyncServerHost`（`_openhoyi-sync._tcp`）上向后兼容扩展 4 个 HMAC-SHA256 认证 `POST` 端点（`/v1/full-sync/index`、`/v1/full-sync/download`、`/v1/full-sync/upload`、`/v1/full-sync/commit`），并在 `/v1/hello` 宣告 `"full_sync_v1"` 能力；保持全部 9 个既有 BeanShelf 端点与 4 MiB 单包上限不变。
   - 新增 `LanFullSyncHostBridge` 桥接主机侧快照导出、防萃取/防 Mock 门禁与合并后存储重载。
   - 新增 `LanSyncPeerBrowser`（`NWBrowser` 扫描 `_openhoyi-sync._tcp`）与 `LanFullSyncClient`（支持 6 位配对码、免码批准轮询、分块上传大壁纸/大 JSON 与双向增量合并）。
3. **`HoyiApp` 主/从设备交互、扫码配对与自动同步**：
   - 新增 `LanFullSyncCoordinator`（凭据严格存入 `CredentialVault`，IP 随 Bonjour 自动更新，支持启动/回前台/出杯后/4 秒防抖自动同步与离网静默降级）。
   - 在 `AppSettingsM1View` 新增「局域网全量同步」分区（置于「iCloud Drive 同步」上方，保留原 iCloud 方案供 Xcode/AltStore 用户使用）与 `LanFullSyncPairSheet` 配对弹窗；系统相机扫描 `openhoyi://sync-pair?...` 二维码后直接预填配对信息且不污染曲线导入队列。

## Non-Goals / Out-of-Scope

- 不替代或删除现有 BeanShelf 豆仓同步 9 个接口，保持与 Android BeanShelf 客户端 100% 协议兼容。
- 不删除现有零权限 iCloud Drive 目录同步模块（供 Xcode/AltStore/SideStore 用户继续使用）。
- 不依赖公网中转服务器、CloudKit、Push 通知或任何付费 Apple 开发者权限，仅在局域网前台工作。
- 不同步任何敏感凭据（咖啡机密码、AI API Key、BeanShelf/局域网 HMAC 令牌、Open MCP 令牌、Visualizer 凭据、本机 BLE 设备 UUID、安全书签及模拟沙盒数据）。

## Capabilities

### New Capabilities
- `lan-full-peer-sync`: 同局域网 iPad 与 iPhone 全量双向增量同步（服务发现、配对授权、分块增量传输、并发/硬件安全门禁与零密钥泄漏边界）。

### Modified Capabilities
- 无（既有 `BeanShelfSyncServerHost` 协议向后兼容扩展，不改变原有豆仓同步行为）。

## Impact

- **受影响模块**：`HoyiData`、`HoyiNetwork`、`HoyiApp`、`Tests/HoyiNetworkTests`、`UITests/HoyiAppUITests`。
- **工程与安全**：保持单 Target（`TARGETED_DEVICE_FAMILY=1,2`）与零新增 Entitlements；继续满足 `audit_release_stack_depth.py`（`DEMANGLE_BAILOUTS=0`，`MAX_DEMANGLED < 12,000`）与 `audit_public_safety.py`（0 命中）。
- **验证边界**：本地通过 SwiftPM 单测、双端环回 HTTP E2E 测试及 iPad Pro 11" M5 + iPhone 18 Pro Max 双模拟器 XCUITest 验证；真实跨设备 Wi-Fi 互传（含喵喵签实机）标注为待真机验收。
