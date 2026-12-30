## Why

上游 `boolean93/openhoyi` 的 `develop` 分支相对本地参考基线 `2a59412`（`#369`）已合入 10 个核心 PR（`#370`、`#367`、`#371`、`#375`、`#372`、`#379`、`#373`、`#377`、`#374`、`#376`），覆盖安全恢复去误报与并发互斥、6 曲线共享流速轴与左拨杆开度、默认萃取豆与 3 层 Bento 双点阵豆仓、防洗头扣豆与流水来源归因以及配方粘贴导入加固；同时在途 PR `#378` 提供了纯展示层 `1€ Filter` 曲线自适应平滑，且后续 M5b（`HoyiAI`）与 M5c（`HoyiNetwork`）需要共用同一套只读投影、提案防 ABA 校验与自动单杯点评账本地基。按方案 A 先交付 M5a，可一次性收口上游增量、补齐本仓 `LiveRuntimeBridge` 被动拨杆接线，并为 M5b/M5c 铺平共享领域层。

## What Changes

- **安全状态机、被动拨杆与恢复体验（`#370/#367/#371/#375`）**：补齐 `0x60` 活跃闷蒸分类、空白 `0xFF` 周计划识别与受门控只读 `0x01` 刷新；静默 4 类非安全写提醒并防隐形死锁，同时强化普通设置与休眠在途并发互斥；在 `LiveRuntimeBridge` 接入 `PassiveShotDetector`、物理拨杆预热交接、残留安全提示清零及纯左拨杆 `observeOnly` 隐藏 BLE 急停门禁；首页/灵动岛/设备恢复卡全面自然口语化并统一「关闭提醒」。
- **6 曲线共享流速轴、左拨杆开度与可切换 `1€ Filter`（`#372/#379/#378`）**：新增 `WATER_FLOW`（天青 `mL/s`）与 `FLOW`（`g/s`）共享右侧流速轴、`ManualLeverOpening`、`ShotHistoryStore` 向后兼容 `v5`（10 列）、左拨杆黑白实线与 180ms 跟随胶囊、Studio 顶栏去噪与 iPhone 竖屏底栏收起、双杯对比对齐与 Mock 30s 左拨杆模拟；新增设置页左栏可切换「曲线自适应平滑（1€ Filter + 零相位高斯）」开关（默认开启，纯展示层）。
- **默认萃取豆、3 层 Bento 豆仓、防洗头扣豆与 23 组备份（`#373/#377/#374`）**：`PreferenceGroup` 扩至 23 组（新增 `default_bean`，不含本机 `"devices"`）；实现 3 层优先级解析与全渠道自动带入/扣豆；收紧 `RealExtractionClassifier` 防洗头阈值；`BrewJournalStore` 条件升 `v6`（`slot`）实现零二进制变更流水来源归因；豆仓详情重构为 3 层 Bento 与双 5×7 点阵预估杯数（含 4×7 `<` 字形与暖金高亮，无打印按钮）。
- **配方导入加固与共享地基（`#376` + `DomainBridge`）**：加固 `CurveShareCodec`/`XBloomLinkParser` 粘贴解析；新增 `Sources/HoyiData/DomainBridge/` 承载 12 列采样投影、只读领域查询、4 类提案防 ABA 校验器及 `ShotReviewAttemptsStore`。

### Non-Goals / Out-of-Scope

- 严禁接入 `#376` 中的腾讯云 RUM / TDEM 埋点、分析追踪器或拉数脚本。
- 明确排除方向 4（Supvan 标签打印与 AirPrint 热敏小票），豆仓页眉不留打印占位。
- 不在本里程碑实现 M5b `HoyiAI`（DeepSeek 客户端/对话 UI）或 M5c `HoyiNetwork`（BeanShelf LAN / Open MCP 服务）。
- 不降级固件 `1.1.3`–`1.1.6`、`0xBFFF` 掩码、GATT 写≠生效、`UNKNOWN` 禁自动重发、`F_FULLFSYNC` 屏障与单 Target Universal 自签边界。

## Capabilities

### New Capabilities
- `m5a-upstream-sync-and-domain-bridge`: 上游 10 PR 增量同步（安全恢复与并发互斥、6 曲线与左拨杆开度、默认豆与 3 层 Bento 豆仓、23 组备份与配方导入加固）、可切换纯展示层 `1€ Filter` 曲线平滑开关，以及面向 M5b/M5c 的共享 `HoyiData/DomainBridge/` 只读投影、防 ABA 提案校验与自动单杯点评账本持久化。

### Modified Capabilities

## Impact

- **SwiftPM 模块**：`HoyiProtocol`、`HoyiSession`、`HoyiData`（含 `DomainBridge/`）、`HoyiBluetooth`、`HoyiPresentation`、`HoyiApp` 与对应测试目标。
- **备份与资源**：`PreferenceGroup` 22→23 组（`default_bean`），`chart_display` 增加可选 `adaptive_smoothing` 布尔键；`ShotHistoryStore` `v5`（10 列）与 `BrewJournalStore` `v6`（`slot`）均向后兼容；经 `scripts/sync_upstream_assets.py` 同步双语文案。
- **验收边界**：所有状态机、算法、存储与模拟器 UI 由 `swift test`、Release 栈深度审计与 XCUITest 验证；真机物理拨杆、预热交接、防洗头扣豆与 `0x80` 开度实机采样维持「待真机验收」。
