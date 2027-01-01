# advanced-curves-ai-mcp-and-web-share Specification

## Purpose
定义高级曲线（Schema 4 与内置 `adv-preset-*` 预设）在 HOYI.AI、Open MCP 与 `website/curve/` Share v3 网页落地页中的全链路只读投影、防降级写入校验与无埋点跨端解析规范。

## Requirements

### Requirement: Full-Stage Schema 4 Read-Only Projection and Built-In Preset Discovery
`DomainReadOnlyQuery`、`AiCurveDetail`、`AiCurveCard` 与 `OpenMcpToolRegistry` MUST 按 `custom + advancedPresets + factory` 顺序返回曲线列表，在 `curves`/`list_curves`、`custom_curve_document`/`get_curve_document`、`presetSlots` 与 `AiCurveCardCollector`（`origin = "advanced_preset"`）中完整识别 `adv-preset-*`，无截断输出 `1...20` 段 Schema 4 配方，且 `bloom` 段 MUST 严禁输出 `targetBar` 或 `targetMlPerSecond`。

#### Scenario: 6-stage mixed advanced curve with bloom projects accurately in AI and MCP
- **WHEN** `DomainReadOnlyQuery` 投影一条 6 段压/流/闷蒸 Schema 4 曲线，且 `AiCurveDetail.read` 查询 `adv-preset-blooming`
- **THEN** 6 段全部返回并带 `mode = "advanced"` 与 `schema = 4`，闷蒸段不含 `targetBar`/`targetMlPerSecond`，`adv-preset-blooming` 返回 `origin = "advanced_preset"`、`readOnly = true` 及去 `id` 的 Schema 4 `copyTemplate`。

### Requirement: Anti-Degradation Write Guard and Proposal Parity Across AI and MCP
`DomainCurveProposalValidator`、`DomainActionProposalValidator`、`DomainEditorDraftTokens`、`AiToolRegistry` 与 `OpenMcpToolRegistry` MUST 拦截传统 Schema 1–3 覆写 Schema 4（报错含 `"schema 4"`），对 Schema 4 走双秤态 `permitsHotSwitchParameters` 校验并放宽曲线字节上限至 `32 KiB` 适配 20 段配方；在 `copy_from_factory`、`propose_preset_slot` 与豆款 `defaultCurveId` 放行 `adv-preset-*`，`propose_curve_meta` 保留 `advancedProfile`，并拒绝删除 `adv-preset-*`。

#### Scenario: Legacy overwrite of Schema 4 is blocked while metadata rename preserves advancedProfile
- **WHEN** 工具提案用 Schema 1 替换已有 Schema 4 `draft-*` 曲线，随后调用 `propose_curve_meta` 改名或 `propose_delete_curve_or_sequence` 删除 `adv-preset-turbo`
- **THEN** 传统降级覆写被拒绝且返回含 `"schema 4"` 的错误，`propose_curve_meta` 完整保留 `advancedProfile`，删除 `adv-preset-turbo` 作为只读内置模板被拒绝。

### Requirement: Web Share v3 Landing Page Decoder and Bilingual Preview
`website/curve/curve.js` 与 `website/curve/curve.css` MUST 升级 `VERSION_V3 = 3` 与 `MAX_SUPPORTED_VERSION = 3`，先验 `CRC-16/CCITT-FALSE` 再判版本（合法 CRC v4+ 抛 `UNSUPPORTED_VERSION`，坏 CRC 或 v0 不抛该码），拒绝尾部冗余字节，以独立视觉样式渲染 1–20 段 SVG 曲线与 3 KPI/段芯片，保留中英双语切换，且 MUST 零 RUM/统计代码。

#### Scenario: Swift Share v3 payloads decode losslessly in Node running website curve.js
- **WHEN** Swift `CurveShareCodec` 编码真实 v1/v2/v3 载荷（含/不含 UUID 与分类、负重量补偿、闷蒸与安全覆写）及合法 CRC v4 帧并交给 Node 执行 `website/curve/curve.js`
- **THEN** 所有 v1/v2/v3 载荷参数 1:1 无损解码，合法 CRC v4 抛出 `UNSUPPORTED_VERSION(4, 3)`，篡改 CRC 报校验失败。
