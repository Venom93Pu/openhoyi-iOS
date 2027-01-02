# coffeehub-native-icloud-bridge Specification

## Purpose
规范 OpenHOYI iOS / iPadOS 与原生豆仓共享私有域 iCloud 容器（`coffee-hub/v1/`）双向桥接、冷冻暂停赏味期同步、可选共享 iCloud 钥匙串 AI 凭据与 Grant v2 安全联动、RoastSee/Kaffelogic 物性自烘展示与 `HOYI.AI` 注入、同机深链互通，以及硬件安全、响应式布局与验证边界。

## Requirements

### Requirement: CoffeeHub v1 Bidirectional Sync and Freeze-Paused Aging Parity
当付费原生私有域共享容器激活且处于 `.live` 空闲态时，系统 SHALL 通过 `coffee-hub/v1/` 双向同步熟豆批次（1:1 映射 `batchId`，保留 `openHoyiBeanId`/`openedDateISO`/`lotCode`/`legacyBeanShelfId`）、防重扣账本、`brews/<brewId>.json`（仅余滴落定后一次写入）与 `brew_overlays.json`（含 `aiShortReview`、事后修改与 `brewDeletedAtMs`）。系统 MUST 落实冷冻暂停赏味期计时（`frozenSinceISO`/`accumulatedFrozenDays` 原子 `freezeState` 合并）、按 `BeanSyncLink` 自动首同步去重，且 MUST 通过双端黄金夹具校验。

#### Scenario: Two-device CoffeeHub golden merge converges without double deduction or freeze tearing
- **WHEN** `CoffeeHubBridgeEngine` 导入包含并发字段编辑、原子 `freezeState` 解冻、软删除墓碑、重复 `shot-dose:` 流水与 `brewDeletedAtMs` 的 `two_device_merge_golden.json`
- **THEN** 合并结果 SHALL 与黄金期望 100% 一致，有效养豆天数按冷冻暂停公式计算，已删豆与已删杯绝不复活，重复扣豆事件被幂等忽略且余额保持 `>= 0g`

#### Scenario: Active extraction or Mock sandbox blocks CoffeeHub bridge disk I/O
- **WHEN** 咖啡机处于萃取/余滴结算中（`isShotActiveOrUnsettled == true`）或处于 `.mock` 沙盒模式
- **THEN** 桥接引擎 MUST 暂停全部 `coffee-hub/v1/` 读写且绝不修改 BLE 控机安全门禁与固件 `1.1.3`–`1.1.6` 权限

### Requirement: Opt-In Shared iCloud Keychain AI Credentials and Grant v2 Invalidation
系统 SHALL 默认保持开源版「本机独立非同步钥匙串」行为不变；仅当构建配置提供共享 Keychain Access Group 且用户在设置中显式开启「跨设备共享 AI 服务商」时，方读写共享可同步钥匙串（`coffeehub.ai.keys.v1`，`kSecAttrSynchronizable = true`）。首次开启发现同 `profileId` 冲突时 MUST 弹窗请用户逐项确认绝不静默覆写；关闭开关 MUST 拷贝回本机私有槽并绝不删除共享组 Key；同步感知远端 `keyRevision` 或 `baseURL` 变化时 MUST 轮转本地 `credentialEpoch` 使自动三行点评 Grant v2 自动失效。

#### Scenario: Remote keyRevision change invalidates OpenHOYI ShotReview Grant v2
- **WHEN** 另一端在 `coffee-hub/v1/` 更新某 Profile 的 `keyRevision` 或 `baseURL` 并被 `OpenHOYI` 同步感知
- **THEN** `AiKeyStore` SHALL 自动轮转该 Profile 的本地 `credentialEpoch`，使既有的自动三行点评与视觉自动点评 Grant v2 失效并要求重新授权

#### Scenario: Disabling shared AI Keychain preserves shared credentials for sibling app
- **WHEN** 用户在 `OpenHOYI` 设置中关闭「跨设备共享 AI 服务商」
- **THEN** 系统 SHALL 将当前生效密钥复制到本机私有非同步钥匙串槽并脱离共享组，且 MUST 保留共享组中的密钥不被删除，同时始终禁止删除内置 `deepseek-official`

### Requirement: RoastSee and Kaffelogic Readonly Display, HOYI.AI Context, and Deep Links
系统 SHALL 在豆档详情页以只读卡片展示从 `coffee-hub/v1/` 同步的 RoastSee Fusion 物性指标（豆表/粉表 Agtron、Δ色差、含水率、密度、水活度）与 Kaffelogic 自烘摘要，并将同口径字段注入 `DomainReadOnlyQuery` 与 `HOYI.AI` 提示词上下文。系统 SHALL 支持 `openhoyi://brew?beanId=<id>` 在导航未锁定时预选对应熟豆并跳至主控页（萃取中绝不打断或触发自动启泵），并支持从豆档详情跳转 `beanhub://bean/<id>`。

#### Scenario: HOYI.AI reads synced lab and roast metrics with exact serializer keys
- **WHEN** 某熟豆存在同步而来的 RoastSee Fusion 检测与 Kaffelogic 自烘记录，且 `HOYI.AI` 查询豆仓详情
- **THEN** `DomainReadOnlyQuery` SHALL 输出与提示词契约 1:1 一致的物性与自烘键名，并将最新粉/豆表 Agtron 回填兼容只读展示

#### Scenario: Incoming openhoyi://brew deep link preselects bean safely without triggering pump
- **WHEN** `OpenHOYI` 收到 `openhoyi://brew?beanId=<lotId>`，分别在空闲态与萃取锁定态执行路由
- **THEN** 空闲态 SHALL 选中对应熟豆并切换到主控准备态且严禁自动启动萃取；萃取中 MUST 保持导航与控机锁定不被打断

### Requirement: Public Repo Isolation, Universal Responsiveness, and Verification Boundaries
公开仓 MUST 将私人 `DEVELOPMENT_TEAM`、共享容器 ID、App Group 与 Keychain Group 严格隔离在被 `.gitignore` 排除的 `Config/LocalSigning.xcconfig` 中（仅提交 `.example`），且零新增第三方依赖或破坏 23 组 Android 备份。新增 UI MUST 适配 iPad 横屏与 iPhone 18 Pro Max 竖/横屏安全区、触控区 `>= 48×48pt`、浅层 `.hoyiTypeBoundary()`（Release `arm64` 栈审 `MAX_DEMANGLED < 12,000`）并严禁 `GeometryReader` 高度分支；交付报告 MUST 如实区分单测/黄金夹具/Mock 双模拟器与待付费账号真机实网验收。

#### Scenario: Public safety, strict OpenSpec, and dual-simulator gates pass without local signing file
- **WHEN** 在无本地 `Config/LocalSigning.xcconfig` 的公开仓环境中运行全量 `swift test`、双模拟器定向 UI 测试、栈深度审计与公开安全审计
- **THEN** 所有单测（含黄金夹具与本地目录模拟桥接）、构建与安全审计 SHALL 0 报错通过，且 `Info.plist` 与 `.example` 模板不含任何真实个人 Team ID 或密钥
