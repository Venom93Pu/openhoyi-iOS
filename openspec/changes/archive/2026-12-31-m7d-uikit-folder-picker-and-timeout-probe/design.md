# Design: m7d-uikit-folder-picker-and-timeout-probe

## 1. 根因剖析

1. **SwiftUI 嵌套 `.fileImporter(.folder)` 回调丢失**：`AppSettingsM1View` 与 `CloudDriveSyncSettingsSection` 均挂在高频更新的 `@Observable`（`AppShellStore`）与 `.hoyiTypeBoundary()` 子树内，且 `AppSettingsM1View` 根部还挂载了 `.fileExporter(.zip)` 与 `.fileImporter(.zip)`。iOS 实机上模态弹出/关闭期间视图树重建，导致嵌套 `.fileImporter` 的 `onCompletion` 闭包静默丢弃。
2. **安全作用域异步漂移**：`UIDocumentPickerViewController` 回调给 App 的目录 URL 仅在 `documentPicker(_:didPickDocumentsAt:)` 同步调用期保证可获取安全作用域；延后至 `Task.detached` 再调用 `startAccessingSecurityScopedResource()` 在部分 iOS 版本/FileProvider 下直接失败或已被系统回收。
3. **FileProvider 原子写冲突与 `NSFileCoordinator` 无限阻塞**：`Data.write(to:options:.atomic)` 会在目标目录旁创建隐藏临时目录并执行 `rename`，部分 FileProvider 卷会直接拒写；且 `NSFileCoordinator.coordinate(writingItemAt:options:.forMerging)` 对未物化 iCloud 目录缺乏上限超时，若云端协调卡死会导致按钮永远停在「正在检查目录…」。

## 2. 架构设计

### 2.1 `SystemFolderPickerPresenter`（`Sources/HoyiApp/Devices/SystemFolderPickerPresenter.swift`）
- `@MainActor final class SystemFolderPickerPresenter: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate`，提供 `static let shared`。
- `SecurityScopedFolderSelection`（`@unchecked Sendable`）：不可变持有 `url: URL` 与 `accessed: Bool`，使用 `NSLock` 保证 `release()` 幂等调用 `url.stopAccessingSecurityScopedResource()`，并在 `deinit` 兜底释放。
- `presentFolderPicker(completion: @escaping @MainActor (FolderPickOutcome) -> Void)`：
  - 若已有存活 `activePicker` 正在展示则返回 `.failed(.alreadyPresenting)`；若旧实例已非展示态则先清理再弹出；
  - 遍历前台活跃 `UIWindowScene` 的 `keyWindow`（回退首个可见 window）并沿 `presentedViewController` 链找到最顶层可承载 `UIViewController`，缺失时立即回传 `.failed(.presenterUnavailable)`；
  - 使用官方单参 `UIDocumentPickerViewController(forOpeningContentTypes: [.folder])`（严禁传 `asCopy`），配置 `delegate = self`、`allowsMultipleSelection = false`、`shouldShowFileExtensions = true`、`modalPresentationStyle = .formSheet`、`presentationController?.delegate = self`；
  - 在 `documentPicker(_:didPickDocumentsAt:)` 返回前同步执行 `let accessed = url.startAccessingSecurityScopedResource()` 并封装为 `SecurityScopedFolderSelection` 回传 `.picked(selection)`；若 `urls` 为空回传 `.failed(.emptySelection)`；
  - 处理 `documentPickerWasCancelled` 与 `presentationControllerDidDismiss`，确保任意路径单次回调并释放持有引用。

### 2.2 `CloudDriveFolderAccess` 加固（`Sources/HoyiData/Sync/CloudDriveFolderAccess.swift`）
- `authorizeFolderAsync(url: URL, alreadyAccessingSecurityScope: Bool = false, probeTimeoutSeconds: TimeInterval = defaultCoordinatorTimeoutSeconds) async throws -> AuthorizedFolder`：
  - `alreadyAccessingSecurityScope == true` 时信任调用方已同步持有作用域，不在函数内 `start/stop`；`false` 时保持原内聚 `start + defer stop` 行为兼容单测与直接调用。
  - 在作用域活跃期先执行目录读写探针，再创建书签（`.minimalBookmark` 优先，失败回退 `[]`）。
- `probeFolderReadWrite(at:timeoutSeconds:)`（默认 `10.0s`）：
  - 在后台 GCD 队列执行 `NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt:options:.forMerging)`，调用方通过 `DispatchSemaphore.wait(timeout:)` 等待；
  - 超时立即置位 `timedOut` 标记、调用 `coordinator.cancel()` 并抛出 `CloudDriveSyncError.downloadTimeout("folder_probe_timeout")`，彻底杜绝挂死；
  - 探针写入改用非原子直接写 `Data("ok".utf8).write(to: hiddenProbeURL, options: [])` 并 `defer` 删除；若隐藏点文件 `.openhoyi-sync-probe-<uuid>` 写失败，自动回退尝试一次可见临时文件 `openhoyi-sync-probe-<uuid>.tmp` 并 `defer` 立刻删除。
- `userFacingFolderErrorMessage(for:localeIsZh:)`：新增 `.downloadTimeout` 专用中英文提示，含非敏感代码 `CLOUD_TIMEOUT`，严禁泄露路径。

### 2.3 设置页双入口接入与脱敏诊断
- `CloudDriveSyncSettingsSection` 与 `AppSettingsM1View` 删除嵌套 `.fileImporter(.folder)`，统一改为调用 `SystemFolderPickerPresenter.shared.presentFolderPicker`，在 `Task { @MainActor in defer { selection.release() } ... }` 内调用 `selectCloudDriveSyncFolder(..., alreadyAccessingSecurityScope: true)` / `backupCoordinator.selectFolder(..., alreadyAccessingSecurityScope: true)`。
- 取消与失败均输出清晰界面状态；同步记录闭集无路径诊断事件 `cloud_sync.folder_pick`（仅含 `target` / `outcome` / `errorCode` / `scopeAccessed`）。
- 将 `AppSettingsM1View` 根级手动导出 `.fileExporter(.zip)` 与恢复 `.fileImporter(.zip)` 拆分到两个独立 `Color.clear` 背景宿主，避免彼此或与 `.sheet` 发生 SwiftUI 模态冲突，并同步为 `.zip` 恢复获取安全作用域。

## 3. 验证策略
- 单元测试（`Tests/HoyiDataTests/CloudDriveSyncTests.swift`）：覆盖 `alreadyAccessingSecurityScope` 开关、非原子写与非点文件回退、symlink/文件/只读拒收、超时取消抛出 `.downloadTimeout` 及中英文错误文案映射。
- 双模拟器 XCUITest（`M2SettingsAndBackupUITests`，iPad Pro 11" + iPhone 18 Pro Max）：点击 `settings_backup_select_folder_button` 断言系统文件选择器真实弹出（系统按钮/标签出现），关闭后页面恢复响应且无异常告警。
- Release `arm64` 栈深度审计（`DEMANGLE_BAILOUTS == 0`、`MAX_DEMANGLED < 12,000`）与全量公开仓隐私审计（`0 findings`）。
