## 1. 可选付费原生 iCloud 配置与模板隔离

- [x] 1.1 在 `Config/App.xcconfig`、`Config/LocalSigning.xcconfig.example`、`Config/Info.plist` 与 `Config/OpenHOYI.entitlements.example` 增加可选付费共享配置（`OPENHOYI_SHARED_ICLOUD_CONTAINER`、`OPENHOYI_SHARED_APP_GROUP`、`OPENHOYI_SHARED_KEYCHAIN_GROUP`，声明私有域 `NSUbiquitousContainerIsDocumentScopePublic = false` 与 `LSApplicationQueriesSchemes` 含 `beanhub`），运行 `plutil -lint Config/Info.plist` 与 `plutil -lint Config/OpenHOYI.entitlements.example` 并确认无 `LocalSigning.xcconfig` 时默认构建零回归。

## 2. `HoyiData`：`coffee-hub/v1/` 双向桥接、冷冻暂停赏味期与私有 Ubiquity 传输

- [x] 2.1 在 `Sources/HoyiData/BeanMetadataStore.swift` 扩展可选字段 `frozenSinceISO`、`accumulatedFrozenDays` 并更新 `beanPhase` 冷冻暂停计时算法（保持既有本地 JSON 与 23 组备份完全向后兼容），在 `HoyiDataTests` 补齐多次冻/解冻与烘焙前冻结单测并通过 `swift test --filter HoyiDataTests`。
- [x] 2.2 在 `Tests/HoyiDataTests/Fixtures/` 镜像纳入 `two_device_merge_golden.json` 黄金夹具，新增 `Sources/HoyiData/Sync/CoffeeHubBridgeModels.swift`、`CoffeeHubBridgeEngine.swift`、`CoffeeHubLabRoastCacheStore.swift`（落盘 `<sandbox>/coffeehub_cache/` 不入 23 组备份）与 `NativeUbiquityContainerAccess.swift`（严格私有根 + `NSMetadataQueryUbiquitousDataScope` + 有界 `.icloud` 拉取），覆盖 1:1 `batchId` 映射、`BeanSyncLink` 首同步去重、余滴落定后写一次 `brews/<brewId>.json`、`brew_overlays.json`、损坏对端与符号链接隔离，通过 `swift test --filter HoyiDataTests`。
- [x] 2.3 在 `Sources/HoyiData/Sync/CloudDriveSyncModels.swift` 与 `CloudDriveSyncEngine.swift` 增加 `CloudSyncTransportMode`（`.folderBookmark` vs `.nativePrivateUbiquity`），原生模式下令 `openhoyi/v1/` 跳过 4 类重叠共享域并交由 `CoffeeHubBridgeEngine` 独占承载，同时保证 `.mock` 沙盒与 `isShotActiveOrUnsettled` 严格暂停全部磁盘 I/O，通过 `swift test --filter HoyiDataTests`。

## 3. `HoyiAI` 与 `DomainBridge`：共享 iCloud 钥匙串、Grant v2 安全联动与物性上下文注入

- [x] 3.1 在 `Sources/HoyiAI/Security/AiKeyStore.swift` 新增默认关闭的可选共享可同步钥匙串双槽桥接（`coffeehub.ai.keys.v1`，冲突检测不静默覆写、关闭无损拷回本机不删共享 Key、禁止删 `deepseek-official`），并在同步感知远端 `keyRevision`/`baseURL` 变化时自动调用 `rotateCredentialEpoch(forProfileId:)` 使 `ShotReviewPreferences` Grant v2 失效，通过 `swift test --filter HoyiAITests`。
- [x] 3.2 在 `Sources/HoyiData/DomainBridge/DomainReadOnlyQuery.swift` 与 `Sources/HoyiAI/Agent/AiPromptTemplates.swift` 中透出 RoastSee Fusion 物性指标（豆表/粉表 Agtron、Δ色差、含水率、密度、水活度）与 Kaffelogic 自烘摘要，确保序列化器键名与提示词 1:1 一致，通过 `swift test --filter 'HoyiDataTests|HoyiAITests'`。

## 4. `HoyiApp`：设置通道、共享钥匙串 UI、物性自烘展示与同机深链

- [x] 4.1 更新 `Sources/HoyiApp/Devices/CloudDriveSyncSettingsSection.swift` 与 `AppSettingsM1View.swift`，支持在具备付费容器权限时切换原生私有 iCloud 同步通道（免费自签保持原选文件夹模式），并新增可选「与 BeanHub 共享 AI 服务商（iCloud 钥匙串）」开关与冲突确认弹窗（触控区 `>= 48×48pt`、`.hoyiTypeBoundary()`、`.interactiveDismissDisabled(true)`）。
- [x] 4.2 更新 `Sources/HoyiApp/Beans/BeanDetailBentoViews.swift` 展示冷冻暂停状态、RoastSee Fusion 只读物性卡片、Kaffelogic 自烘摘要与 `在 BeanHub 查看`（`beanhub://bean/<id>`）入口；更新 `Sources/HoyiApp/Shell/AppShellStore+M2.swift` 的 `handleIncomingURL` 支持 `openhoyi://brew?beanId=<id>` 在空闲态安全预选熟豆（萃取中锁定不打断、绝不自动启泵）。

## 5. 全链路门禁与安全验收

- [x] 5.1 运行 `xcodegen generate`、`openspec validate --all --strict --no-interactive`、全量 `swift test`、双模拟器定向 UI 测试（`bash scripts/run_dual_sim_uitests.sh --suite ...`）、Release `arm64` 栈深度审计（`python3 scripts/audit_release_stack_depth.py`）与公开安全审计（`python3 scripts/audit_public_safety.py`），确认全部 0 报错 0 警告 0 泄露，并在文档中如实标注待付费 Apple Developer 账号真机实网验收项。

> 验收边界标注：已完成全量 SwiftPM 单测（782/782）、黄金夹具双序收敛、本地目录环回同步、Grant v2 联动、双模拟器 Mock UI 测试（iPad 3/3 + iPhone 3/3）、Release `arm64` 栈深度审计（`DEMANGLE_BAILOUTS=0`，`MAX_DEMANGLED=10903`）、严格 OpenSpec 校验（36/36）及全量公开安全审计（0 findings）。**待付费 Apple Developer 账号真机实网验收**：真实 Apple 私有 Ubiquity Container（`NSMetadataQueryUbiquitousDataScope`）跨设备实网同步、与 `beanHub-iOS` 的真实跨 App iCloud Keychain（`coffeehub.ai.keys.v1`）同步，以及同机真机 `beanhub://` ↔ `openhoyi://` 深链拉起。
