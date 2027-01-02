## Context

动机见 `proposal.md`。`openhoyi-iOS` 当前（`v0.13.0`）已具备纯 Swift 6 零权限 iCloud Drive 增量同步引擎（`CloudDriveSyncEngine` + `CloudDriveFolderAccess`，支持 `.icloud` 占位符拉取、设备隔离目录、字段级 LWW 与软删除墓碑）、四协议 `AiProviderProfile` + `AiKeyStore`（带 `credentialEpoch` 与 `ShotReviewPreferences` Grant v2 强绑定）、豆仓 v4 软删除与 `BeanSyncLinkStore`，以及 `HoyiAppMain.onOpenURL` 路由入口。

同时，独立私人仓库 `beanHub-iOS` V1 已实现并冻结版本化跨应用契约 `coffee-hub/v1/`（含黄金测试向量 `two_device_merge_golden.json`）。因为 `openhoyi-iOS` 为公开 GPL-2.0 仓库，两仓不共享源码依赖，仅通过该版本化 JSON 契约与镜像黄金夹具保持字节与语义 1:1 一致。

## Goals / Non-Goals

**Goals:**
- 以零破坏性方式为 `openhoyi-iOS` 接入付费原生私有域 Ubiquity Container（`NSUbiquitousContainerIsDocumentScopePublic = false` + `NSMetadataQueryUbiquitousDataScope`），与免费自签零权限文件夹同步共存。
- 在 `HoyiData` 新增 `CoffeeHubBridgeModels`、`CoffeeHubBridgeEngine` 与 `NativeUbiquityContainerAccess`，完成 `coffee-hub/v1/` 双向同步、1:1 `batchId` 映射、冷冻暂停赏味期对齐、余滴落定后写一次 `brews/<brewId>.json` + 可变 `brew_overlays.json`，以及 RoastSee/Kaffelogic 只读侧档落盘。
- 在 `HoyiAI` 为 `AiKeyStore` 增加默认关闭的共享 iCloud 钥匙串双槽适配（`coffeehub.ai.keys.v1`），严格守护 `deepseek-official` 与 Grant v2 `credentialEpoch` 失效门禁。
- 在 `HoyiApp` 与 `DomainReadOnlyQuery`/`AiPromptTemplates` 中透出 RoastSee/Kaffelogic 指标、支持 `openhoyi://brew?beanId=` 预选豆与跳转 `beanhub://bean/<id>`。

**Non-Goals:**
- 不改动 BLE 协议、萃取控制状态机、固件 `1.1.3`–`1.1.6` 门禁或 23 组 Android 备份格式（RoastSee/Kaffelogic 外部缓存独立存储于 `<sandbox>/coffeehub_cache/`，不污染现有 23 组备份）。
- 不引入 CloudKit `CKSyncEngine` 或任何第三方依赖。

## Decisions

1. **双通道传输抽象（`CloudSyncTransportMode`）+ 4 域唯一权威源**
   - *选择*：保留现有手工选文件夹模式（`.folderBookmark`）读写全量域；当付费原生私有域容器可用且用户启用原生模式（`.nativePrivateUbiquity`）时，`CloudDriveSyncEngine` 按 `excludedDomainsForCoffeeHubBridge` 跳过 `beans.json`、`journal.json`、`shot_reviews.json` 以及 `ai_sessions.json` 中的 `providerProfiles`，全部 4 类重叠域交由 `CoffeeHubBridgeEngine` 读写 `coffee-hub/v1/`。
   - *替代方案*：双引擎同时写 `openhoyi/v1/` 和 `coffee-hub/v1/`——被否决，因多设备并发删豆/删 Profile 会产生跨域墓碑复活与回写乒乓。
2. **单层 `BeanLot` 1:1 映射 `OpenHOYI` `BeanBatch` + 首同步自动收敛**
   - *选择*：`BeanLot.id == batchId`，携带 `openHoyiBeanId`、`openedDateISO`、`lotCode`、`legacyBeanShelfId`（由 `BeanSyncLinkStore` 中的 `bs:<id>` 回填）。`BeanMetadataStore` 扩展可选字段 `frozenSinceISO` 与 `accumulatedFrozenDays`（默认 `nil`/`0`，完全向后兼容既有本地 JSON 与 23 组备份），`beanPhase` 统一采用冷冻暂停计时公式。
   - *替代方案*：在 `coffee-hub/v1/` 引入双层 Bean+Batch——被否决，违背 `BeanHub` 简洁单袋心智且无需复杂外键拆分。
