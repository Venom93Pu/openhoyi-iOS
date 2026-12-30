# m5a-upstream-sync-and-domain-bridge Specification

## Purpose
规范 OpenHOYI iOS / iPadOS M5a 上游增量同步（`boolean93/openhoyi` `#370`–`#379` 10 项已合并 PR 与可切换 `#378` 曲线自适应显示平滑）及面向 M5b/M5c 的共享领域地基 `HoyiData/DomainBridge/`，在零降级硬件安全门禁、零第三方埋点与单 Target Universal 自签边界下确保 Android 双向备份与真机栈深度安全。

## Requirements

### Requirement: Hardware Safety Recovery Silencing, Passive Handoff, and In-Flight Exclusion
会话与 BLE 层 SHALL 维持固件 `1.1.3`–`1.1.6`、`0xBFFF` 掩码、GATT 写≠生效、`UNKNOWN` 禁重发与 `F_FULLFSYNC` 屏障不变。系统 MUST 将 `0x60` 闷蒸归为活跃萃取、识别 `0xFF` 空白周计划、约束只读 `0x01` 刷新（`3.5s`/`15s`），静默 4 类空闲非安全写提醒但严守 `#375` 在途互斥，接入被动拨杆预热交接并在纯左拨杆（`slot 6/7`）`observeOnly` 态隐藏 BLE 急停钮。

#### Scenario: Idle non-safety write stays quiet while active write blocks concurrent dispatch
- **GIVEN** 一条普通设置或休眠写操作处于 `.writing` / `.waitingReadback` / `.waitingAsleep` 在途态
- **WHEN** 用户发起另一条非温度设置或休眠指令
- **THEN** 运行时拒绝并发写入且不清空在途 tracker；仅空闲残留的非安全记录在下一次本机用户主动动作时静默清除，绝不弹出橙色横幅或灵动岛胶囊

#### Scenario: Pure left-lever manual extraction hides BLE stop and hands off preheat
- **GIVEN** 用户在 Studio 预热或待机态拉下物理左拨杆（`slot 6/7`）
- **WHEN** `PassiveShotDetector` 进入纯左拨杆手动态（`!rightLeverAutoActive`）
- **THEN** 预热无误报交接，红色 BLE 急停钮被隐藏（`observeOnly`），iPad 底栏显示诚实黑白观测条，Studio iPhone 竖屏收起空底栏

#### Scenario: Remote MCP sleep check remains conservative
- **GIVEN** `MachineWriteRecoveryState` 存在空闲残留的非安全写记录
- **WHEN** 远程 Open MCP 查询 `sleep_coffee_machine` 就绪门禁
- **THEN** 运行时按底层原始未过滤恢复与在途状态保守拒绝远程休眠，绝不复用 UI 过滤后的 `unknownWriteKind`

### Requirement: Six-Curve Shared Flow Axis and Left-Lever Monochrome Opening Curve
实时、历史与双杯对比图 SHALL 新增咖啡机注水流速（`WATER_FLOW`，`mL/s`，默认关，天青 `#00758F`/`#4AC3D4`），与出液流速（`FLOW`，`g/s`）共用单根右侧流速轴（固定轴 `0–5` 步长 `1`）且不新增轴列。左拨杆开度（`0..100%`）MUST 仅提取自被动 `slot 6/7` 活跃出水，条件写盘 `ShotHistoryStore` `v5`（10 列，兼容 `v1`–`v4`），以黑白实线与 180ms 胶囊展示并配 Mock 30s 左拨杆模拟。

#### Scenario: Dual flow series share one right axis and rebind flow targets
- **GIVEN** 6 曲线选择器同时开启 `WATER_FLOW`（`mL/s`）与 `FLOW`（`g/s`）
- **WHEN** 实时图或历史大图渲染
- **THEN** 二者共享单根右侧流速轴与双色单位轴头，非焦点时抑制双流速底面积叠填，`FLOW_ML_PER_SECOND` 目标虚线绑定至 `WATER_FLOW`

