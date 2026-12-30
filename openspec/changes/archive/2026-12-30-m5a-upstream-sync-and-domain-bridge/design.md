## Context

本仓已完成 M1–M4（基础安全控机、日常主力数据/备份、原生 Apple HIG + Studio 视觉重构、真机高频遥测隔离与自动重连）。上游只读参考仓 `boolean93/openhoyi`（相对本地基线 `2a59412` / `#369`）在 `develop` 新增 10 个已合并 PR（`#370`–`#379`）以及在途 PR `#378`（`1€ Filter` 曲线展示平滑）。按已拍板方案 A（M5a → M5b → M5c 顺序交付），M5a 负责一次性同步上述 10 个 PR + 可切换 `#378` 展示平滑，并提前在 `Sources/HoyiData/DomainBridge/` 落成 M5b（`HoyiAI`）与 M5c（`HoyiNetwork`）共享的单一事实源地基。动因与非目标见 `proposal.md`。

## Goals / Non-Goals

**Goals:**
- 在 `HoyiSession` 与 `HoyiBluetooth/LiveRuntimeBridge` 补齐被动拨杆管线（`PassiveShotDetector` / `PassiveScaleTareController`）、`#370/#367/#371/#375` 安全恢复与并发互斥，以及纯左拨杆 `observeOnly` 隐藏 BLE 急停红线。
- 升级图表层至 6 曲线共享右侧流速轴（`WATER_FLOW` + `FLOW`）、左拨杆黑白实线（`ShotHistoryStore` `v5` 10 列）及可即时切换的纯展示层 `1€ Filter` 平滑开关（`#378`）。
- 落地持久化默认萃取豆（`PreferenceGroup` 22→23 组）、收紧防洗头扣豆、`BrewJournalStore` 条件 `v6`（`slot`）流水来源归因与 3 层 Bento 双点阵豆仓（无打印 UI）。
- 吸收 `#376` 配方粘贴解析加固（零 RUM/TDEM），同步双语文案，并在 `Sources/HoyiData/DomainBridge/` 建立 M5b/M5c 共享只读投影、4 类提案防 ABA 校验与 `ShotReviewAttemptsStore`。

**Non-Goals:**
- 不引入腾讯云 RUM/TDEM 埋点或方向 4（Supvan 标签打印 / AirPrint 小票）。
- 不在本里程碑新增 `HoyiAI` 或 `HoyiNetwork` SwiftPM Target（留待 M5b / M5c 依次交付）。
- 不调整单 Target Universal 自签边界、固件白名单 `1.1.3`–`1.1.6`、`0xBFFF` 告警掩码或 `F_FULLFSYNC` 恢复屏障。

## Decisions

1. **安全状态机分层与 `#375` 并发互斥（`LiveRuntimeBridge` + `HoyiSession`）**
   - **决策**：引入 `MachineRecoveryWarningPolicy` 将 4 类非安全写（`SETTING`/`CUP_RESET`/`SLEEP_SCHEDULE`/`SLEEP_NOW`）的空闲残留从 UI 提醒与自动重连阻断中静默，同时区分 `hasBlockingMachineWriteRecovery` 与在途忙态；在 `writeSetting`（保持 `canSupersedeWaitingTemperature` 仅允许温度覆写温度）和 `dispatchSleepNow` 调用 `clearQuietNonSafetyRecoveryIfIdle` 前强制校验全部 4 类 tracker 非忙、非萃取、非预热；为未来 M5c Open MCP `sleep_coffee_machine` 预留独立保守检查入口，绝不复用 UI 过滤后的 `unknownWriteKind`。
   - **备选方案**：直接取消 4 类非安全写的持久化记录 → **否决**，因仍需后台只读 `0x01` 同机自动清除与诊断留痕，且在途写期间必须严格防并发穿透。

2. **纯左拨杆手动态 `observeOnly` 急停门禁**
   - **决策**：在 `LiveRuntimeBridge` 接入 `PassiveShotDetector` 并分别向快照投影 `manualShotActive` 与 `rightLeverAutoActive`（仅 `slot == 9`）；`ExtractionView` 严格在纯左拨杆手动态（`manualShotActive && !rightLeverAutoActive`）隐藏红色 BLE 急停钮（iPad 底栏改显示诚实黑白观测提示条，iPhone 竖屏 Studio 模式按 `ExtractionActionDockPolicy` 彻底收起底栏）。
   - **理由**：左拨杆为机械阀控水，App 无法经 BLE 关阀，展示可点红色急停钮存在严重误导安全风险。

3. **PR `#378`（`1€ Filter`）纯展示层可切换开关与持久化选址**
   - **决策**：在 `Sources/HoyiPresentation/Chart/` 定义 `ChartDisplaySmoothingPolicy` 协议与双实现（`OneEuroChartDisplaySmoother` / `RawChartDisplaySmoother`），设置页开关默认开启（`true`），持久化于既有备份组 `PreferenceGroup.chartDisplay`（`prefs/chart_display.json`）的可选布尔键 `"adaptive_smoothing"`；设置页放置于 `AppSettingsM1View` 左栏最底部（`fontSizeCard` 后）独立分组 `chartDisplayCard`（`settings_chart_display_section` / `settings_chart_smoothing_toggle`）。
   - **理由**：经核查上游 `AppBackupPreferencesCodec` 与 `FixedChartAxes`，Android 备份通用解码 `BOOLEAN` 并安全忽略未知键，既零破坏 Android 23 组白名单，又可随 iOS 备份保留用户习惯；左栏底部落位保证既有双栏 UITest 0 回归。
   - **备选方案**：新建独立非备份组 `"chart_smoothing"` → 可行但跨 iOS 换机备份会丢失用户偏好，故优先复用已白名单化的 `chart_display` 组。

