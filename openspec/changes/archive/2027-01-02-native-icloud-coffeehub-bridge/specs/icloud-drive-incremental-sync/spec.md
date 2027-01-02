## ADDED Requirements

### Requirement: Optional Paid Native Private-Scope Ubiquity Container Transport and Single-Authority Scope
系统 SHALL 在保持现有零权限手工选文件夹同步模式 100% 兼容不变的基础上，支持通过本地签名配置可选启用原生私有域 Ubiquity Container 通道（`NSUbiquitousContainerIsDocumentScopePublic = false`，容器根目录而非 `Documents/`，监听范围严格为 `NSMetadataQueryUbiquitousDataScope`）。当原生共享容器通道激活时，`openhoyi/v1/` MUST 仅读写 OpenHOYI 专属数据域（曲线、序列、高密采样、自适应滞后、便携 AI 会话与壁纸偏好），将豆档、账本流水、冲煮摘要/品鉴与非敏感 AI Profile 四类重叠域交由 `coffee-hub/v1/` 唯一权威源承载，杜绝双域乒乓与墓碑复活。

#### Scenario: Paid native Ubiquity mode routes shared domains exclusively to coffee-hub/v1
- **WHEN** 应用配置了共享原生 Ubiquity 容器并启用原生 iCloud 模式执行一次全量同步
- **THEN** `CloudDriveSyncEngine` SHALL 仅向 `openhoyi/v1/` 写入 OpenHOYI 专属域而跳过 4 类重叠域，重叠域统一由 `CoffeeHubBridgeEngine` 经 `coffee-hub/v1/` 收敛，不产生双域回写冲突或已删豆复活

#### Scenario: Free self-signed build preserves zero-entitlement folder picker behavior unchanged
- **WHEN** 应用未配置付费原生 iCloud Entitlements 或用户选择零权限文件夹同步模式
- **THEN** 系统 SHALL 完全沿用既有的 `SystemFolderPickerPresenter` / 文件拖放授权与全量 `CloudDriveSyncEngine` 同步行为，零功能降级