#### Scenario: Left-lever samples persist as v5 while auto shots stay v3 or v4
- **GIVEN** 一杯含有效开度采样的左拨杆手萃与一杯自动曲线萃取结束
- **WHEN** `ShotHistoryStore` 落盘并与历史 `v1`–`v4` 采样一同回读
- **THEN** 左拨杆杯次写入 `# openhoyi-shot-points-v5`（10 列），自动杯写 `v3`/`v4` 且开度为 `nil`，旧版文件零破坏读取

### Requirement: Toggleable Pure-Display Adaptive Curve Smoothing (1€ Filter)
展示层 SHALL 提供设置页可切换的曲线自适应显示平滑（实时 `FLOW`/`WATER_FLOW`/绘制层 `PRESSURE` 走因果去尖刺 + `1€ Filter`，`<=1500ms` 连续萃取短断帧桥接；历史/对比/分享卡走 0ms 零相位高斯 + Hampel + 保极值抽稀）。开关 MUST 默认开启，持久化于 `PreferenceGroup.chartDisplay`（`"adaptive_smoothing"`，兼容 23 组备份），且 NEVER 改动原始采样、非流速读数、TSV/CSV、12 列 AI/MCP 投影、到重停液或扣豆。

#### Scenario: Toggling adaptive smoothing switches curves without disrupting active BLE
- **GIVEN** 用户在设置页切换 `settings_chart_smoothing_toggle`（`图表显示 → 曲线自适应平滑`）
- **WHEN** 开关在开启与关闭间切换
- **THEN** 实时、历史、对比与分享卡立即在 `OneEuroChartDisplaySmoother`（100% 前缀不变）与原始直通间切换，原始 TSV/CSV、`ExtractionController` 与 `RealExtractionClassifier` 字节不变

#### Scenario: Display gap bridging never crosses pauses or over-1500ms disconnects
- **GIVEN** 连续萃取流速段内存在 `1500ms` 丢帧、`1501ms` 丢帧及含 `brewing == false` 闷蒸点的 `800ms` 间隔
- **WHEN** 开启自适应平滑并执行展示层短断帧桥接
- **THEN** 仅桥接连续萃取内的 `1500ms` 丢帧，`1501ms` 断连与 `brewing == false` 暂停边界严格保持断开

### Requirement: Persistent Default Bean, 23-Group Backup, Rinse Guard, and 3-Layer Bento
数据层 SHALL 将 `PreferenceGroup` 与 `AppBackupSpec.allPreferences` 扩至 23 组新增 `"default_bean"`（严禁混入 `"devices"` 或 BeanShelf 同步），按显式备豆 > 内存跳过 > 常驻默认豆解析并支持续袋接棒。`RealExtractionClassifier` MUST 收紧拨杆防洗头阈值（`15s`、`2.5 bar` 峰、`>=2.0 bar` 持续、流量计拦截、尾中位数与手冲白名单）。`BrewJournalStore` 条件升 `v6` 归因流水来源，豆仓详情重构为 3 层 Bento 双点阵杯数（`4×7 <` 暖金高亮，无打印键）。

#### Scenario: 23-group backup roundtrips default bean while keeping local devices excluded
- **GIVEN** 已设置默认萃取豆且本机 `"devices"` 存有已记忆蓝牙设备
- **WHEN** `AppBackupEngine` 导出并恢复备份 ZIP
- **THEN** `prefs/default_bean.json` 无损往返（未配置时跳过写出以兼容旧 22 组备份），且本机 `"devices"` 绝不进入备份包

#### Scenario: High-flow low-pressure lever flush does not deduct default bean
- **GIVEN** 默认萃取豆就绪，物理拨杆执行 `16s` 低压大流量冲煮头冲洗（峰值 `<2.5 bar` 或水量 `>=45 mL` 且中位压 `<1.5 bar`）
- **WHEN** 被动萃取结束并进入结算分类
- **THEN** 判为 `LOW_PRESSURE_RINSE`，库存不扣减、不消耗临时换豆或跳过状态，且不弹出打扰提醒

