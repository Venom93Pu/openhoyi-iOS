# OpenHOYI iOS / iPadOS M5 扩展能力总架构设计（上游同步 + HOYI.AI + 局域网生态）

> **文档状态**：已通过独立总设计评审并获用户拍板批准（采用 **方案 A：M5a → M5b → M5c 顺序交付**）  
> **参考上游基线**：只读参考仓 `../openhoyi`（环境变量 `OPENHOYI_UPSTREAM`，对应 `boolean93/openhoyi` `develop` 提交 `c7e69e8`，相对本仓初始参考基线 `2a59412` 新增 10 个已合并 PR，并纳入 PR `#378` 可切换曲线平滑算法；**严禁向 `boolean93/openhoyi` 提交或推送**）  
> **工程基线**：纯 Swift 6 严格并发 / SwiftUI 单 Target Universal 仓库（`TARGETED_DEVICE_FAMILY = "1,2"`，iPad 11" 横屏主力桌面中控 + iPhone 18 Pro Max / 标准 iPhone 全适配，个人免费 Apple ID 自签仅占 1 个 App ID）  
> **首期落地规划**：M5a OpenSpec 变更 `openspec/changes/m5a-upstream-sync-and-domain-bridge/` 与实施计划 `docs/superpowers/plans/2026-12-30-m5a-upstream-sync-and-domain-bridge.md`

---

## 0. 已拍板产品决策与明确排除项

### 0.1 已锁定的 6 项核心决策（用户终审拍板）

| # | 决策议题 | 最终拍板方案 |
|---|---|---|
| **1** | **交付节奏** | **方案 A（顺序分里程碑交付）**：**M5a**（上游 10 PR 增量同步 + 可切换 `#378` 平滑 + 共享 `HoyiData/DomainBridge/`）→ **M5b**（纯 Swift 6 `HoyiAI` + 对话与自动点评 UI）→ **M5c**（纯 `Network.framework` `HoyiNetwork` + `DeviceHub` 双组与审批箱），每阶段独立通过 OpenSpec、单测、模拟器与 Release 栈审计门禁。 |
| **2** | **上游 PR `#378`（`1€ Filter` 曲线自适应平滑）** | **做成设置页可切换开关（默认开启 `true`）**：严格纯展示层（不改动原始遥测、TSV/CSV、12 列 AI/MCP 采样、到重停液或防洗头扣豆）；开关复用既有 `PreferenceGroup.chartDisplay` 可选键 `"adaptive_smoothing"`（零破坏 Android 23 组兼容），落位于 `AppSettingsM1View` 左栏底部（`fontSizeCard` 后）保证双栏 UITest 0 回归。 |
| **3** | **Mock 模式下 HOYI.AI 联网边界** | **默认全离线 4 协议演示引擎（`AiMockDemoEngine`）**：物理不读取 Live Keychain、0 API 费用，支持离线切换演示 DeepSeek / OpenAI 兼容 / Claude 原生 / Gemini 原生 4 类 Provider 形态，完整走通模拟 SSE 流式思考、15/16 工具进度、4 类草稿进入 Mock 原生编辑器保存、DeepSeek 云端 OCR 确认条与本地离线提取对比以及合成 3 行自动单杯点评。 |
| **4** | **导航入口形态（保持 6 项顶层不变式）** | 顶层保持既有 6 项主导航（`BREW / CURVES / HISTORY / BEANS / SCALE / SETTINGS`）：现有 `.scale`（设备）Tab 升级为双组 `DeviceHubWorkbenchView`（含待审外部提案暖金角标，保留设置页顶部快捷入口）；HOYI.AI 由首页、曲线、豆仓、历史详情（带精确 `shotId`）与设置页唤起大画幅双栏 Sheet 工作台（顶栏支持 Provider + Model 快速切换与多 Profile 管理）。 |
| **5** | **HOYI.AI 多 Provider 架构、文档提取与局域网前台防熄屏** | ① **拍板方案 3（四协议原生多 Provider，零第三方网络 SDK）**：内置 `deepseekOfficial`（默认，100% 对齐上游）、`openAICompatible`（OpenAI / OpenRouter / 硅基流动 / 阿里百炼 / Kimi / 智谱 / 局域网 Ollama-LM Studio + 自定义）、`anthropicNative`（Claude Messages SSE）与 `geminiNative`（GenerateContent SSE，Key 严禁入 URL query 仅走 `x-goog-api-key` 头）；② 文档（PDF/DOCX/PPTX）：`deepseekOfficial` 保留付费确认 `/v1/tools/ocr`（`/files` 受控隔离默认不开放聊天上传），其余 3 类 Provider（及免费本地模式）使用原生离线 `LocalDocumentTextExtractor`（`PDFKit` + `Vision` + 纯 Swift ZIP/XML）；③ 当「保持屏幕常亮」总开关开启且 BeanShelf 或 Open MCP 运行中时，自动计入前台防熄屏条件。 |
| **6** | **局域网设备展示名与 `open_mcp_service` 备份** | ① 针对 iOS 16+ 泛化设备名，在工作台提供本机非备份「局域网展示名」别名（默认 `OpenHOYI iPad` / `OpenHOYI iPhone`）；② `open_mcp_service` 开关不纳入跨设备备份（防恢复到新机时在零授权客户端下误开监听），`beanshelf_sync_prefs` 按上游保留纳入备份。 |

### 0.2 明确排除项（0 妥协红线）
1. **严禁接入任何第三方遥测/埋点**：彻底剔除上游 `#376` 中的腾讯云 RUM / TDEM SDK、`OpenHoyiAnalytics`、`BrewAnalyticsSessionTracker`、`CurveImportFailureTracker`、`rum_pull_for_ai.py` 及相关统计上报，仅吸收其纯本地配方粘贴导入解析加固。
2. **明确排除方向 4（Supvan BLE 标签打印 & AirPrint / ESC-POS 萃取小票）**：豆仓详情页眉仅留「编辑」图标按钮、`DeviceHub` 双组目录仅含「设备（咖啡机/电子秤）」+「局域网联动（豆仓同步/开放 MCP）」，全应用零废弃打印机 UI 占位；仅在 `AppBackupSpec` 保留打印偏好白名单透传兼容 Android ZIP 备份，且在 Open MCP `disconnect_device` 对 `label_printer`/`receipt_printer` 返回安全幂等空操作；实施期同步移除 `Config/Info.plist` 蓝牙用途文案中的 `"and label printer"` 残留描述。
3. **硬件安全与单 Target 自签红线绝不降级**：固件 `1.1.3`–`1.1.6` 白名单、`0xBFFF` 告警掩码（仅 `C16` 非阻断）、GATT 写回调≠设备执行、`UNKNOWN` 禁自动重发控制写、`F_FULLFSYNC` marker-first 屏障、`0x40`/`0x80` 与 `0x83` 遥测隔离、单 Target 无 Extension/CloudKit/Associated Domains/Multicast Entitlement 全部保持 100% 守恒。

---

## 1. 总体模块拓扑、共享地基与沙盒/备份边界

### 1.1 全量 SwiftPM 分层架构与 `HoyiData/DomainBridge/` 单一事实源

为彻底消除 `HoyiAI`（方向 2）与 `HoyiNetwork`（方向 3）之间的循环或重复实现，将两者共同依赖的只读领域投影、12 列萃取采样投影、4 类草稿提案模型与防 ABA 修订校验器、一次性原生编辑器草稿令牌、以及自动单杯点评账本持久化，统一下沉至 **`Sources/HoyiData/DomainBridge/`**。`HoyiAI` 与 `HoyiNetwork` 并列依赖 `HoyiData`，**彼此零编译耦合**。

