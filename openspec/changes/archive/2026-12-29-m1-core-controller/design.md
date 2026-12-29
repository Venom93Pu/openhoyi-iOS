# Design: M1 咖啡台核心中控（Universal iPad + iPhone）

完整架构设计见 [2026-12-29-ipad-architecture-design.md](../../../docs/superpowers/specs/2026-12-29-ipad-architecture-design.md)，M1 分步执行计划见 [2026-12-29-m1-core-controller.md](../../../docs/superpowers/plans/2026-12-29-m1-core-controller.md)。

## 关键架构决策
1. **纯 Swift 独立私有仓 + 上游只读同步**：仅约 5.7% 代码可低成本 KMP 共享，单栈 Swift + 黄金字节向量对拍维护成本最低，且零上游合并冲突。
2. **SwiftPM 零 UI 核心分层**：`HoyiProtocol`、`HoyiSession`、`HoyiDiagnostics`、`HoyiData`、`HoyiPresentation`、`HoyiBluetooth` 均可直接在 macOS Swift 6.4+ CLI 执行 `swift test` 验收；`HoyiApp` 单 Target 承载 Universal SwiftUI 界面（`TARGETED_DEVICE_FAMILY = "1,2"`，兼容 iPad 与 iPhone 18 Pro Max）。
3. **CoreBluetooth 身份与安全屏障适配**：用 `DeviceIdentity` 统一规范大写 UUID（原生连接与恢复记录）及只读兼容 Android 历史 MAC；持久化安全屏障使用 POSIX `F_FULLFSYNC` 先写 `marker` 再写 `record`，配合内存 `Ownership` 令牌防止旧回调误清重建记录。
4. **Universal 响应式与安全区**：基于窗口尺寸统一决策（`!portrait && width >= 600pt` 侧栏 Rail，`width >= 840pt && height >= 360pt` 双栏；iPhone 18 Pro Max 竖屏 `440×956pt` 走底栏单栏并避让顶部系统灵动岛与底部 Home Indicator，横屏 `956×440pt` 支持大屏曲线/紧凑双栏）。
5. **个人自签边界**：`Config/LocalSigning.xcconfig` 严格 `.gitignore`；Mock 沙盒落盘 `Application Support/mock-sandbox/`，开启时强断真实 BLE，不消耗第二个免费自签 App ID。
