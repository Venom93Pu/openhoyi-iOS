# Tasks: v0.11.0 吧台活体中控与高级曲线编辑器措辞升级

## Task 2: 本机偏好与三温区升温斜率存储（`HoyiData`）
- [ ] 2.1 在 `Tests/HoyiDataTests/BaristaPresencePreferencesTests.swift` 编写单测：覆盖默认值、合法/越界原始值容错回退、3 温区斜率 `2.0...40.0` 钳位、`live/` vs `mock-sandbox/` 隔离，以及 `PreferenceGroup.allCases.count == 23` 与 `AppBackupSpec.allPreferences` 未受污染。
- [ ] 2.2 新增 `Sources/HoyiData/BaristaPresencePreferences.swift`：实现 `PreheatReadyAlertMode`、`BrewAcousticRadarMode`、`CupWakeDestination`、`BaristaPresenceSettings`、`PreheatSlopeProfile` 与 `BaristaPresencePreferencesStore`（`"barista_presence_v1"`、`"preheat_slope_v1"`）。
- [ ] 2.3 运行 `swift test --filter "BaristaPresencePreferencesTests|M5bSandboxAndBackupIsolationTests"` 验证全绿并提交。

## Task 3: 纯 Swift 状态机与双语文案策略（`HoyiPresentation`）
- [ ] 3.1 在 `Tests/HoyiPresentationTests/V011BaristaPresenceAndCopyTests.swift` 编写全套单测，固定全部 5 项高危审查点（亮度捕获/恢复、非零末段补偿自动展开、预热冷机门槛/去重/微调不误报、9→6 bar 热切 2.5s 抑制与稳压线性阻力 `R = P / Q_in` 通道提醒、桌震/漂移/拿杯重锁基线与放杯唤醒）。
- [ ] 3.2 新增 `Sources/HoyiPresentation/PreheatEtaEstimator.swift`、`BrewAcousticRadarPolicy.swift`、`CupWakeDetector.swift`、`BarStandbyDimPolicy.swift`、`AdvancedCurveEditorCopyPolicy.swift`，并在 `Sources/HoyiPresentation/HoyiLocalization.swift` 补齐 v0.11.0 自然中英双语词条。
- [ ] 3.3 运行 `swift test --filter HoyiPresentationTests` 验证全绿并提交。

## Task 4: 原生音频合成、后台本地通知、亮度控制器与 `AppShellStore` 接入（`HoyiApp`）
- [ ] 4.1 新增 `Sources/HoyiApp/Media/BrewAcousticSynthPlayer.swift`（纯内存 44.1kHz 16-bit mono WAV `< 150 KB`，后台串行 `DispatchQueue`，`.ambient + .mixWithOthers`，支持 `.chimeVoice` 轻声播报）。
- [ ] 4.2 新增 `Sources/HoyiApp/Shell/PreheatReadyNotificationBridge.swift`（选项 1A：`UNUserNotificationCenter` 固定 ID `"openhoyi.preheat.ready"`，零冷启动弹框，仅 `live` 且 `scenePhase != .active` 推送，去重且权限被拒优雅降级）与 `Sources/HoyiApp/Shell/ScreenBrightnessController.swift`（多场景安全捕获与无条件归还）。
- [ ] 4.3 新增 `Sources/HoyiApp/Shell/AppShellStore+V011BaristaPresence.swift` 并在 `AppShellStore.swift` / `AppShellStore+M2.swift` 轻量接线（沙盒加载、0x40 预热喂数与斜率落盘、萃取声学雷达喂数、10Hz 秤放杯监听、`selectAndSaveCustomCurve`）。
- [ ] 4.4 运行 `xcodegen generate && xcodebuild -project OpenHOYI.xcodeproj -scheme OpenHOYI-Mock -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build` 验证编译通过（不提交 `.xcodeproj`）并提交。