4. **曲线与预览语义色 3 层演进契约**
   - **决策**：Layer 1 `HoyiThemeTokens` 保留 `alarm`/`stop` 与基础不可变色，并新增锁定 `waterFlow`（天青 `#00758F`/`#4AC3D4`）、`leverOpening`（黑白 `#1C1C21`/`#EEEEF4`）、`warmGold`（暖金 `#C97A10`/`#F5B23E`）；Layer 2 `ChartThemeTokens` 驱动实时 6+1 曲线与双杯对比；Layer 3 `CurveStageSparklineView` 压力段固定压蓝、流控段与 `mL/s` 轴升级对齐流控天青，保留 C¹ 渐变过渡桥。
   - **理由**：彻底分离机器注水流速（`mL/s` 天青）与电子秤出液流速（`g/s` 绿），同时对齐曲线编辑器与实时图目标虚线口径。

5. **`PreferenceGroup` 22→23 组与向后兼容**
   - **决策**：`PreferenceGroup` 新增 `case defaultBean = "default_bean"` 并加入 `AppBackupSpec.appPreferences`；沿用 `AppBackupEngine` 跳过空偏好组机制，仅在用户配置默认豆时写出 `prefs/default_bean.json`；本机 `"devices"` 继续严格排除于 `PreferenceGroup` 之外；`default_bean` 不写入 `bean_sync_links_v1.json`。
   - **理由**：兼顾与新版 Android（23 组）100% 互通及未配默认豆时对旧版 Android（22 组）的最大向下兼容。

6. **共享地基 `Sources/HoyiData/DomainBridge/` 提前在 M5a 落成**
   - **决策**：将 `DomainReadOnlyQuery`、`ExtractionSamplesProjection`（固定 12 列线协议，对 `ShotHistoryStore` `v5` 第 10 列零破坏）、4 类草稿提案模型与防 ABA 修订/基线校验器（`DomainCurveProposalValidator` / `DomainActionProposalValidator` / `DomainEditorDraftTokens`）以及 `ShotReviewAttemptsStore`（读写 `files/ai_automatic_shot_review_attempts_v1.json`）统一落于 `Sources/HoyiData/DomainBridge/`。
   - **理由**：让 M5b `HoyiAI` 与 M5c `HoyiNetwork` 并列依赖 `HoyiData`，零编译耦合、零重复实现，并提前通过 `HoyiDataTests` 固化全部跨端线协议与并发边界。

## Risks / Trade-offs

- **[Risk] `LiveRuntimeBridge` 新接 `PassiveShotDetector` 在真实 HOYI 固件下存在帧序与计时微差** → Mitigation：先以高覆盖单元回归与 Mock 30s 模拟左拨杆闭环验证全部状态转移；所有真实硬件路径（物理拨杆、预热交接、防洗头扣豆、`0x80` `byte[12]` 开度）在文档与提交中显式标为「待真机验收」，待实机实测后再宣称硬件闭环。
- **[Risk] 新增 3 层 Bento 与 6 曲线视图导致真机 1 MB 主线程栈深度膨胀** → Mitigation：全部新区块拆为扁平独立 `View` 并在边界加 `.hoyiTypeBoundary()`，流水小列表用 `VStack` 或绑定主题 `.id(...)`，产出前必跑 Release `arm64` 全符号类型深度审计（`DEMANGLE_BAILOUTS = 0`, `MAX_DEMANGLED < 12,000`）。
- **[Risk] 上游 PR `#378` 后续合入 `develop` 时参数微调** → Mitigation：所有 `1€ Filter` 常量与零相位高斯 `sigma` 集中收敛于 `OneEuroChartDisplaySmoother` 单一文件，后续仅需同步常量即可无痛对齐。
- **[Risk] `AppBackupEngine.restoreBackup` 与未来 M5b/M5c 草稿令牌及账本竞态** → Mitigation：M5a 即在 `DomainEditorDraftTokens` 提供 `invalidateAll()` 并在 `ShotReviewAttemptsStore` 提供 `reloadFromDisk()`，为恢复前清理与恢复后重载建立标准钩子。

## Migration Plan

1. 同步只读上游双语文案前，在本地验证 `$OPENHOYI_UPSTREAM` 检出目标提交 `c7e69e8`，运行 `python3 scripts/sync_upstream_assets.py --upstream "$OPENHOYI_UPSTREAM" --out .` 与 `scripts/test_sync_upstream_assets.py`。
2. 按 `tasks.md` 自底向上逐层实施并通过 `swift test`、XcodeGen（`xcodegen generate`）、iPad/iPhone 18 Pro Max 模拟器测试与 Release `arm64` 栈深度审计。
3. 既有用户数据零破坏迁移：`ShotHistoryStore` 无缝兼容 `v1`–`v4`，`BrewJournalStore` 无缝兼容 `v1`–`v5`，`chart_display` 缺失 `"adaptive_smoothing"` 默认 `true`，`default_bean` 缺失默认为空态；回退只需回滚代码提交，不破坏已有磁盘文件。