```mermaid
flowchart TD
    App["HoyiApp (单 Target Universal SwiftUI)\nTARGETED_DEVICE_FAMILY = 1,2"]
    App --> BLE["HoyiBluetooth\n(CoreBluetooth + LiveRuntimeBridge)"]
    App --> Pres["HoyiPresentation\n(主题 / 6+1曲线 / 1€平滑 / 恢复展示策略)"]
    App --> AI["HoyiAI (M5b 纯 Swift 6)\n四协议原生多 Provider SSE / 双轨 OCR / 200k压缩 / 15·16工具 / 自动点评"]
    App --> Net["HoyiNetwork (M5c 纯 Swift 6)\nNetwork.framework Bonjour + BeanShelf + Open MCP"]
    App --> Data["HoyiData"]
    App --> Session["HoyiSession"]
    App --> Diag["HoyiDiagnostics"]

    BLE --> Session
    BLE --> Diag
    Pres --> Data
    Pres --> Session
    AI --> Data
    AI --> Session
    AI --> Proto["HoyiProtocol"]
    AI --> Diag
    Net --> Data
    Net --> Session
    Net --> Proto
    Net --> Diag
    Data --> Proto
    Data --> Session
    Session --> Proto

    subgraph DomainBridge["Sources/HoyiData/DomainBridge/（M5a 落地，M5b/M5c 共用单一事实源）"]
        DB1["DomainReadOnlyQuery & ExtractionSamplesProjection (固定 12 列)"]
        DB2["DomainProposalModels / DomainCurveProposalValidator / DomainActionProposalValidator"]
        DB3["DomainEditorDraftTokens (revision/baseline 防 ABA + invalidateAll)"]
        DB4["ShotReviewAttemptsStore (files/ai_automatic_shot_review_attempts_v1.json)"]
    end
```

### 1.2 沙盒物理隔离、Keychain 凭证边界与 23 组跨端备份契约

- **物理目录隔离（`StorageSandbox`）**：
  - Live 运行态位于 `Application Support/OpenHoyi/live/`，Mock 沙盒位于 `Application Support/OpenHoyi/mock-sandbox/`；新增两个 `0700` + `URLResourceValues.isExcludedFromBackup = true` 非备份隔离目录并纳入 `StorageSandbox.allSubdirectories`：
    - `aiDirectory`（`<root>/ai/`）：存放多 Provider 非敏感 Profile 配置 `provider_profiles_v1.json`（绝不含 Key，**不增第 24 组备份偏好**）、加密会话 `session/ai_current_session_v1`、附件加密仓 `attachments/v1/`、私有图片仓 `attachments/images_v2/` 与非敏感用量计数 `ai-usage-v1.json`。
    - `networkDirectory`（`<root>/network/`）：存放 Open MCP 本地运行态 `open_mcp_events_v1.json`、`open_mcp_proposals_v1.json`、`open_mcp_audit_v1.json`。
- **纯 Keychain 凭证隔离（零磁盘明文副本、零 iCloud 同步、零备份）**：
  - `.live` 模式统一使用 `KeychainCredentialVault(service: "io.openhoyi.ipad.live")`（强制 `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` + `kSecAttrSynchronizable = false`），独占承载：咖啡机 6 位密码、按 Profile 隔离的 AI Provider API Key 槽位（`deepseek.api_key.v1` 及 `ai.provider.<profileId>.api_key.v1`）、AI 会话与附件主密钥、自动单杯点评 Keychain Grant、BeanShelf `serverId`/HMAC `authToken`、以及 Open MCP `serverId`/客户端与 Bearer SHA-256 哈希。
  - `.mock` 模式统一使用内存隔离 `InMemoryCredentialVault()`，绝不读取或写入 Live Keychain。
- **23 组跨端 ZIP 备份双向兼容（`AppBackupSpec`）**：
  - **`coreFiles`（11 项，全部 100% 与 Android 字节级对齐）**：含经核实权威文件名的 **`files/ai_automatic_shot_review_attempts_v1.json`** 与 **`files/bean_sync_links_v1.json`**（Schema 1 + `CanonicalJSONChecksum` SHA-256），均由 `PassthroughDocumentValidator` 与对应存储 actor 双向对齐。
  - **`PreferenceGroup`（22 → 23 组）**：新增 `defaultBean = "default_bean"`（仅在非空时写出 `prefs/default_bean.json` 兼顾早于 `#373` 的旧版 Android，且永不写入 BeanShelf 同步）；`chartDisplay`（`prefs/chart_display.json`）复用可选布尔键 `"adaptive_smoothing"`，不新增第 24 组；`aiReasoning`（`prefs/ai_reasoning.json`）与 `beanshelfSyncPrefs` 保持双向兼容。
  - **严格排除列表（`excludedArtifacts`）**：本机 BLE 设备记忆 `"devices"`、`"ai/"`、`"network/"`、全部 Keychain 凭证、`ai_credentials_v1`、`ai_automatic_shot_review_setting_v1`、`ai_consent`、`ai-usage-v1.json`、`ai_sessions_v1.enc`、`beanshelf_sync_secrets*`、`open_mcp_clients_v1.json`、`open_mcp_proposals/audit/events_v1.json`、`open_mcp_service`、`lan_device_identity`、`recovery/`、`traces/`、`crashes/`。
- **备份导出/恢复并发互斥屏障（跨模块安全红线）**：
  - 导出备份门禁：`AppShellStore.isDeviceBusyForBackup`（即 `AppBackupEngine.isDeviceOperationActive`）必须纳入 `lanCoordinator.hasInFlightWriteTransaction`（在途 BeanShelf `syncTxLock` 或 MCP 写）。
  - 恢复备份三步原子门禁（执行 `AppBackupEngine.restoreBackup` 之前）：
    1. **停服与取消**：调用 `lanCoordinator.suspendForBackupRestore()`（拒绝新写入、排空在途 `syncTxLock`/MCP 写、发 SSE `: server-reloading-backup\n\n` 并停毁全部 `NWListener`/Bonjour）与 `aiCoordinator.prepareForBackupRestore()`（取消全部在途自动单杯点评与对话/OCR 请求）；
    2. **草稿作废**：调用 `DomainEditorDraftTokens.invalidateAll()`、`AiProposalSessionCoordinators.cancelAll()` 与 `CompletionShotReview.invalidate()`，确保恢复前未确认提案绝不覆写恢复后新库；
    3. **恢复后重载**：原子替换完成后，依次重载全部核心存储（含 `ShotReviewAttemptsStore`、`BeanSyncLinkStore`、`DefaultBeanPreferenceStore`、`PreferenceGroup.aiReasoning`、`chartDisplay.adaptive_smoothing`），校验待审审批箱过期提案，再按前台状态调用 `lanCoordinator.resumeAfterBackupRestore()`。

---

## 2. 方向 1：上游增量同步（10 PR）与可切换 `1€ Filter` 平滑（M5a）

### 2.1 上游 PR 对齐矩阵

| 上游 PR | 合并提交 | 核心能力与 iOS 落点 | 同步范围 |
|---|---|---|---|
| `#370` | `357817e` | `0x60` 活跃闷蒸分类、空白 `0xFF` 周计划识别、只读 `0x01` 刷新（3.5s 宽限 / 15s 冷却）、被动萃取残留清零 | 全量同步（`HoyiSession` / `HoyiBluetooth`） |
| `#367` | `efa44b4` | 自然口语恢复横幅/灵动岛文案、统一「关闭提醒」、去步骤行、宽屏右上角 `76pt` 避让、物理拨杆预热交接 | 全量同步（`HoyiSession` / `HoyiBluetooth` / `HoyiPresentation` / `HoyiApp`） |
| `#371` | `bc849aa` | 静默 4 类非安全写提醒（`SETTING`/`CUP_RESET`/`SLEEP_SCHEDULE`/`SLEEP_NOW`）并防隐形死锁 | 全量同步（`HoyiSession` / `HoyiBluetooth` / `HoyiPresentation` / `HoyiApp`） |
| `#375` | `9fd7ae7` | 非安全静默后补齐普通设置与休眠在途并发互斥，严防写入穿透 | 全量同步（安全红线必选） |
| `#372` | `c6503d5` | 咖啡机实测注水流速 `WATER_FLOW`（天青 `mL/s`）、6 曲线选择器、右侧共享流速轴（零新增列）、双杯对比对齐 | 全量同步（`HoyiData` / `HoyiPresentation` / `HoyiApp`） |
| `#379` | `c7e69e8` | 左拨杆手动开度黑白实线曲线、`ShotHistoryStore` 条件 `v5`（10 列）、180ms 跟随胶囊、Studio 顶栏去噪与竖屏底栏收起、Mock 30s 模拟 | 全量同步（`HoyiSession` / `HoyiData` / `HoyiPresentation` / `HoyiBluetooth` / `HoyiApp`） |
| `#373` | `104ec25` | 持久化默认萃取豆（3 层优先级、自动续袋、全渠道自动带入/扣豆、尾袋保护、`PreferenceGroup` 22→23） | 全量同步（`HoyiData` / `HoyiBluetooth` / `HoyiApp`） |
| `#377` | `61e9f0a` | 默认豆 Studio v2.1 去绿黑白化、物理拨杆防洗头扣豆收紧、`BrewJournalStore` 条件 `v6`（`slot`）与零二进制变更流水来源归因 | 全量同步（`HoyiData` / `HoyiPresentation` / `HoyiApp`） |
| `#374` | `b7d5fb2` | 豆仓详情 3 层 Bento、纯派生 `BeanCupEstimate` 双 5×7 点阵杯数（4×7 `<` 字形与暖金高亮）、建豆预览与总览杯数 | 全量同步（**剔除打印按钮**） |
| `#376` | `2b34715` | 配方粘贴导入加固（零宽字符、中文无空格链接、`?d=`/`?c=`、Markdown 代码块、裸码、xBloom `#/?id=` 与 `+` 号保留） | **仅吸收导入解析加固；严禁接入 RUM/TDEM** |
| `#378` | PR `03f47f91` | `1€ Filter` 实时展示平滑 + 连续萃取 `<=1500ms` 展示桥接 + 静态零相位高斯平滑 + 设置页左栏可切换开关（默认开） | **全量吸收（纯展示层开关）** |

