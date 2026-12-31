# Tasks: m6c-auto-reconnect-coffee-and-scale-fix

## 1. OpenSpec 规格先行
- [x] 1.1 创建 `openspec/changes/m6c-auto-reconnect-coffee-and-scale-fix/` 并通过 `openspec validate m6c-auto-reconnect-coffee-and-scale-fix --strict --no-interactive`

## 2. TDD 失败回归测试先行
- [x] 2.1 在 `Tests/HoyiSessionTests/M4SessionPoliciesTests.swift` 新增 `CoffeeAutoConnectFailurePolicy`、`recordConnectTimeout`（3 秒）与 `requestSoon`（不绕过 5 分钟手动暂停）回归单测并确认先失败
- [x] 2.2 在 `Tests/HoyiBluetoothTests/M6cAutoReconnectTests.swift` 新增完整端到端回归测试：先开 App 关机 22 秒超时（`.connect`）→ 释放回退扫描 → 开机自动重连至 `.ready`；真 `.auth` 失败仍阻断；电子秤兄弟路径超时后开机重连

## 3. 根因修复（HoyiSession + HoyiBluetooth + HoyiApp）
- [x] 3.1 更新 `Sources/HoyiSession/AutomaticConnectionGate.swift` 新增 `CoffeeAutoConnectFailurePolicy`、`AutoConnectRolePolicy.unreachableRetryDelayMs`、`recordConnectTimeout(nowMs:)` 与 `requestSoon(nowMs:)`
- [x] 3.2 更新 `Sources/HoyiBluetooth/CoreBluetoothGattDriver.swift`、`Sources/HoyiBluetooth/CentralManagerCoordinator.swift` 与 `Sources/HoyiBluetooth/LiveRuntimeBridge.swift`（透传 `coffeeLastFailure`、超时收口回退扫描、`.connecting` 取消不污染 `disconnectTracker`）
- [x] 3.3 更新 `Sources/HoyiApp/Shell/AppShellStore.swift` 与 `Sources/HoyiApp/Devices/DeviceConnectionView.swift`（按失败类型决定是否锁 `coffeeAuthFailureAddress`、3 秒关机快联、回前台/兄弟就绪 `requestSoon`、区分密码失败与等待开机提示）

## 4. 全量门禁验收
- [x] 4.1 运行 `openspec validate --all --strict --no-interactive`（0 报错 0 警告）
- [x] 4.2 运行 `swift test --no-parallel`（全部 8 个 SwiftPM target 全绿）
- [x] 4.3 运行 Mock iOS Simulator `xcodebuild` 编译验收与 `python3 scripts/audit_public_safety.py --fast`（0 findings）
