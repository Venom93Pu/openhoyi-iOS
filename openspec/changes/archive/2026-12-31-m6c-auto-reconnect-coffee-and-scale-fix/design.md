# Design: m6c-auto-reconnect-coffee-and-scale-fix

## 根因分析

1. **主因（永久锁死）**：`AppShellStore.refreshLiveSnapshot` 在 `snap.coffeeState == .failed` 分支无条件将 `failedAddr` 写入 `coffeeAuthFailureAddress`，而 `evaluateAutoConnectIfEligible` 将 `coffeeAuthFailureAddress == coffeeAddr` 视为硬阻断。先开 App 再开咖啡机时，首轮 22 秒 `connectTimeoutMs` 产生 `.failed`（`lastFailure = .connect`），立刻永久锁死后续所有自动连接。
2. **回退扫描泄漏**：`DeviceSession` 超时调用 `driver.disconnect()` 清除 `awaitingConnectScan`，但 `CentralManagerCoordinator` 未收到同步通知，`connectFallbackScanActive` 保持 `true` 且底层扫描维持 `AllowDuplicatesKey: false`，导致后续重连不会重启扫描。
3. **取消连接计数偏移**：对 `.connecting` 态外设调用 `cancelPeripheralConnection` 在 iOS CoreBluetooth 不会触发 `didDisconnectPeripheral`，累加 `pendingLocalCancels` 会导致下轮重连进入不必要的 `suppressedOldDisconnects`。
4. **前台等待盲区**：`AutoConnectRolePolicy` 的 `[5s, 15s, 30s]` 退避使连续关机等待后出现 30 秒空窗，且回前台或兄弟设备连上时未调用 `requestSoon` 立即尝试。

## 设计方案

1. **失败分类纯策略（`HoyiSession/AutomaticConnectionGate.swift`）**
   - 新增 `CoffeeAutoConnectFailureDecision` 与 `CoffeeAutoConnectFailurePolicy.evaluate(failure:hasPendingNewPassword:)`:
     - `.auth` → `blockAutoConnectForAuth = true`, `retryKind = .standardBackoff`
     - `.protocolTimeout` 且 `hasPendingNewPassword == true` → `blockAutoConnectForAuth = true`, `retryKind = .standardBackoff`
     - `.connect` → `blockAutoConnectForAuth = false`, `retryKind = .connectTimeout`
     - `.other` / `nil` / 既有密码 `.protocolTimeout` → `blockAutoConnectForAuth = false`, `retryKind = .standardBackoff`
   - `AutoConnectRolePolicy` 保留既有 `manualDisconnectPauseMs = 300_000` 与 `retryBackoffScheduleMs = [5_000, 15_000, 30_000]` 零破坏，新增：
     - `unreachableRetryDelayMs = 3_000`、`recordConnectTimeout(nowMs:)`（不累加 `consecutiveFailures`，安排 3 秒后开始下一轮 22 秒硬件卸载监听窗口，保持 ~88% 在线监听覆盖率）；
     - `requestSoon(nowMs:)`（仅在未处于 `isPaused` 手动断开暂停期时，将待命 `nextAllowedAttemptAtMs` 缩短至 `nowMs`，绝不绕过 5 分钟手动暂停）。
2. **传输层与桥接层（`HoyiBluetooth`）**
   - `LiveRuntimeSnapshot` 新增可选字段 `coffeeLastFailure: CoffeeSessionFailure? = nil`（透传 `coffeeSession.lastFailure`）。
   - `CentralManagerCoordinator` 新增 `syncConnectFallbackScanState()`：若当前无任何等待回退扫描的驱动且 `connectFallbackScanActive == true`，立即停止扫描并复位标志；若存在等待驱动且无外部/手动扫描占用，立即启动扫描。
   - `LiveRuntimeBridge` 在 `handleCoffeeStateChanged` / `handleScaleStateChanged` 进入 `.disconnected` / `.failed` 时异步调用 `coordinator.syncConnectFallbackScanState()`。
   - `CoreBluetoothCentralBackend.disconnect(peripheralID:)` 检查 `handle.peripheral.state`：仅当为 `.connected` 或 `.disconnecting` 时调用 `disconnectTracker.recordLocalDisconnect(for:)`；对 `.connecting` / `.disconnected` 仍调用 `cancelPeripheralConnection` 取消在途连接并清理 `retainedPeripherals`，不污染 `disconnectTracker`。
3. **应用层与界面提示（`HoyiApp`）**
   - `AppShellStore` 缓存 `coffeeLastFailure: CoffeeSessionFailure?`，在 `refreshLiveSnapshot` 中按 `CoffeeAutoConnectFailurePolicy` 判定是否设置 `coffeeAuthFailureAddress` 及调用 `recordConnectTimeout` vs `recordFailure`；电子秤由 `.connecting -> .failed` 同样使用 `recordConnectTimeout`；回前台（`handleForegroundStateChange(isActive: true)`）及咖啡机/电子秤任一方新进入 `.ready` 时对另一方调用 `requestSoon(nowMs:)`。
   - `DeviceConnectionView` 仅在 `store.coffeeAuthFailureAddress != nil` 时展示红底密码认证失败告警卡；当 `store.coffeeState == .failed && store.coffeeAuthFailureAddress == nil` 时展示温和提示“未检测到咖啡机，开机后将自动连接”。

## 验证边界

- **单测已验**：`HoyiSessionTests`（失败分类、3 秒关机重连、`requestSoon` 不绕过手动暂停）与 `HoyiBluetoothTests`（`coffeeLastFailure` 透传、回退扫描超时释放与二次重连、先开 App 关机超时后开机自动连上 `.ready` 完整仿真、`PeripheralDisconnectTracker` 回归）。
- **待真机验收**：真实 iPad/iPhone 上先开 App 等待超过 22 秒/60 秒后再开 HOYI 咖啡机与蓝牙电子秤的实机自动回连表现。
