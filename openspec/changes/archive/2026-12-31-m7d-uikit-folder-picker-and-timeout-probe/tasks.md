# Tasks: m7d-uikit-folder-picker-and-timeout-probe

- [x] 1. 新建 `Sources/HoyiApp/Devices/SystemFolderPickerPresenter.swift`（`@MainActor` 单例、`SecurityScopedFolderSelection`、`UIDocumentPickerViewController(forOpeningContentTypes: [.folder])`、同步获取安全作用域、强持有 delegate/completion、处理取消/下拉关闭/空选异常）
- [x] 2. 加固 `Sources/HoyiData/Sync/CloudDriveFolderAccess.swift`（`authorizeFolderAsync` 支持 `alreadyAccessingSecurityScope`、非原子直接写 + 非点文件 `.tmp` 回退并即时清理、`NSFileCoordinator` 10 秒硬超时取消并抛 `.downloadTimeout`、超时中英文文案映射）
- [x] 3. 升级 `Sources/HoyiApp/Devices/CloudDriveSyncCoordinator.swift`、`BackupFolderCoordinator.swift`、`Shell/AppShellStore+CloudDriveSync.swift`、`CloudDriveSyncSettingsSection.swift` 与 `AppSettingsM1View.swift`（移除两处嵌套 `.fileImporter(.folder)`，接入 `SystemFolderPickerPresenter`、分离 `.fileExporter`/`.fileImporter(.zip)` 宿主、补齐非静默状态反馈与无路径 `cloud_sync.folder_pick` 诊断）
- [x] 4. 补充 `Tests/HoyiDataTests/CloudDriveSyncTests.swift` 单元测试（作用域不提前释放、非原子写与非点文件回退、symlink/非目录拒收、10 秒超时取消与文案映射）
- [x] 5. 补充 `UITests/HoyiAppUITests/M2SettingsAndBackupUITests.swift` 真系统文件选择器弹出与关闭回归用例
- [x] 6. 运行 `xcodegen generate && openspec validate --all --strict --no-interactive && swift test --no-parallel` 与双端模拟器 `bash scripts/run_dual_sim_uitests.sh --suite M2SettingsAndBackupUITests`
- [x] 7. 归档 OpenSpec 变更，构建 Release `arm64` 并通过 `scripts/audit_release_stack_depth.py` 打包 `build/OpenHOYI-v0.7.3-unsigned.ipa` & `build/SHA256SUMS.txt`
- [x] 8. 更新 `README.md`、`README_EN.md`、`website/index.html`、`website/app.js` 至 `v0.7.3`（含真实 SHA-256），跑 `node --check website/app.js` 与全量 `python3 scripts/audit_public_safety.py`，提交本地 `main` 后交由 `@v073-verifier` 终验并发布 `v0.7.3`
