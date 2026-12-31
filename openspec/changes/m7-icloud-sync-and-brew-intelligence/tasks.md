# Tasks: m7-icloud-sync-and-brew-intelligence

## 1. OpenSpec 架构与门禁（Phase 1）
- [x] 创建 `openspec/changes/m7-icloud-sync-and-brew-intelligence/`（`proposal.md`、`design.md`、4 份增量 `specs/*/spec.md`、`tasks.md`）。
- [x] 运行 `openspec validate --all --strict --no-interactive` 验证 0 报错 0 警告，并通过 `python3 scripts/audit_public_safety.py` 检查无隐私/路径泄露。

## 2. 模块 A：iCloud Drive 零权限自动增量同步（`HoyiData` / `HoyiAI` / `HoyiApp`）
- [ ] 在 `Sources/HoyiData/Sync/` 实现 `CloudDriveSyncModels.swift`、`CloudDriveSyncMerge.swift` 与 `CloudDriveSyncEngine.swift`（按设备目录隔离写入、`shots/<shotId>` 不可变分片、`assets/bg-<sha256>.jpg`、`NSFileCoordinator`、`.icloud` 按需下载、防 symlink 穿越、豆仓防重扣与全量敏感排除）。
- [ ] 在 `Sources/HoyiAI/Security/PortableAiSessionSync.swift` 实现 AI 会话解密导出、剥离大图/PDF 原件、同步非敏感 `provider_profiles_v1.json` 及对端本机主密钥 + `credentialEpoch` 重加密写回。
- [ ] 在 `Sources/HoyiApp/Devices/` 与 `Sources/HoyiApp/Shell/` 实现 `CloudDriveSyncCoordinator.swift`、`CloudDriveSyncSettingsSection.swift` 与 `AppShellStore+CloudDriveSync.swift`（萃中与 Mock 沙盒严格暂停、去抖 4s 自动同步、失权重连、`.hoyiTypeBoundary()` 与 `>=48×48pt`）。
- [ ] 在 `Tests/HoyiDataTests/CloudDriveSyncTests.swift` 与 `Tests/HoyiAITests/PortableAiSessionSyncTests.swift` 补齐单测并确保 `xcodegen generate && swift test` 全通过。

## 3. 模块 B：首页原地微调、粉液比算重与自适应预测停机（`HoyiSession` / `HoyiData` / `HoyiApp`）
- [ ] 在 `Sources/HoyiSession/` 实现 `OneShotBrewOverride.swift`（温度/液重/默认豆粉重×粉液比/禁用 BBW、工厂与自定义曲线无损覆盖、`maximumWaterMl` 安全放宽、衔接 `1.1.4` `0x11` `96°C` 上限）与 `PredictiveStopPolicy.swift`（`1.5–2.0s` 最小二乘流速斜率、去皮清窗、`<=6.0g` 前瞻硬钳位、保留 `7s` 保护与 `1.5s` 断秤停机、左拨杆 `slot 6/7` 严格 `observeOnly`）。
- [ ] 在 `Sources/HoyiData/AdaptiveStopLagStore.swift` 实现按 `curveId` 分桶的停泵后非阻塞只读 `3.5s` 余滴观测与异常拒收移动平均自学习（`150...2500ms`），严格与 `isShotActiveOrUnsettled` / `machineWritePendingBusy` 解耦。
- [ ] 在 `Sources/HoyiApp/Home/OneShotOverrideSheet.swift` 与 `Sources/HoyiApp/Shell/AppShellStore+BrewOverrides.swift` 实现首页微调入口、状态胶囊、写回模板分支（仅自定义曲线）及安全区/热区适配。
- [ ] 在 `Tests/HoyiSessionTests/PredictiveStopAndOverrideTests.swift` 与 `Tests/HoyiDataTests/AdaptiveStopLagStoreTests.swift` 补齐单测并确保 `xcodegen generate && swift test` 全通过。