### 2.2 安全状态机、被动拨杆接线与并发互斥（`#370/#367/#371/#375`）

1. **`HoyiSession` 策略补齐**：
   - `MachineWriteAutoClearPolicy.classifyExtractionFrame(valveOpen:brewWait:)`：将 `0x60`（`valveOpen && brewWait` 活跃闷蒸）归类为 `.extractionActive`，`0x20`（`!valveOpen && brewWait`）归类为 `.extractionBrewWait`，`0x00` 关阀尾帧忽略；新增 `shouldRequestRecoveryReadback(_:)`（仅限 `setting/cupReset/sleepSchedule`，满足 `3.5s` 宽限与 `15s` 冷却，仅发只读 `0x01`，绝不重发控制帧）。
   - `SleepScheduleFreshness.hasLiveReadbackPair(...)`：支持识别原厂空白 `0xFF` 未配置周计划 EEPROM 触发同机自动清除。
   - `MachineRecoveryWarningPolicy`：`isQuietNonSafety` 仅对 `.setting`/`.cupReset`/`.sleepSchedule`/`.sleepNow` 为真；`warningKind` 过滤 4 类静默项与已消费/正常预热中的 `.brewWait`，**100% 保留 5 类真故障**：硬件阻断告警（`0xBFFF`）、萃取/停水未确认（`SHOT`/`SPLIT`）、未消费预热断连（`BREW_WAIT`）、下行控制无响应（`downlinkControlUnresponsive`）与损坏持久化记录（`Kind.unknown`）。
   - `PassiveRecoveryResolution.nextManualSafetyKey`：被动萃取正常结束并成功清屏障后同步清零残留 `manualSafety` 提示；`AutomaticConnectionGate` 对空闲残留的 4 类非安全写豁免自动重连阻断（在途写仍严格阻断）。
2. **`LiveRuntimeBridge`（`@HoyiSessionActor`）关键接线与 `#375` 三道并发互斥防线**：
   - **补齐 `PassiveShotDetector` 与 `PassiveScaleTareController` 接线**：实接真实 BLE `0x80` 帧流，向快照投影真实 `manualShotActive` 与 `rightLeverAutoActive`（仅 `slot == 9`）；物理拨杆启动时若处于预热态立即执行 `consumeActivePreheatForPassiveShot` 完成无误报交接，结束时清屏障与 `manualSafety`。
   - **防线 1 — `writeSetting` / 锅炉调温互斥**：`canSupersedeWaitingTemperature` **严格仅允许温度覆盖处于 `waitingReadback` 的在途温度写**，绝不允许普通设置在途写绕过互斥或触发 `clearQuietNonSafetyRecoveryIfIdle`；`!canSupersedeWaitingTemperature` 分支内先验安全硬阻断、紧接强制拦截 `settingsTracker ∈ {.writing, .waitingReadback}` 与全部兄弟 tracker 忙态，最后才可清理空闲非安全残留。
   - **防线 2 — `enterSleep` / `dispatchSleepNow` 互斥**：`enterSleep` 传入真实 `self.manualShotActive` 并拦截活跃萃取；`dispatchSleepNow` 在调用 `clearQuietNonSafetyRecoveryIfIdle("enter_sleep_now")` 前显式验证 `!shotRecovery.pending && !hasBlockingMachineWriteRecovery && !manualShotActive && !brewPreparation.active` 及全部 4 类非安全 tracker 非忙态。同时暴露未经 `#371` UI 过滤的原始安全快照及 `enterSleepForMcp(cancelPreheatFirst: false, allowSilentRecoveryClear: false)` 供 M5c Open MCP 专用。
   - **防线 3 — `clearQuietNonSafetyRecoveryIfIdle` 兜底**：任一非安全 tracker 处于在途忙态或 `ongoingMachineWrite == true` 时直接返回绝不误清；仅在确认空闲残留时清磁盘并记诊断 `<prefix>.recovery_quiet_superseded`。
   - **纯左拨杆 `observeOnly` 禁止显示 BLE 急停按钮（硬件安全红线）**：纯物理左拨杆手动萃取（`slot 6/7` 且 `!rightLeverAutoActive`）由机械阀物理控水，App 无法经 BLE 关阀。`ExtractionView` 仅在 App 主动萃取或右拨杆自动（`slot 9`）时展示红色 BLE 急停钮；纯左拨杆态彻底隐藏红色急停钮（iPad 展示诚实黑白观测条「归位物理左拨杆立即关阀 · App 仅实时观测与记录」，iPhone 竖屏 Studio 模式按 `ExtractionActionDockPolicy` 收起底栏）。

### 2.3 6 曲线共享流速轴、左拨杆开度与可切换 `1€ Filter` 平滑（`#372/#379/#378`）

1. **6+1 曲线体系与共享右侧流速轴（`#372/#379`）**：
   - `LiveChartMetric` 覆盖 6 项常规指标（`PRESSURE`、`WATER`、`WATER_FLOW`、`FLOW`、`TEMPERATURE`、`YIELD`，存 `PreferenceGroup.chartSeries` 键 `visible`，默认 4 项开启）+ 动态第 7 项 `.leverOpening`（独立布尔键 `lever_opening_visible`，默认 `true`，仅在左拨杆手动态或含拨杆历史中呈现为 `曲线 N/7`）。
   - `SharedFlowAxis` 四态（`.none` / `.waterOnly` / `.cupOnly` / `.dual`）：`WATER_FLOW`（咖啡机注水流速，天青 `mL/s`）与 `FLOW`（电子秤出液流速，松绿 `g/s`）合用右侧单根流速轴（固定 `0–5` 步长 `1`，0 新增轴列）；双流速同屏非焦点时抑制底面积渐变，底部合槽读数块点击按 `WATER_FLOW → FLOW → nil` 循环切换焦点。
   - `ManualLeverOpening.extractPercent(_:)` 严格限定 `slot ∈ {6, 7} && valveOpen && !brewWait && (0...100).contains(manualStageRaw)`；画布以 `2pt` 纯黑白实线（浅 `#1C1C21` / 深 `#EEEEF4`，88% 透明，无底雾、无独立 Y 轴、全高归一化）+ 180ms 二次缓出黑白跟随胶囊 `拨杆 XX%` 渲染。
   - **`ShotHistoryStore` 条件升版 `v5`（10 列）**：仅当存在 `leverOpeningPercent != nil` 时写 `# openhoyi-shot-points-v5`（10 列），否则保持 `v3`/`v4` 零膨胀；旧 `v1..v4` 文件与 SHA-256 绑定 sidecar 100% 零破坏读取；`DomainBridge/ExtractionSamplesProjection` 严格维持既有 12 列线协议不受第 10 列影响；Mock 模式内置 30s 模拟左拨杆曲线（`slot 7`、`0x40`）走真实 `PassiveShotDetector`。
