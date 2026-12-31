# Change Proposal: m7d-uikit-folder-picker-and-timeout-probe

## Why
v0.7.2 真机反馈在「自动备份选择目录」与「iCloud Drive 选择同步目录」两处弹出系统文件选择器后点击「打开」完全无反应。根因有三层叠加：一是两处嵌套在 `@Observable` + `.hoyiTypeBoundary()` 视图树中的 SwiftUI `.fileImporter(.folder)` 易因视图重建丢失 `onCompletion` 回调；二是异步 `Task.detached` 之后才调用 `startAccessingSecurityScopedResource()`，导致 FileProvider 安全作用域在回调返回后即失效；三是探针沿用 `.atomic` 临时目录重命名且 `NSFileCoordinator` 缺少硬超时，遇未物化 iCloud 目录会静默挂死。本热修（v0.7.3）彻底根治上述问题。

## What Changes
- **独立 UIKit 目录选择器（`HoyiApp`）**：新增 `SystemFolderPickerPresenter`（`@MainActor` 单例），脱离 SwiftUI 视图树直接由顶层 `UIViewController` 弹出单参 `UIDocumentPickerViewController(forOpeningContentTypes: [.folder])`，在 `didPickDocumentsAt` 返回前同步获取安全作用域并封装为 `SecurityScopedFolderSelection`，完整接管取消、下拉关闭与空选异常。
- **零挂起 FileProvider 兼容探针（`HoyiData`）**：`CloudDriveFolderAccess.authorizeFolderAsync` 支持 `alreadyAccessingSecurityScope: Bool = false`；`probeFolderReadWrite` 废弃 `.atomic` 改为直接写 + 非点文件 `.tmp` 回退并即时清理，为 `NSFileCoordinator` 增加 10 秒硬超时与 `cancel()`，映射明确中文/英文超时提示。
- **设置页两处目录选择统一接入与诊断（`HoyiApp`）**：移除 `CloudDriveSyncSettingsSection` 与 `AppSettingsM1View` 两处嵌套 `.fileImporter(.folder)`，统一接入 `SystemFolderPickerPresenter`，分离手动备份 `.fileExporter` 与恢复 `.fileImporter(.zip)` 宿主，补充取消/失败非静默反馈及无路径敏感脱敏诊断事件 `cloud_sync.folder_pick`。
- **单测与双端真系统选择器 XCUITest**：补充作用域保持、非原子与非点文件回退、超时取消及文案映射单测；在 `M2SettingsAndBackupUITests` 增加真系统文件选择器弹出与关闭回归验证。

## Non-Goals / Out-of-Scope
- 不引入任何 iCloud/CloudKit Entitlement、新 App Target 或第三方依赖。
- 不修改 BLE 协议、固件 `1.1.3`–`1.1.6` 控机白名单、告警阻断掩码 `0xBFFF` 或备份 ZIP Schema。
- 不在诊断日志中记录任何本地路径、目录名、书签字节或密钥。

## Impact
- 受影响模块：`HoyiData`、`HoyiApp`、对应单元测试与 `M2SettingsAndBackupUITests`。
- 验证边界：单测与双模拟器（iPad Pro 11" + iPhone 18 Pro Max）验证 UIKit 选择器弹出/关闭、非原子探针与 10 秒超时取消；真实 iCloud Drive FileProvider 跨设备物化与选目录实测标记为「待真机验收」。
