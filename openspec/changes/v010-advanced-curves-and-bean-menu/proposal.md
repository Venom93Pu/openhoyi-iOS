# Change: v0.10.0 高级曲线（液重优先 1–20 段热切）与首页无框豆单/研磨度推荐

## Why
现版 `openhoyi-iOS` 仅支持传统 1–4 段固件原生曲线，无法表达“首滴液重切段、中途停泵闷蒸、压流自由混搭、超过 4 段阶梯降压”等专业手法；同时在多段高级曲线引入后，HOYI.AI、Open MCP、网页分享落地页、分类筛选、切段竖线、扩展 CSV 与 Mock 仿真必须全链路对齐，否则会出现 4 段截断、闷蒸误报 1.0 bar、AI 降级覆写 Schema 4 或分享码无法预览等断裂。此外，豆仓与今日豆单缺少基于历史日志的研磨度智能推荐，首页进入今日豆单的入口也尚未在 iPad 横屏与 iPhone 竖屏/紧凑横屏间完成无框轻量化与顶部横幅避让。

## What Changes
- **高级曲线协议、执行与防线（PR #383）**：新增 `HotSwitchFrameBuilder` / `HotSwitchFramePolicy`、1–20 段 `AdvancedCurveProfile`、4 条只读内置模板（`adv-preset-*`）、传统↔高级双向转换器、Schema 4 文档与指纹、Share v3（`0x03`）编解码、`DeviceSession.hotSwitchExtraction` 与 `HotSwitchExecutionController`（独立秒/水 `0x80` 拼接、突跳过滤、250ms 前瞻、2 帧防抖、无秤禁启与断秤急停）、`0x08` 拨杆写入拦截、`stage-markers-<id>.tsv` 旁路文件及 `MockDeviceRuntime` 热切支持。
- **AI / MCP / Web v3 / 同步 / 筛选 / 视觉全闭环（PR #386 + iOS 同步）**：补齐 `adv-preset-*` 与 Schema 4 全量 1–20 段只读投影、防降级覆写拦截、多段编排拦截高级曲线、分类筛选 `ADVANCED` 与 `customOnly` 排除内置模板、切段竖线与 6+3 安全扩展 CSV、`website/curve/` v3 解码与 SVG 渲染、以及备份/iCloud Drive/局域网全量同步对 Schema 4 与 `stage-markers` 的向后兼容。
- **首页无框「豆单」入口与研磨度推荐（PR #385）**：新增零 Schema 变更的 `BeanGrindRecommendation` 衰减加权引擎、今日豆单 `show_card_grind` 偏好与三态齐底对齐、详情参考研磨卡、建豆/编辑页「起始参考研磨度」升级，以及首页极简无框「豆单 / Menu」入口与三端横幅避让。

## Non-Goals / Out-of-Scope
- **严禁引入任何第三方统计 / RUM / TDEM 埋点**（彻底排除上游 `OpenHoyiAnalytics`、`trackRecipeImported` 等所有埋点代码）。
- **严禁引入实体热敏小票或硕方标签打印**（彻底排除上游 `ShotReceiptRenderer`、`LabelPrintActivity` 及打印入口）。
- **不新增 Extension / Widget / Live Activity Target**，保持单一 Universal App Target 个人免费自签边界。
- **物理机实时 `0x02` 热切不以 Mock/单测替代真机验证**，须在提交与文档中明确标注为 `待真机验收`。

## Impact
- 影响模块：`HoyiProtocol`、`HoyiSession`、`HoyiData`、`HoyiBluetooth`、`HoyiPresentation`、`HoyiAI`、`HoyiNetwork`、`HoyiApp` 与 `website/curve/`。
- 所有既有硬件安全门禁（固件 `1.1.3`–`1.1.6`、`0xBFFF` 告警掩码、`Unknown` 禁重试、`F_FULLFSYNC` 持久化屏障）与 Release `arm64` 栈深门禁保持零降级。