### Requirement: Hardened Local Recipe Paste Import Without Third-Party Analytics
`CurveShareCodec` 与 `XBloomLinkParser` SHALL 清洗不可见格式字符、支持无空格中文包裹链接（含 `?d=`/`?c=`）、Markdown 代码围栏 JSON、含 `"openhoyi."` 聊天 JSON 与裸分享码，保留 xBloom `id` 字面 `+` 号，兼容 `#/?id=`、大小写 `ID=`、本地化 `/recipes?/<id>` 与 `128 KiB` 剪贴板非空项读取。`#376` 中的腾讯云 RUM/TDEM 埋点与脚本 MUST 严格排除。

#### Scenario: Whitespace-free Chinese share message and xBloom hash link import cleanly
- **GIVEN** 用户粘贴无空格中文包裹链接（含 `?d=`）或带字面 `+` 号的 xBloom `#/?ID=` 链接
- **WHEN** `CurveImportRouter.decodeLocal` 解析输入
- **THEN** 二者均成功解析为合法分享/xBloom 目标且不将 `+` 误转空格，同时仍拒绝 `http://` OpenHOYI 链接与非官方域名

### Requirement: Shared DomainBridge Foundation in HoyiData for M5b and M5c
`Sources/HoyiData/DomainBridge/` SHALL 作为未来 `HoyiAI`（M5b）与 `HoyiNetwork`（M5c）零耦合共享的单一事实源：提供 `DomainReadOnlyQuery`、兼容 `v5` 的固定 12 列 `ExtractionSamplesProjection`（32,000 字符按行裁剪）、4 类草稿提案模型与 revision/baseline 防 ABA 校验器（`DomainEditorDraftTokens.invalidateAll()`），以及管理 `files/ai_automatic_shot_review_attempts_v1.json` 的原子 `ShotReviewAttemptsStore`（`<=2 MiB`/`<=500` 条、损坏闭锁）。

#### Scenario: 12-column extraction projection stays wire-stable for v5 lever shots
- **GIVEN** 磁盘存有含第 10 列 `leverOpeningPercent` 的 `v5` 采样文件
- **WHEN** `ExtractionSamplesProjection` 按 `[offset, limit]` 生成采样投影
- **THEN** 严格输出固定 12 列（`elapsedMs` 至 `beverageSegmentId`）且不超过 32,000 字符，不破坏既有 AI/MCP 线协议

#### Scenario: Proposal validator rejects stale revision and backup restore invalidates tokens
- **GIVEN** 某草稿提案绑定于 `CustomCurveStore` 修订号 `R`
- **WHEN** 曲库更新至 `R + 1` 或备份恢复前触发 `DomainEditorDraftTokens.invalidateAll()`
- **THEN** 校验器拒绝保存并报修订冲突，既有草稿令牌失效无法覆盖用户新改动

### Requirement: Universal Responsive Layout, Stack Safety, and Verification Boundaries
M5a 全部 UI MUST 维持单 Target Universal（`TARGETED_DEVICE_FAMILY=1,2`）边界，适配 iPad 11" 横屏与 iPhone 18 Pro Max 竖/横屏安全区（`>=48×48pt` 热区、Studio 去绿默认豆顶栏胶囊、设置左栏底部 `settings_chart_display_section` 零双栏 UITest 回归、零打印机 UI），新增视图使用扁平结构加 `.hoyiTypeBoundary()` 满足 Release `arm64` 栈深度审计（`DEMANGLE_BAILOUTS = 0`, `MAX_DEMANGLED < 12,000`）。真机物理拨杆、预热交接、防洗头与 `0x80` 开度 MUST 标注「待真机验收」。

#### Scenario: Release quality, stack depth, and safety gates pass before merge
- **GIVEN** M5a 全部代码、单测与双语同步资源完成
- **WHEN** 执行 `openspec validate --all --strict --no-interactive`、`swift test`、iPad/iPhone 18 Pro Max 模拟器回归、Release `arm64` 符号深度审计与 `python3 scripts/audit_public_safety.py`
- **THEN** 全部门禁 0 报错、0 警告、0 栈深度超标且 0 公共安全违规
