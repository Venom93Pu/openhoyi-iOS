# Change Proposal: m7c-icloud-picker-unlimited-ai-report-share-sync

## Why
v0.7.1 真机实测暴露四类高频痛点：一是在自签零 Entitlement 架构下，嵌套 Sheet 打开 `UIDocumentPickerViewController` 叠加主线程前置 `lstat`/POSIX `open` 探针，导致部分 iCloud Drive 目录无法选中或被误判不可写；二是 HOYI.AI 深度分析仍受默认 32 次工具调用、240s 总时长与小分页限制，复杂跨杯诊断易提前截断；三是 AI 分析报告缺少导出高清长图及与历史萃取曲线灵活组合分享的能力；四是 AI 分析报告仅散落于加密对话流，无法独立跨设备同步或供未配置 API Key 的对端设备直接阅读与分享。本变更（M7c / v0.7.2）统一根治上述四项短板。

## What Changes
- **iCloud 目录选择与读写探针根治（`HoyiApp`）**：将 `CloudDriveSyncSettingsSection` 与 `AppSettingsM1View` 目录选择升级为 SwiftUI 原生 `.fileImporter(.folder)` 并增加子文件夹操作引导；`CloudDriveSyncCoordinator` / `BackupFolderCoordinator` 改用异步后台 `Task.detached`，先执行 `NSFileCoordinator` 再做 Foundation 资源属性与原子写探针校验、书签降级容错、首次选定自动启用同步并展示清晰错误诊断。
- **解除 AI 分析默认资源硬上限与分页提效（`HoyiAI` + `HoyiData`）**：`AiRequestBudgetConfiguration` 6 项上限改为可选且默认 `nil`（保留显式有界配置兼容），流空闲读超时放宽至 `180s`，保留用户取消与 200k 自动压缩；`extraction_history` 默认 `limit` 提至 `50`、上限提至 `200` 并对齐 schema 与提示词。
- **AI 报告高清长截图与历史曲线双向组合分享（`HoyiApp` + `HoyiPresentation`）**：新增 `AiReportPosterRenderer` 与 `AiReportShareWorkbenchView`，支持 1080px 宽动态高长图渲染、瓷白/深黑主题及可选附带 6+1 萃取曲线、豆种品鉴、粉饼状态与署名；在 AI 气泡、历史详情点评卡及 `ShotShareWorkbenchView` 打通双向可选项入口。
- **AI 分析报告独立持久化与 iCloud 增量同步（`HoyiData` + `HoyiAI` + `HoyiApp`）**：新增 `AiAnalysisReportStore`（`<root>/files/ai_analysis_reports_v1.json` 并入 `AppBackupSpec.coreFiles`）与每设备 `devices/<deviceId>/ai_reports.json` LWW+墓碑同步，AI 产出分析自动保存，对端无 API Key 亦可完整阅读与分享。

## Non-Goals / Out-of-Scope
- 不引入任何 iCloud/CloudKit Entitlement、新 App Target、Extension 或第三方 SDK。
- 不修改 BLE 协议字节、固件 `1.1.3`–`1.1.6` 控机白名单、告警掩码 `0xBFFF` 或 23 组偏好备份结构。
- 不向 AI 授予静默写盘或控机权限，不同步 API Key、凭证、BLE UUID 或图片原文件。

## Impact
- 受影响模块：`HoyiData`、`HoyiAI`、`HoyiPresentation`、`HoyiApp` 及对应单测与双端模拟器 XCUITest。
- 验证边界：单测与双模拟器验证逻辑、合并、渲染及 UI 交互；真实 iCloud Drive FileProvider 选目录与真机多端实时同步、实网长推理及相册写入权限标记为「待真机验收」。