## 4. 模块 C：实时 Ghost 参考曲线与粉饼物理诊断（`HoyiData` / `HoyiPresentation` / `HoyiAI` / `HoyiNetwork` / `HoyiApp`）
- [ ] 在 `Sources/HoyiData/ShotPhysicsDiagnostics.swift` 实现平滑降噪、有效主萃取区（`P>=1.5 bar && Q_in>=0.3 mL/s`）阻力/导流度/`dC/dt`/通道尖峰、连秤首滴与机+粉滞留（无秤严格 `nil`）及软件估算段切表。
- [ ] 在 `Sources/HoyiPresentation/Chart/` 实现 `GhostShotProjection.swift` 与 `ShotPhysicsSummaryCard.swift`，并在 `ExtractionView`、`LiveExtractionCanvasChart`、历史单杯详情页与 `AppShellStore+GhostShot.swift` 接入 Ghost 开关、钉选/自动好评推荐与可折叠物理诊断图层（保留 `HorizontalChartScrubOverlay`）。
- [ ] 在 `DomainReadOnlyQuery.swift`、`AiPromptTemplates.swift`（中英双语）与 `OpenMcpToolRegistry.swift` 以 1:1 字段名稳定透出 `physicsDiagnostics` 并附量化与滞留口径说明。
- [ ] 在 `Tests/HoyiDataTests/ShotPhysicsDiagnosticsTests.swift`、`Tests/HoyiPresentationTests/GhostShotProjectionTests.swift` 与 `Tests/HoyiAITests/` 补齐单测（含 1:1 键名断言）并确保 `xcodegen generate && swift test` 全通过。

## 5. 模块 D：社区生态互通、设备保养与冲煮微体验（`HoyiProtocol` / `HoyiData` / `HoyiNetwork` / `HoyiPresentation` / `HoyiApp`）
- [ ] 在 `Sources/HoyiNetwork/Visualizer/VisualizerUploadClient.swift` 与 `Sources/HoyiApp/History/VisualizerUploadSheet.swift` 实现 Visualizer Shot JSON 导出与 Basic Auth 直传（凭证仅存 `CredentialVault` 且列入 `AppBackupSpec.excludedArtifacts`，Mock 零外网）。
- [ ] 在 `Sources/HoyiProtocol/ExternalCurveImporter.swift` 实现 Decent `.tcl`/JSON、GaggiMate JSON、Meticulous JSON 近似导入与强制 `lossyWarnings` 预览确认。
- [ ] 在 `Sources/HoyiData/MaintenanceScheduleStore.swift`、`Sources/HoyiPresentation/BoilerStabilityTracker.swift`、`Sources/HoyiApp/Devices/MaintenanceWizardSheet.swift`、`Sources/HoyiApp/Extraction/PostShotQuickReviewBar.swift` 与 `Sources/HoyiApp/Shell/AppShellStore+EcoCare.swift` 实现保养周期、带蒸汽降温强校验的半自动安全向导、`20s`「锅炉温稳」指示、秤 `<=20%` 低电预警与冲后 3 秒快评条。
- [ ] 在 `Tests/HoyiProtocolTests/ExternalCurveImporterTests.swift`、`Tests/HoyiDataTests/MaintenanceScheduleStoreTests.swift`、`Tests/HoyiNetworkTests/VisualizerUploadClientTests.swift` 与 `Tests/HoyiPresentationTests/BoilerStabilityTrackerTests.swift` 补齐单测并确保 `xcodegen generate && swift test` 全通过。

## 6. 集成、终验与 Release 打包（Phase 2）
- [ ] 合并各模块分支到集成基线并运行 `xcodegen generate && openspec validate --all --strict --no-interactive && swift test`。
- [ ] 运行双模拟器分片 XCUITest（`bash scripts/run_dual_sim_uitests.sh --suite ...` 及里程碑收口 `--full`），核验 iPad Pro 11" 与 iPhone 18 Pro Max 布局、热区与核心交互。
- [ ] 归档 OpenSpec 变更（`openspec archive m7-icloud-sync-and-brew-intelligence --yes`，补全 `openspec/specs/*/spec.md` `## Purpose` 后运行 `openspec validate --all --strict --no-interactive && openspec validate --archived --strict --no-interactive`）。
- [ ] 构建 Release `arm64` App，执行 `python3 scripts/audit_release_stack_depth.py`（`DEMANGLE_BAILOUTS == 0 && MAX_DEMANGLED < 12000`），打包 `build/OpenHOYI-M7-unsigned.ipa` + `build/SHA256SUMS.txt`，并运行全量 `python3 scripts/audit_public_safety.py` 确认 0 命中。