3. **写一次 `brews/<brewId>.json` + `brew_overlays.json` 承载异步点评与编辑**
   - *选择*：`OpenHOYI` 仅在萃取结束且 `PostStopDripObserver` 有界余滴窗口结束后写入 `brews/<brewId>.json`（确保成杯净重已稳定）；异步生成的 `aiShortReview`、事后品鉴/研磨/粉重编辑及 `brewDeletedAtMs` 墓碑写入 `devices/openhoyi-<deviceId>/brew_overlays.json`。
4. **共享 iCloud 钥匙串 Opt-In 与 `keyRevision` → `credentialEpoch` 安全门禁**
   - *选择*：在 `AiKeyStore` 内引入可选 `SharedKeychainCredentialBridge`（默认关闭，需 `Info.plist`/`xcconfig` 注入共享组且用户显式打开设置开关）。同步入站检测到某 Profile 的 `keyRevision` 变化或 `baseURL` 变化时，自动调用 `AiKeyStore.rotateCredentialEpoch(forProfileId:)`，直接触发既有 `ShotReviewPreferences` Grant v2 失效机制；关闭共享时将活跃 Key 拷回本机 `ThisDeviceOnly` 槽，绝不删除共享组 Key。
5. **公开仓零私密配置泄露与栈深度守卫**
   - *选择*：所有共享容器/App Group/Keychain Group 均通过 `Config/App.xcconfig` 占位默认值 + gitignored `Config/LocalSigning.xcconfig` 覆写 + `Config/OpenHOYI.entitlements.example` 模板提供；新增 SwiftUI 卡片严格非泛型且加 `.hoyiTypeBoundary()`，零 `GeometryReader` 高度分支。

## Risks / Trade-offs

- **[Risk] 付费 Apple Developer 账号审核完成前无法在真机端到端验证 Apple Ubiquity Container 与 iCloud 钥匙串跨机同步** → *Mitigation*：通过 `CoffeeHubTransport` 协议抽象 + 本地目录双对端环回测试 + 镜像 `two_device_merge_golden.json` 黄金夹具，把合并/防重扣/损坏对端/`.icloud` 占位符/Grant v2 失效逻辑 100% 在 SwiftPM 单测与 Mock 双模拟器验证；真机实网项按仓库规范在文档与提交中明确标为「待付费开发者账号真机验收」。
- **[Risk] 免费自签用户在未配置 Entitlements 时看到无效的原生容器开关或崩溃** → *Mitigation*：运行时检测 `FileManager.default.url(forUbiquityContainerIdentifier:)` 及构建占位值（过滤 `com.example.` 默认占位符），不可用时自动隐藏/灰显原生容器通道并继续默认零权限选文件夹模式。
- **[Risk] 公开仓引入私仓绝对路径或个人 Team ID 触碰安全审计红线** → *Mitigation*：所有黄金夹具以仓库内相对副本存放于 `Tests/HoyiDataTests/Fixtures/`，提交前强制运行 `python3 scripts/audit_public_safety.py` 与 `scripts/audit_release_stack_depth.py`。

## Migration Plan

1. **零停机平滑共存**：升级后默认保持现有零权限文件夹同步与本机独立钥匙串，老用户零感知。
2. **付费账号生效切换**：本地复制 `Config/LocalSigning.xcconfig.example` 与 `Config/OpenHOYI.entitlements.example`，填入同一个 Team ID 与共享容器/Keychain Group 编译安装，在「设置 → iCloud 同步」开启原生共享容器，并在「设置 → HOYI.AI」按需开启「与 BeanHub 共享 AI 服务商（iCloud 钥匙串）」。
3. **回滚策略**：关闭原生共享容器或共享 AI 钥匙串开关即无损切回本机私有槽与零权限文件夹同步，不删除共享容器或共享钥匙串数据。