2. **可切换纯展示层 `1€ Filter` 曲线自适应平滑（`#378`）**：
   - **纯展示层硬红线**：在 `Sources/HoyiPresentation/Chart/OneEuroChartDisplaySmoother.swift` 定义 `ChartDisplaySmoothingPolicy` 双实现（`OneEuroChartDisplaySmoother` 开 / `RawChartDisplaySmoother` 关）。**无论开关状态如何，严禁修改原始遥测帧、`ShotHistoryStore` TSV、CSV 导出、12 列 AI/MCP 采样、非流速实时数字读数、`ExtractionController` 到重停液判定或 `RealExtractionClassifier` 防洗头扣豆；左拨杆 `.leverOpening` 不经 1€/高斯滤波**。
   - **开启态算法参数（核自上游 PR `#378` HEAD `03f47f91`）**：
     - 实时 `FLOW`：因果重量尖刺拦截（`base=0.22g, slope=0.75 g/s, minTol=0.35g, clampRatio=0.20`，双帧确认真阶跃）→ `0.75s` RWLS（`slack=50ms, minSpan=250ms, maxGap=1500ms, recencyDecay=0.65`）→ 1€ Filter（`fc_min=0.20Hz, beta=0.90, dCutoff=0.50Hz`），**100% 严格前缀不变性**，去皮跌落/`>1500ms` 断帧/`brewing==false` 完全复位；
     - 实时 `WATER_FLOW`：5Hz（`dt<=400ms`）非对称单点/霍尔丢脉冲拦截（`upPass=4.2/s`, `downPass=3.8/s`）→ 1€ Filter（`fc_min=0.35Hz, beta=0.90, dCutoff=0.70Hz`）→ 连续 2 帧 `0` 或 `<0.05` 瞬时归零，100% 前缀不变；
     - 实时 `PRESSURE`：绘制层极轻 1€ Filter（`fc_min=0.80Hz, beta=1.00, dCutoff=1.00Hz`），不改数字读数与 Y 轴范围；
     - 实时因果抽稀与短断帧展示桥接：5Hz 过密稳态段因果抽稀保留首尾与拐点（0 ms 末点滞后）；仅 `FLOW`/`WATER_FLOW` 在连续萃取期 `<=1500ms` 瞬时丢帧展示层桥接（`1501ms` 及任何 `brewing==false` 暂停边界严格断开）；
     - 静态历史/双杯对比/海报分享卡：3 点条件 Hampel 去尖刺 → 奇对称反射时间域零相位高斯滤波（`sigma`：流速 `260ms`/压力 `180ms`/温度 `300ms`/累计量 `160ms`，**0.0 ms 零相位偏移**）→ 5Hz 高密度保极值 RDP 抽稀 → 单调三次贝塞尔。
   - **持久化与设置页落位**：默认开启（`true`），复用 `PreferenceGroup.chartDisplay`（`prefs/chart_display.json`）可选键 `"adaptive_smoothing"`；落位于 `AppSettingsM1View` **左栏最底部（`fontSizeCard` 之后）**独立分组 `chartDisplayCard`（`settings_chart_display_section` / `settings_chart_smoothing_toggle`，标题 `图表显示` → `曲线自适应平滑` / `Adaptive curve smoothing`，图标 `waveform.path.ecg`，`.hoyiTypeBoundary()`，0 双栏 UITest 回归）。

### 2.4 默认萃取豆、防洗头扣豆与 3 层 Bento 豆仓（`#373/#377/#374`）

1. **持久化默认豆（`#373`）**：`DefaultBeanPreferenceStore` 读写第 23 组 `PreferenceGroup.defaultBean`（`bean_id`/`preferred_batch_id`/`dose_mg`），`skipNextShot` 仅驻内存态；`DefaultBeanResolver` 严格 3 层优先级（本杯临时换豆 > 本杯跳过 > 常驻默认豆自动续袋）；`DefaultBeanShotBinder` 覆盖 App/快捷直萃/物理拨杆全渠道自动带入与幂等扣库（`"shot-dose:<shotId>"`），永不阻断萃取、绝不覆盖当前选中曲线、尾袋清仓不改默认粉量记忆。
2. **防洗冲煮头阈值收紧与流水归因（`#377`）**：`RealExtractionClassifier` 将物理拨杆有效时长由 `12s` 提至 `15s`、全量强制压力门禁（峰值 `>=2.5 bar` + 持续 `>=2.0 bar` 达 `3s`）、增加流量计低阻高流交叉拦截（`>=4.5 mL/s` 或 `>=45 mL @ <1.5 bar`）、估算液重改用末 3 点尾中位数 `tailMedian`，保留低压配方（`>=20s` 且 `15g`/`40mL`）与左手动慢注手冲（`>=25s`、`CONFIRMED >=15g`、`<=4.5 mL/s`）白名单，冲洗静默释放。`bean_inventory_v1.bin` **严格零改动**，`BrewJournalStore` 条件升版 `v6` 增可选 `slot: Int?`，`BeanLedgerReasonFormatter` 实现 `<曲线名> · 拨杆`（保尾截断）来源归因。
3. **3 层 Bento 豆仓与双点阵杯量（`#374`）**：`BeanCupEstimate` 纯派生 4 级参考粉量、防盘点倒挂总杯量、剩余整杯与 `<1` 杯态；`StudioDotMatrixView` 补齐 `4×7` `<` 字形并保真暖金墨水（`#C97A10`/`#F5B23E`）；豆仓详情重构为 3 层 Bento（页眉仅留「编辑」钮、Card 1 双点阵 `0pt` 基线齐平、Card 2 新鲜度+3 列齐平日期、Card 3 Studio 去绿默认豆开关+保尾归因流水）。
4. **配方粘贴导入加固（`#376`）与双语文案同步**：`CurveShareCodec` 支持零宽字符清洗、中文无空格链接、`?d=`/`?c=`、Markdown 代码块与裸码；`XBloomLinkParser` 扩展至 `128 KiB`、修复 `#/?ID=` 与 Base64 字面 `+` 号、`collective.xbloom*` 多语言路径；`CurveImportWorkbenchView` 跳过剪贴板空白项；通过 `python3 scripts/sync_upstream_assets.py --upstream "$OPENHOYI_UPSTREAM" --out .` 同步双语 XML。

---

## 3. 方向 2：HOYI.AI 四协议原生多 Provider 顾问与自动单杯点评（`HoyiAI`，M5b）

> **终审升级裁定（方案 3）**：零第三方 HTTP/LLM SDK，纯 Swift 6 建立统一内部规范层（`AiCanonicalTurnRequest` / `AiStreamEvent` / `AiToolCall` / `AiToolResult`）与 4 个原生线协议适配器，共享全部本地工具、4 类防 ABA 提案、200k 无损压缩与自动单杯点评。

### 3.1 四大原生线协议适配器、SSRF 防线与传输安全

全部 4 类协议强制共用 `URLSessionConfiguration.ephemeral`（禁缓存/Cookie/凭证库，`TLS 1.2+`）+ 自定义 `URLSessionTaskDelegate` 无条件执行 `willPerformHTTPRedirection -> nil` **禁止任意重定向**（防凭据随 `3xx` 泄漏）：

