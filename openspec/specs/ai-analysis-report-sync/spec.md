# ai-analysis-report-sync Specification

## Purpose
规范独立 AI 分析报告的本地持久化存储（`AiAnalysisReportStore`、`files/ai_analysis_reports_v1.json` 纳入核心备份文件且不改 23 组偏好结构）、助手有效分析自动去重保存、每设备 `devices/<deviceId>/ai_reports.json` 基于 LWW 与墓碑的 iCloud Drive 增量合并，以及对端无 API Key 设备的离线阅读与分享能力，同时严格守住密钥与图片零同步、Mock 沙盒隔离及活跃萃取暂停同步红线。

## Requirements

### Requirement: Independent Persistent AI Analysis Report Store and Automatic Capture
`AiAnalysisReportStore` SHALL persist `AiAnalysisReport` records in `<root>/files/ai_analysis_reports_v1.json` (in `AppBackupSpec.coreFiles`, keeping 23 preference groups) with upsert, tombstone deletion, `reports(forShotId:)`, disk reload, and a 500-report cap. `AppAiCoordinator` MUST auto-save completed substantive assistant analyses deduplicated by turn/message ID, MUST isolate `.mock` under `mock-sandbox/`, and MUST exclude API keys, credentials, and image binaries.

#### Scenario: Substantive AI analysis automatically persists and isolates Mock sandbox
- **WHEN** an assistant turn completes a single-shot or multi-shot coffee analysis in `.live` or `.mock` mode
- **THEN** `AiAnalysisReportStore` SHALL upsert the deduplicated text-only `AiAnalysisReport` into the active sandbox's `files/ai_analysis_reports_v1.json` without storing keys or image binaries, and `.mock` writes MUST NEVER touch `live/`

### Requirement: Cross-Device iCloud Drive Sync and Keyless Peer Readability for AI Reports
iCloud Drive sync SHALL write each device's reports to `devices/<deviceId>/ai_reports.json`, merging across devices by `report.id` + `updatedAtMs` LWW with `SyncTombstone`, counting reports in `CloudDriveSyncSummary`, and reloading `AiAnalysisReportStore` after sync. Synced reports MUST remain readable and shareable on peer devices without configured AI API keys, while preserving `isShotActiveOrUnsettled` sync pause and hardware safety invariants.

#### Scenario: Two devices merge AI reports and tombstones deterministically without peer API keys
- **WHEN** Device A creates and updates reports, Device B deletes one report with a newer tombstone while having no AI API key configured, and both sync via iCloud Drive
- **THEN** deterministic merge SHALL converge both devices to the latest `updatedAtMs` report bodies and honor the deletion tombstone, and Device B SHALL view and share remaining synced reports locally with zero outbound AI calls (live two-device iCloud sync verified on device)
