## Why

个人付费 Apple Developer 账号即将生效，且配套纯原生 Swift 豆仓应用 `beanHub-iOS` V1 及版本化跨应用契约 `coffee-hub/v1/` 已冻结落地。当前 `openhoyi-iOS` 仅支持零权限手工选文件夹的 iCloud Drive 同步与本机隔离 AI 钥匙串，跨设备需手动授权目录且无法与原生豆仓自动互通熟豆物性（RoastSee Fusion）、自烘记录（Kaffelogic Nano 7）及 AI 服务商凭据。

## What Changes

- **可选付费原生 iCloud 容器配置隔离**：在 `Config/App.xcconfig`、`Config/LocalSigning.xcconfig.example`、`Config/Info.plist` 与 `Config/OpenHOYI.entitlements.example` 增加可选共享容器配置项（私有数据域 `NSUbiquitousContainerIsDocumentScopePublic = false`、共享 App Group、共享 Keychain Group）；未配置时开源免费自签模式 100% 保持原样。
- **原生私有域 iCloud 同步与 `coffee-hub/v1/` 双向桥接**：新增 `NativeUbiquityContainerAccess`（`NSMetadataQueryUbiquitousDataScope`）与 `CoffeeHubBridgeEngine`（遵循 `Contracts/coffee-hub-v1/` 黄金夹具），在付费原生容器模式下由 `coffee-hub/v1/` 独占承载豆档（含冷冻暂停赏味期、1:1 `batchId` 映射与 `BeanSyncLink` 首同步去重）、防重扣账本、余滴落定后一次写入的冲煮分片与 `brew_overlays.json`、RoastSee 物性/Kaffelogic 自烘只读模型及非敏感 `ai_profiles.json`；`openhoyi/v1/` 停止写入上述 4 个重叠域。
- **可选共享 iCloud 钥匙串 AI 凭据**：为 `AiKeyStore` 增加默认关闭的共享可同步钥匙串适配（`coffeehub.ai.keys.v1`），实现冲突弹窗确认、关闭无损回拷本机不删共享 Key，以及感知远端 `keyRevision`/`baseURL` 变化后自动轮转本地 `credentialEpoch` 使 `ShotReviewPreferences` Grant v2 失效。
- **吧台豆档展示、`HOYI.AI` 注入与同机深链**：在 `BeanDetailBentoViews` 与 `DomainReadOnlyQuery`/`AiPromptTemplates` 中透出 RoastSee Fusion（豆表/粉表 Agtron、Δ色差、含水率、密度、水活度）与 Kaffelogic 自烘摘要；支持 `openhoyi://brew?beanId=<id>` 预选豆档及跳转 `beanhub://bean/<id>`。

### Non-Goals / Out-of-Scope
- 不移除或降级开源免费自签用户的零权限文件夹选择同步与局域网 BeanShelf 9 端点同步。
- 不在 `openhoyi-iOS` 内实现豆仓拍照识图录豆、Kaffelogic 曲线编辑器或生豆库存管理。
- 不将私人 `DEVELOPMENT_TEAM`、真实共享容器 ID 或私仓 `beanHub-iOS` 源码耦合进公开 GPL-2.0 仓库。
- 不改动任何 BLE 控机安全门禁、固件白名单（`1.1.3`–`1.1.6`）或 23 组 Android 备份兼容结构。

## Capabilities

### New Capabilities
- `coffeehub-native-icloud-bridge`: 规范付费原生私有域 iCloud 容器接入、`coffee-hub/v1/` 双向桥接与冷冻暂停赏味期、可选共享 iCloud 钥匙串 AI 凭据（含 Grant v2 安全联动）、RoastSee/Kaffelogic 只读模型与 `HOYI.AI` 注入，以及 `openhoyi://` ↔ `beanhub://` 同机深链互通。

### Modified Capabilities
- `icloud-drive-incremental-sync`: 在保留零权限文件夹选择同步完全兼容的基础上，扩展可选付费原生私有域 Ubiquity Container 通道，并在该通道激活时将 4 类重叠共享域收敛至 `coffee-hub/v1/` 唯一权威源。

## Impact

- **配置与工程**：`Config/App.xcconfig`、`Config/LocalSigning.xcconfig.example`、`Config/Info.plist`、`Config/OpenHOYI.entitlements.example`。
- **数据与同步（`HoyiData`）**：`BeanMetadataStore`（冷冻暂停字段）、`CloudDriveSyncModels`/`CloudDriveSyncEngine`（通道分流与 4 域权威边界）、新增 `CoffeeHubBridgeModels`/`CoffeeHubBridgeEngine`/`NativeUbiquityContainerAccess`、`DomainReadOnlyQuery`（物性/自烘输出）、`HoyiDataTests` 黄金夹具镜像。
- **AI 与凭据（`HoyiAI`）**：`AiKeyStore`（可选共享可同步钥匙串双槽与 `keyRevision` → `credentialEpoch` 联动）、`AiProviderProfileStore`、`AiPromptTemplates`。
- **应用层（`HoyiApp`）**：`CloudDriveSyncSettingsSection`、`AppSettingsM1View`（AI 共享钥匙串开关与冲突弹窗）、`BeanDetailBentoViews`（RoastSee/Kaffelogic 卡片与跳转 BeanHub）、`AppShellStore+M2`（`openhoyi://brew?beanId=` 路由）。