| # | 原生线协议适配器 | 端点与鉴权头 | SSE 帧与能力契约 | 超时与安全红线 |
|---|---|---|---|---|
| 1 | **`deepseekOfficial`**（默认，100% 对齐上游） | 硬编码 4 官方 HTTPS URL（不可自定义 Base URL）：`/chat/completions`、`/v1/tools/search`、`/v1/tools/ocr`、隔离 `/files`（默认不开放聊天）；`Authorization: Bearer` | `deepseek-flash`（视觉）/ `deepseek-v4-pro`（纯文本，禁 `GET /models` 探测与静默降级）；`thinking: enabled` + `reasoning_effort` + `safety_check: high`；严格单 `choice[0]` + `finish_reason` + `data: [DONE]`；独享 `web_search` 与付费确认 `/v1/tools/ocr` | 连接 `15s` / 读 `30s`；主聊 `120s` / 压缩 `60s` / 点评 `45s` / OCR `185s·195s`；请求/线流 `<=16 MiB`；响应 `<=1 MiB`（点评 `<=32 KiB`，OCR `<=2 MiB`） |
| 2 | **`openAICompatible`**（通用 OpenAI 兼容） | 预设：OpenAI 官方 / OpenRouter / 硅基流动 / 阿里百炼 / Kimi / 智谱 / 局域网 Ollama-LM Studio + 自定义；默认强制 `https://`；`Authorization: Bearer`（**仅** `openAICompatible && allowLocalNetworkHTTP == true` 且 Keychain 槽为空时完整省略 `Authorization` 头，绝不发空 `Bearer `，仍校 `revision` + `sendPermit()`） | 用户配置 `baseURL`、`modelId`、`supportsVision`、`supportsReasoningEffort`；标准 Chat Completions SSE（`tools`、`tool_calls` 连续分片拼装、兼容 `reasoning_content`/`reasoning`、`image_url` data URI、`finish_reason` + `[DONE]` 校验） | **ATS + SSRF 双防线**：`Config/Info.plist` 仅加 `NSAppTransportSecurity -> NSAllowsLocalNetworking = true`（**严禁** `NSAllowsArbitraryLoads`）；仅显式勾选「允许局域网 HTTP」时放行 `localhost`/`127.0.0.1`/`::1`/RFC1918/`.local`，严禁公网明文 HTTP 与 `169.254.169.254`/`fe80::/10` 等 link-local 元数据地址 |
| 3 | **`anthropicNative`**（Anthropic Claude Messages API） | 默认 `https://api.anthropic.com/v1/messages`（可选自定义 HTTPS Base URL）；请求头 `x-api-key` + `anthropic-version: 2023-06-01` | 完整状态机解析 `message_start` / `content_block_start`（`text`/`thinking`/`tool_use`）/ `content_block_delta`（`text_delta`/`thinking_delta`/`signature_delta`/`input_json_delta`）/ `content_block_stop` / `message_delta` / 强制 `message_stop`；`thinking` 预算映射自 `AiReasoningEffort`；`base64` 视觉块与 `tool_use`↔`tool_result` | 强制 `https://`（禁 LAN HTTP 豁免）；缺 `message_stop` 或遇 `error` 失败闭锁；`max_tokens` 截断返 `AiPartialCompletion` 零工具执行 |
| 4 | **`geminiNative`**（Google Gemini GenerateContent SSE） | 默认 `https://generativelanguage.googleapis.com/v1beta/models/<model>:streamGenerateContent?alt=sse`（可选自定义 HTTPS Base URL）；**API Key 严禁拼入 URL query，必须仅走 `x-goog-api-key` 头** | 解析 `candidates[0].content.parts`（`text`、`thought: true`、`functionCall`↔`functionResponse` 兼容有/无 `functionCall.id` 精确配对并原样回传 `thoughtSignature`、`inlineData` 图片、`usageMetadata`）与 `thinkingConfig` 映射自 `AiReasoningEffort` | 强制 `https://`；`model` 严校 `[A-Za-z0-9._-]{1,128}`；**无 `[DONE]` 哨兵**——须收到含有效 `candidates[0].finishReason` 的终结块后正常 HTTP EOF（提前 EOF 失败闭锁）；`promptFeedback.blockReason`/`SAFETY`/`RECITATION` 优先拒答；`MAX_TOKENS` 返 `AiPartialCompletion` 零工具执行 |

- **零 Key 与零原文泄漏（全协议一致）**：`AiKeyCodec` 校验 `8..512` 可见 ASCII；凭证明文仅在通过 `keyStillCurrent()` + `sendPermit()` 后注入请求头，临时缓冲 `memset_s` 擦除；HTTP `!=400` 读取 0 字节；仅 HTTP `400` 在 `<=2s` / `<=4096B` / JSON 嵌套 `<=16` 内做闭集枚举分类（`AiProviderReason` / `AiProviderParameter`）；敏感类型全脱敏 `CustomStringConvertible`；`AiDiagnosticRecorder` 仅向 `TraceStore` 写闭集事件。
- **有界控制与写前重试**：单轮 `<=16` 工具调用、`<=4` 搜索（仅 DeepSeek，可恢复 `search_budget_exhausted`）、`<=50` 模型请求（`104` 迭代步）、`120s` 总超时、`64,000` 可见答案字符、`512 KiB` 输入、`20,000` 行/`4,000,000` 字符总记录、`3 MiB`/`32,768` 协议消息、`32 MiB` 加密会话（写前检查 `hasTurnHeadroom`）。仅写前连接失败最多 5 次指数退避（1/2/4/8/16s），写开始或任意 HTTP 状态码永不重试（OCR/上传/自动点评零重试）。

### 3.2 多 Provider Profile 管理、思考档位、200k 无损压缩与 Epoch 瞬断
- **按 Profile 隔离的 Keychain 与零破坏 23 组备份**：多 Provider 非敏感 Profile 元数据（名称/协议/Base URL/Model ID/能力开关/激活 Profile/点评 Profile，**零 API Key**）落盘非备份目录 `<root>/ai/provider_profiles_v1.json`（`0700` + `isExcludedFromBackup = true`），**不增第 24 组 `PreferenceGroup`**，100% 保持 Android 23 组 ZIP 备份兼容；各 Profile API Key 独立存于 Keychain（`deepseek.api_key.v1` / `ai.provider.<profileId>.api_key.v1`），Mock 走内存 `InMemoryCredentialVault`。思考档位 `AiReasoningEffort`（`low`/`high`/`max`）存 `PreferenceGroup.aiReasoning`。
- **200k 自动单次无工具摘要压缩（`AiContextCompactor`）**：保守无词表估算 `32 + (ascii+1)/2 + nonAscii`（每图 `1024`，每文本/OCR `size+512`，取 `max(local, reportedInput+reportedOutput)`）；达 `>=min(200_000, profileWorkingBudget)` 或协议 `>=75%` 或内联图 `>=6 MiB` 时触发，优先保留最近 1 轮原文、超大历史工具 JSON（`>2048` 字符）占位省略回退，经**当前同 Provider/Model** 发起单次无工具请求（关闭思考、`max_tokens: 2048`、`60s` 超时），核验 `<=12,000` 字符并原子 checkpoint 落盘后继续；**压缩失败（`.compactFailed`）绝不静默截断/删除历史、绝不自动重试**。
- **解耦 `revision` 瞬断与按 Profile 独立的 `credentialEpoch` 隔离**：
  - **`revision: UInt64`（进程内单调取消号）**：普通切换激活 Provider/Model（如 `DeepSeek Flash ↔ V4 Pro`、`DeepSeek ↔ Claude`）、修改 `baseURL` 或改删任意 Profile Key 均递增 `revision`，即时取消一切在途 Chat/Compact/Search/OCR/Upload/AutoShotReview 请求并使待确认提案与票据失效，**普通切换不毁各槽加密会话也不误撤自动单杯点评授权**；
  - **按 Profile 独立的 `credentialEpoch` UUID**（存非备份 `ai_credentials_v1`，键 `epoch_<profileId>`，默认 DeepSeek 槽对齐 `"epoch"`）：**仅在保存/删除该 Profile 的 API Key 或修改其 `baseURL` 时**轮换该 Profile 专属 `credentialEpoch`，精确隔离该 Profile 下的加密会话槽、附件 AAD 与绑定该 Profile 的自动点评授权；旧密文缺主密钥时故障闭锁（须先 `preserveUnreadable()` 隔离归档并字节回读校验才允许新开对话）；Key 输入页只写不回显、切后台清空、剪贴板仅显式点击粘贴。