## Task 5: 首页预热胶囊、0pt 侧栏同步、5×7 OLED 护眼暗屏与设置页 UI（`HoyiApp`）
- [ ] 5.1 升级 `Sources/HoyiApp/Devices/MaintenanceWizardSheet.swift`（`BoilerStabilityBadgeView` 四阶段展示 + `.hoyiTypeBoundary()` Popover，保留 `boiler_stability_stable_badge`）并在 `Sources/HoyiApp/Home/HomeView.swift` 接线（严禁改动 `BoilerTemperatureDialView` 高度）。
- [ ] 5.2 更新 `Sources/HoyiApp/Shell/PreheatShellStatusCard.swift`：接入单行 `etaInlineText`，严格维持 `90pt`/`82pt` 与 `0pt` 几何不变式（被动升温维持 `.standby`）。
- [ ] 5.3 新增 `Sources/HoyiApp/Home/BarStandbyDimOverlayView.swift`（纯黑 `#000000`、`StudioDotMatrixView(..., showOffDots: false)`、60s `±4pt` 微移、`.hoyiTypeBoundary()`），并在 `BarStandbyDashboardView.swift` 与 `AdaptiveRootShell.swift` 落实现网选项 2A 分层唤醒及全路径亮度恢复。
- [ ] 5.4 在 `Sources/HoyiApp/Settings/SettingsView.swift` 新增「吧台体验与提醒」分区（`.hoyiTypeBoundary()`、`>= 48×48pt` 控件及通知被拒平静提示），运行 `xcodegen generate` + `OpenHOYI-Mock` 模拟器构建验证并提交。

## Task 6: 萃取声学雷达胶囊与高级/传统曲线编辑器措辞升级（`HoyiApp`）
- [ ] 6.1 更新 `Sources/HoyiApp/Extraction/ExtractionView.swift`：顶栏右侧新增 `48×48pt` `extraction_acoustic_radar_toggle` 三态胶囊与 3 根发声微竖条，主指标/曲线/急停零位移。
- [ ] 6.2 升级 `Sources/HoyiApp/Curves/AdvancedCurveEditorView.swift`：统一 `传统 | 高级` 胶囊、辅助三胶囊（`套用模板 ▾` 确认弹窗与 `仅 App ⓘ`）、2×2 概要格、单段动作实时释义（严禁引入大号点阵目标数值，保留 `HoyiNumericStepperRow`）、末段/非末段分层切段文案与上下文提示、单行折叠「安全兜底」（末段非零补偿自动展开）及常规/AI 审阅分轨底栏，每静态分区包裹 `.hoyiTypeBoundary()` 且零 `LazyVGrid`。
- [ ] 6.3 同步升级 `Sources/HoyiApp/Curves/CustomCurveEditorView.swift`（顶栏 `传统 | 高级` 胶囊保留 `custom_curve_upgrade_to_advanced_button` 与 `语义向导 | 专业分段`，补齐常规「保存并使用 →」）与 `Sources/HoyiApp/Home/CurvesM1PickerView.swift` 一致措辞，编译 `OpenHOYI-Mock` 验证并提交。

## Task 7: 全量验证、Release 栈深审计、OpenSpec 归档与文档同步
- [ ] 7.1 运行 `xcodegen generate && openspec validate --all --strict --no-interactive && swift test`，确认全部 8 个 SwiftPM 测试目标 100% 通过。
- [ ] 7.2 运行 `bash scripts/run_dual_sim_uitests.sh --suite CoreBrewFlowUITests,M2CurvesAndSequencesUITests,M5bAiWorkbenchUITests,M5cDeviceHubLanUITests,M6bExperienceUITests`（`--workers 2`），验证 iPad 与 iPhone 18 Pro Max 双端 5/5 套件通过。
- [ ] 7.3 运行 Release `arm64` 构建与 `python3 scripts/audit_release_stack_depth.py build/DerivedDataShared/Build/Products/Release-iphoneos/OpenHOYI.app/OpenHOYI`，确认 `DEMANGLE_BAILOUTS == 0` 且 `MAX_DEMANGLED < 12,000`。
- [ ] 7.4 勾选全部任务后执行 `openspec archive v011-barista-presence-and-advanced-curve-copy --yes`（替换任何 `TBD` 占位），同步 `README.md`、`README_EN.md`、`website/index.html`、`website/app.js`（如实区分自动化已验与 `待真机验收`），并运行 `openspec validate --all --strict --no-interactive`、`openspec validate --archived --strict --no-interactive`、`plutil -lint Config/Info.plist`、`node --check website/app.js`、`node --check website/curve/curve.js`、`node scripts/test_web_curve_v3.mjs` 与 `python3 scripts/audit_public_safety.py` 全绿后提交。