### 3.3 能力矩阵优雅降级、零直写 15/16 工具与 4 类防 ABA 草稿提案
全部只读查询与提案校验复用 **`Sources/HoyiData/DomainBridge/`**，**绝不向 `HoyiAI` 传入任何 BLE 或可写控制器**：
- **11 本地只读 + 1 UI 选卡 + 条件 `web_search`**：`current_status`、`machine_context`、`curves`（候选池 `<=100`）、`custom_curve_document`、`present_curve_cards`（`<=10`，`writes: false`，点「进入萃取页」不启停）、`bean_inventory`、`bean_detail`、`curve_sequences`、`curve_sequence_document`、`extraction_history`、`extraction_samples`（固定 12 列，守 `selectedHistoryId`/`authorizedShotId` 隔离）；**`web_search` 仅对 `deepseekOfficial` 声明并调用 `/v1/tools/search`（`<=4`/轮，公网 `http/https` 过滤），其余 3 类 Provider 自动不声明该工具，仍完整拥有 15 个本地工具**。
- **4 类草稿提案工具**（全 4 协议共享，单轮上限 `<=1` 曲线提案 + `<=2` 动作提案每域至多 1 张，总待确认 `<=2`，返回 `{"status":"awaiting_editor","saved":false}`，点击卡片经 `DomainEditorDraftTokens` 一次性内存令牌打开原生编辑器手动保存）：
  1. `propose_custom_curve`（`<=12 KiB`）：`create` / `replace` / `copy_from_factory` / **`transcribe_screenshot`**（重复键扫描 + `sourceAttachmentId ∈ availableImageIds` + 确定性 schema 3 映射 + 双秤态 `StartPolicy` 校验 + `CustomCurveStore.aiWriteSnapshot`/`saveAiConfirmed` 防 ABA）；
  2. `propose_bean_entry`（`<=16 KiB`）：`create_bean_batch` / `add_batch_to_bean` / `edit_bean_batch`（25 字段 `BeanEditSnapshot` 基线）/ `update_bean_flavor`，含 v3 档案与 `defaultCurveId` 真实存在核验；
  3. `propose_curve_sequence`（`<=24 KiB`）：`create` / `replace` / `copy_from_preset`，绑定 `CurveSequenceStore.revision` + `before`，`>2.0 bar` 标告警红通道风险警示；
  4. `propose_brew_review`（`<=16 KiB`）：精确 `shotId` + `selectedHistoryId` 隔离，7 字段 + `rating (1|3|5|null)`，绑定 `BrewJournalEntry.notes == before`。

### 3.4 多模态去 EXIF、双轨文档文字提取与多 Provider 自动单杯点评
- **多模态附件（`<=3` 个 / `<=20 MiB`，本地仓 `<=128` 项 / `<=64 MiB`）**：
  - 图片（JPEG/PNG/WebP + iOS HEIC/HEIF 转码）：仅在当前 Profile `supportsVision == true` 时启用，源 `<=20 MiB / 100 MP`，拒动图（APNG/动态 WebP/GIF），降采样 `<=3200px / 6 MP`，`ImageIO`/`CoreGraphics` **零保留 EXIF/GPS/IPTC/XMP**，二分 JPEG `<=1 MiB`；
  - 纯文本（`.txt/.md/.csv/.json`）：`<=128 KiB`，严格 UTF-8 拒控制/双向重写字符；
  - 文档（PDF/DOCX/PPTX `<=10 MiB`，拒 `.doc/.ppt`）：先做容器与 ZIP 炸弹校验落加密仓（零网络），随后按能力双轨提取正文（`<=1 MiB` 存 `OCR_TEXT`）：
    - **`deepseekOfficial` 云端 OCR**：底部呈现自然中文 **OCR 付费确认条**，确认后**先持久化 `.inFlight` 再发 `/v1/tools/ocr`**（通用名 `document.<ext>`），中断/超时/重启收敛 `.unknown` 严禁自动重发，`.incomplete` 阻止自动发送；
    - **其余 3 类 Provider（及免费本地模式）**：使用 Apple 原生离线 **`LocalDocumentTextExtractor`**（`PDFKit` 文本层 + 扫描页 `Vision` `VNRecognizeTextRequest` 中英文识别 + 纯 Swift ZIP/XML 提取 DOCX/PPTX，0 费用全离线完成）。
- **多 Provider 自动单杯点评（`AutomaticShotReview`）**：
  - **权威存储**：由 `HoyiData/DomainBridge/ShotReviewAttemptsStore` 原子读写 `files/ai_automatic_shot_review_attempts_v1.json`（`<=500` 条 / `<=2 MiB`，损坏故障闭锁，与 Android 100% 双向备份兼容）。
  - **双门控授权**：默认关闭；同时持久化非备份偏好 `prefs/ai_automatic_shot_review_setting_v1.json` 与 Keychain Grant `ai.auto_shot_review.grant.v1`，撤权双失败置 `revocationUnconfirmed` 常驻红警；Mock 模式强制禁用真实联网。
  - **触发与 3 行严格解析**：仅确认无中断 `ENDED` 且采样落盘后触发；无插值抽稀 `<=96` 实测点（绝不发笔记/豆名/粉重/曲线名/ID）；**发送前同步 `reserve(shotId)` 落盘 `PENDING` 永不重放**；使用当前激活 Provider/Model（DeepSeek 默认 `deepseek-flash`，可配置独立点评 Profile）发起单次无工具请求（关闭思考、`max_tokens: 350`、`45s`、`<=32 KiB`），严格解析 3 槽单行 JSON（`good`/`deviation`/`nextCup`，每行 `1..115`、合 `<=360` 字符不截断）；历史详情页内嵌 3 行点评卡片 + 「AI 深入分析本杯」（绑定精确 `shotId`），萃取页工具钮右上角 6pt 状态点（`0pt` 尺寸不变式）。

---

## 4. 方向 3：BeanShelf 同步与 Open MCP 服务端（`HoyiNetwork`，M5c）

### 4.1 原生 `Network.framework` 传输层与线协议身份解耦
- **零第三方库**：基于 `NWListener` + `NWConnection` + `NWListener.Service`（Bonjour）+ `NWPathMonitor`/`getifaddrs`；端口占用自动降级临时端口；精准识别本地网络权限拒绝（`EACCES`/`-65570`）并展示常驻引导卡。
- **严格限幅与独立 SSE 池**：请求头 `<=16 KiB`/`<=64` 条，请求体 BeanShelf `<=4 MiB` / MCP `<=2 MiB`，禁 `Transfer-Encoding`，单请求读超时 `15s`，短连接并发 `<=16`（处理槽 `<=4`）；Open MCP SSE 移交独立 `OpenMcpSseHub` actor（`<=8` 路并发、`64` 帧缓冲、遥测丢旧保新、业务溢出断连、被动读 EOF 实时感知、`25s` 心跳）。
- **线协议身份与个人自签 Bundle ID 解耦**（绝不读取 `Bundle.main.bundleIdentifier`）：
  - **Live**：`serverAppId = "io.openhoyi.mobile"`, `serverBuildType = "release"`，端口 **`19731`**（BeanShelf）/ **`19733`**（Open MCP）；
  - **Mock**：`serverAppId = "io.openhoyi.mobile.mock"`, `serverBuildType = "mock"`，端口 **`19732`** / **`19734`**；
  - 独立持久化随机 `serverId` 与本机非备份展示名别名（`lan_device_identity.alias`，默认 `OpenHOYI iPad`/`OpenHOYI iPhone`，UTF-8 截断 `<=32B`），支持多台 iPad/Android 平板同网共存。

### 4.2 BeanShelf 局域网同步（`_openhoyi-sync._tcp`）
- **9 端点全集**：`GET /v1/hello`、`POST /v1/pair/request`、`GET/POST /v1/pair/poll`（首轮一次性交接 256-bit Base64URL `authToken` 后即清）、`POST /v1/sync/session/begin`、`POST /v1/sync/reconcile-links`、`POST /v1/sync/beans`、`POST /v1/sync/ledger`、`POST /v1/sync/brews`、`POST /v1/sync/session/commit`。
- **安全与一致性**：6 位 PIN（`60s` TTL / `clientId`+`IP` 双维 5 错锁 `5m`）、`openhoyi://sync-pair?...` 纯白底托离线二维码、HMAC-SHA256 常量时间验签（5 行规范串 + ±300s 时钟偏移 + 4096 条 5m Nonce 防重放）、全局串行 `syncTxLock` actor；保留对称 P0 双重防重扣、先正后负 + `>=0g` 保底收敛、仅导已落账事件（绝不导备豆）、PR #327 补偿均温、历史回填（`deductedDoseMg=0`）与 `/commit` ACK 落盘；权威映射文件 **`files/bean_sync_links_v1.json`**（`BeanSyncLinkStore` 原子 `F_FULLFSYNC` + `CanonicalJSONChecksum`）100% 兼容 Android 备份；HMAC 密钥 `.live` 仅存 Keychain。

### 4.3 Open MCP 服务端（`_openhoyi-mcp._tcp`）与硬件安全门禁
- **协议与授权**：Streamable HTTP + SSE，协议 `2025-03-26`（兼容 `2025-06-18`/`2024-11-05`），支持 6 位 PIN/QR（`openhoyi://mcp-pair?...`）配对审批与手动生成一次性 Bearer Token `ohmcp_<48hex>`（`.live` 仅存 Keychain SHA-256 哈希常量时间比对）；最多 `16` 会话（`30m` 空闲 TTL）、`8` SSE、`<root>/network/open_mcp_events_v1.json` 200 条事件 `Last-Event-ID` 断点续传、`<root>/network/open_mcp_proposals_v1.json` 20 条审批箱、`<root>/network/open_mcp_audit_v1.json` 200 条审计日志。
- **2 个订阅资源**：`openhoyi://events`（8 类业务与告警事件）与 `openhoyi://telemetry/live`（~1Hz 节流，零订阅零开销）。
- **7 级最小权限 Scope（默认仅勾选 `read`，其余 6 项严禁隐式授予）**：`read`、`propose`、`write:notes`、`write:beans`、`write:curves`、`control:device`、`control:power`。
- **全量 26 工具（复用 `HoyiData/DomainBridge/`，严禁加热/启停萃取/急停/改机设）**：
  - 只读（13，归 `read` Scope）：`get_current_status`、`get_machine_context`、`list_extraction_history`、`get_extraction_samples`（12 列）、`get_shot_ai_review`、`list_recent_events`、`list_beans`、`get_bean_detail`、`list_bean_ledger`、`list_curves`、`get_curve_document`、`list_curve_sequences`、`get_curve_sequence_document`；
  - 提案与状态（5，均入审批箱由用户在原生编辑器确认保存，绝不静默落盘）：`propose_brew_review`、`propose_bean_entry`、`propose_custom_curve`、`propose_curve_sequence`、`get_proposal_status`；
  - 直写（6，受独立 `write:*` 授权与领域安全策略校验）：`update_brew_review`、`upsert_bean_batch`、`adjust_bean_stock`（幂等禁负余额）、`set_prepared_dose`、`save_custom_curve`（仅 `draft-*`）、`save_curve_sequence`（仅 `seq-*`）；
  - 控机（2，受 `control:*` 独立授权与严格门禁）：
    - `disconnect_device`（`control:device`）：仅传输层手动断连 `coffee`/`scale` 并暂停自动重连 5m；`label_printer` 幂等返 `already_disconnected`、`receipt_printer` 幂等返 `no_persistent_connection`。
    - `sleep_coffee_machine`（`control:power`）：**12 项原始底层门禁**——严禁复用 `#371` 静默过滤后的 UI `unknownWriteKind`，严禁远程触发 `clearQuietNonSafetyRecoveryIfIdle()`！直查 `LiveRuntimeBridge` 原始快照：任一在途写（含 `#375`）、任意原始 `machineWriteRecovery.pending` / `restoredMachineWriteOrphan` / `shotRecovery.pending`、`brewPreparation.state != .idle`、`manualShotActive`、固件非 `1.1.3`–`1.1.6`、非 `READY`、非新鲜 `0x40` `IDLE`、`alarmBits & 0xBFFF != 0` 一律保守拒绝，通过后走 `enterSleepForMcp(cancelPreheatFirst: false, allowSilentRecoveryClear: false)`。
- **去噪状态机与前台生命周期**：`OpenMcpDeviceStateNormalizer` 屏蔽底层过渡态、10s 离线防抖、15s 静默休眠（`ASLEEP`）与陈旧离线（`OFFLINE`）消歧、`0x80` 萃取帧绝不误发 `alarm.cleared`。明确「仅前台常亮活跃」契约：切后台经 `beginBackgroundTask` 排空（`<=15s`）发 SSE `: server-suspending-background\n\n` 后停毁 `NWListener`/Bonjour；回前台自动按开关重建。

---

## 5. 统一 UI/UX 规范、三层语义色与真机 1 MB 栈深度约束

### 5.1 核心视觉语言与三层语义色分工（0 漂移）
延续 M3/M4 原生 Apple HIG + Studio 工业仪器语言（`PingFang SC` + `SF Pro` + `SF Pro Rounded` + `.monospacedDigit()` + 三层表面深度 `page/surface/innerCell` + `.continuous` 同心圆角 `16pt/12pt` + 物理 `1/displayScale` 分割线，严禁 `1pt` 万事套框回潮，独立三档字号 `0.9x/1.0x/1.1x`，字重 `300/400/500/550/700`，触控热区 `>=48×48pt`，主操作与急停 `>=48×56pt`，禁用安全类瞬态 Toast，所有用户可见文案严禁出现 `IN_FLIGHT`/`UNKNOWN`/`READY`/`revision` 等内部枚举或开发黑话）：

- **Layer 1 — `HoyiThemeTokens` 基础不可变语义色**：告警/急停红 `#D9413C / #CF403D`、成功绿 `#0B9D70 / #39D4A0`、预热琥珀 `#E58517 / #F5A63A`、暖金点阵 `#C97A10 / #F5B23E`，新增 `waterFlow` 天青与 `leverOpening` 黑白字段。
- **Layer 2 — `ChartThemeTokens` 实时/历史 6+1 曲线色板（Studio 浅 / 深）**：压力蓝 `#2B62D6 / #6CA0FF`、累计注水 `#3C4A63 / #9BA6BD`、注水流速天青 `#00758F / #4AC3D4`、出液流速松绿 `#2F8057 / #8CC2A0`、水温琥珀 `#A66E1B / #E5B97B`、液重赤陶 `#B8652F / #D98A56`、左拨杆开度黑白实线 `#1C1C21 / #EEEEF4`（88%）。
- **Layer 3 — `CurveStageSparklineView` 统一预览压/流规则**（工厂曲线、自定义曲线、HOYI.AI 与 MCP 提案卡共用）：压力段与左 `bar` 轴统一压力蓝 `#2B62D6 / #6CA0FF`，流控段与右 `mL/s` 轴统一流控天青 `#00758F / #4AC3D4`，混合段衔接处绘制蓝→青 C¹ 渐变过渡桥与切换圆点。

### 5.2 四大核心视图与双端布局要点（已过 4 组 2× 视觉效果图实看签核）
1. **萃取驾驶舱**：Studio v2.1 去绿黑白默认豆顶栏胶囊（5 态）+ 清爽无非安全橙色干扰的灵动岛 + 4 格点阵与纯左拨杆去噪模式块 + 6 曲线共享流速轴与黑白实线左拨杆（`拨杆 XX%`）+ 底部急停安全门禁（纯左拨杆 `observeOnly` 隐藏红色 BLE 急停钮改用诚实黑白观测条；App/右拨杆自动保留底部全宽 `#D9413C` 急停钮且严格避让 Home Indicator）。
2. **豆仓 3 层 Bento**：列表总览算术精确含活跃总杯数与实心反色 `默认` 微标；详情页眉仅 1 枚铅笔「编辑」图标（0 打印机）；Card 1 双 5×7 点阵 `0pt` 基线齐平（`<1` 杯暖金 4×7 `<` 高亮）、Card 2 新鲜度+3 列日期、Card 3 Studio 去绿黑白默认豆开关与保尾 `· 拨杆` 来源归因流水。
3. **HOYI.AI 多 Provider 顾问与历史自动点评**：iPad 横屏大画幅双栏 Sheet（左对话流 `<=760pt` + 右 `288pt` 上下文/200k 预算/草稿侧栏）+ iPhone 18 Pro Max 全屏 Sheet（`.safeAreaInset(edge: .bottom)` 键盘安全区，弹键盘收起快捷模板条）；单顶栏紧凑 Provider + Model 切换胶囊与思考强度胶囊、多 Profile 管理与测试连接页（DeepSeek / OpenAI 兼容 / Claude 原生 / Gemini 原生）、思考与只读工具折叠条、4 类结构化草稿提案卡（曲线卡复用压蓝/流青 `CurveStageSparklineView`）、DeepSeek 自然中文 OCR 付费确认条与本地离线提取状态条；历史详情页流内嵌 3 行自动单杯点评卡（亮点/偏差/下一杯建议）+ 「AI 深入分析本杯」。
4. **设备与局域网联动工作台（`DeviceHubWorkbenchView`）**：iPad 双组目录栏（设备：咖啡机/电子秤；局域网联动：豆仓同步/开放 MCP，0 打印机）+ 右侧详情；醒目「仅前台常亮活跃」胶囊、纯白托底二维码 + 6 位等宽 PIN、单行 7 级 Scope 图例与 `control:*` 琥珀警示、置顶待审外部提案审批箱统一 Apple HIG 顺序（**左 `拒绝` / 右 `审阅并确认`**）。
5. **设置页 `#378` 开关**：`AppSettingsM1View` 左栏最底部独立分组 `chartDisplayCard`（`settings_chart_display_section` / `settings_chart_smoothing_toggle`，不影响左栏上段与右栏 UITest 定位）。

### 5.3 真机 1 MB 主线程栈防闪退清单
- 全部新增/重构页面拆分为独立扁平 `struct ...: View`，严禁在泛型容器内深套多层 `@ViewBuilder`；全部静态区块与弹窗边界显式调用 `.hoyiTypeBoundary()`；
- 短列表（豆仓最近流水、已配对设备、MCP 客户端、待审提案 `<=20` 项）统一使用 `VStack`；AI 长对话 `LazyVStack` 强制绑定显式 `.id("\(theme.appearanceKey)|\(modelId)|\(sessionGeneration)")` 防 iOS 26 切主题单元格缓存冻结；
- 每次新增/移动 `Sources/HoyiApp/` Swift 文件后必须运行 `xcodegen generate`；每次产出 Release `arm64` 包前必须执行符号深度审计（`DEMANGLE_BAILOUTS = 0` 且 `MAX_DEMANGLED < 12,000`）。

---

## 6. 分阶段交付路线图（方案 A：M5a → M5b → M5c）与验收门禁

| 里程碑 | 交付范围与规划产物 | 核心验证与签核门禁 | 真机硬件验收边界（须如实标注） |
|---|---|---|---|
| **M5a：上游增量同步 + 可切换 `1€` 平滑 + 共享 `DomainBridge`** | • OpenSpec：`openspec/changes/m5a-upstream-sync-and-domain-bridge/`<br>• 实施计划：`docs/superpowers/plans/2026-12-30-m5a-upstream-sync-and-domain-bridge.md`<br>• 覆盖方向 1 全部 10 PR + `#378` 可切换平滑开关 + `LiveRuntimeBridge` 被动拨杆与 `#375` 接线 + 共享 `Sources/HoyiData/DomainBridge/` | 1. `openspec validate --all --strict --no-interactive`（0 错 0 警）<br>2. `swift test`（Protocol / Session / Data / Presentation / Bluetooth 全绿）<br>3. iPad 11" + iPhone 18 Pro Max 模拟器 Mock XCUITest（含 6+1 曲线、Mock 左拨杆 `observeOnly`、`#378` 开关、3 层 Bento、默认豆、23 组备份互导）<br>4. Release `arm64` 栈深度审计（`0` bailouts, `<12,000`）与 `audit_public_safety.py`（`0` 命中） | 真实 HOYI 机器断连重连 `0x01` 自动清除、物理左/右拨杆开萃/预热交接/防洗头扣豆与 `0x80` `byte[12]` 开度实机采样均标 **「待真机验收」** |
| **M5b：HOYI.AI 四协议原生多 Provider 顾问与自动单杯点评（`HoyiAI`）** | • 新建 M5b OpenSpec 变更 `openspec/changes/m5b-hoyi-ai-advisor/` 与实施计划 `docs/superpowers/plans/2026-12-30-m5b-hoyi-ai-advisor.md`<br>• 新增纯 Swift 6 SwiftPM 目标 `HoyiAI` + `HoyiAITests`（DeepSeek 官方 / OpenAI 兼容 / Claude 原生 / Gemini 原生 4 协议适配器 + `LocalDocumentTextExtractor` + 4 协议离线 `AiMockDemoEngine`）、`StorageSandbox.aiDirectory`（`"ai/"` 排除备份 + `provider_profiles_v1.json` 不增第 24 组）、`Config/Info.plist` 仅增 `NSAllowsLocalNetworking = true`（严禁 `NSAllowsArbitraryLoads`）与 `Sources/HoyiApp/AI/` 全量界面（含多 Profile 管理与测试连接）<br>• 接入 M5a 已就绪的 `HoyiData/DomainBridge/` 与 `prepareForBackupRestore()` | 1. `swift test --filter HoyiAITests`（4 原生协议 SSE/工具/思考/拒答/截断、Gemini Key 禁入 URL query + 无 `[DONE]` 终结条件 + `functionCall`/`thoughtSignature`、局域网 Ollama 无 Key 省略 `Authorization` 头、SSRF 阻断 `169.254.169.254` 与公网 HTTP、禁重定向/HTTP `!=400` 读 0 字节/HTTP 400 闭集/5 次写前退避、按 Profile 隔离 Keychain 与 `revision`/`credentialEpoch` 解耦、200k 无损压缩、15/16 工具与 4 提案防 ABA、HOYI 截图转 schema 3、去 EXIF、ZIP 炸弹、DeepSeek 云端 OCR 先落盘与原生离线 `PDFKit`/`Vision`/XML 提取、自动 3 行点评与备份恢复并发安全）<br>2. 模拟器 Mock 4 协议离线演示切换 + 4 类提案进 Mock 原生编辑器 + 设置左栏 0 回归<br>3. Release `arm64` 栈深度审计与公开安全审计 | 真实 DeepSeek / OpenAI 兼容 / Claude / Gemini API Key 端到端流式、视觉开关与实拍豆袋/HOYI 截图识图、真实 PDF/DOCX 云端 OCR、真实局域网 Ollama/LM Studio（`NSAllowsLocalNetworking`）联通、实机确认出杯自动 3 行点评标 **「待真机/真实 Key 验收」** |
| **M5c：BeanShelf 同步与 Open MCP 服务端（`HoyiNetwork`）** | • 新建 M5c OpenSpec 变更与实施计划<br>• 新增纯 Swift 6 SwiftPM 目标 `HoyiNetwork` + `HoyiNetworkTests`、`BeanSyncLinkStore`、`StorageSandbox.networkDirectory`（`"network/"` 排除备份）与 `DeviceHubWorkbenchView`<br>• 复用 `HoyiData/DomainBridge/` 与 `LiveRuntimeBridge` 原始安全门禁 | 1. `swift test --filter HoyiNetworkTests`（HMAC/Nonce/PIN 锁、同步 LWW/P0 防重扣/0g 收敛、`bean_sync_links_v1.json` 备份往返、真实 `NWListener` 环回 BeanShelf 9 端点 + Open MCP 26 工具/7 级 Scope/SSE `Last-Event-ID`/12 项休眠与断连门禁/状态去噪/备份停服重载）<br>2. 模拟器 Mock 端口 `19732/19734` + `DeviceHub` 双端与审批箱 XCUITest<br>3. Release `arm64` 栈深度审计与公开安全审计 | 实机 iOS 本地网络权限弹窗、局域网真实豆仓 App 扫码配对与双向同步、局域网 Mac MCP 客户端 SSE 与提案审批、实机前后台切回重建、实机 `sleep_coffee_machine` 与 `disconnect_device` 标 **「待真机验收」** |
