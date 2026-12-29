# m3-native-ios-ui-polish Specification

## Purpose
定义 OpenHOYI iOS / iPadOS 原生界面精修（M3 UI Polish）的原生系统排版、三层表面与连续同心圆角、频率受控动效与触觉反馈、通透自适应壳层、首页去重 Bento 仪表盘与多端工作台原生化标准，确保全部硬件安全与视觉不变量零降级。

## ADDED Requirements

### Requirement: Native Apple System Typography and Portrait Scaling Activation
`HoyiPresentation` and `HoyiApp` SHALL render UI copy using native iOS/iPadOS system typography (`PingFang SC`, `SF Pro`, and `SF Pro Rounded` with `.monospacedDigit()` for dials and live telemetry), MUST keep independent 3-tier scaling (`0.9x/1.0x/1.1x`, locked `.dynamicTypeSize(.medium)`) and weight whitelist (`300/400/500/550/700`), SHALL invoke `resolvePortraitSpec` (including `.metricHero`) on portrait screens, and MUST preserve upstream font asset sync compatibility.

#### Scenario: Portrait iPhone and landscape iPad resolve distinct typography without Dynamic Type drift
- **WHEN** the user toggles system Dynamic Type to XXL and switches app font scale between `small`, `medium`, and `large` on iPhone 18 Pro Max (`440×956pt`) and iPad Pro 11-inch (`1194×834pt`)
- **THEN** UI text uses `PingFang SC`/`SF Pro` with `SF Pro Rounded` tabular digits on dials and live metrics, portrait titles and `metricHero` scale via `resolvePortraitSpec`, and system Dynamic Type never compounds app scaling

### Requirement: Tonal Surface Depth, Continuous Concentric Corners, and Hairline Separators
`HoyiApp` SHALL replace pervasive `1pt` wireframe box borders with a 3-tier tonal surface hierarchy (page backdrop, elevated continuous-corner cards, borderless tonal inner cells), MUST use `style: .continuous` concentric corner radii and `1 / displayScale` hairline separators across chrome and grouped rows, and SHALL retain semantic high-contrast borders exclusively for blocking alarms, warnings, and active selection clarity.

#### Scenario: Nested cells eliminate double-border noise while alarms remain high-contrast
- **WHEN** `HomeView`, `ExtractionView`, `CurvesM1PickerView`, `BeansWorkbenchView`, and `HistoryListAndDetailView` render in light, dark, and photo-wallpaper modes
- **THEN** cards and inner tiles use continuous corners with zero inner `1pt` wireframe borders, chrome separators render at display hairline thickness, and blocking alarm or warning cards retain prominent semantic borders

### Requirement: Role-Based Press Feedback, Frequency-Gated Motion, and Accessibility Degradation
`HoyiApp` SHALL replace unstyled plain buttons with semantic `HoyiButtonStyle` variants (subtle ease-out press on buttons, background highlight only on list rows), MUST enforce motion frequency gates (zero slide/spring on tab switches, `<=150ms` press feedback) with explicit-action `.sensoryFeedback` haptics, and SHALL degrade materials to opaque fills under `accessibilityReduceTransparency` and suppress scale/slide under `accessibilityReduceMotion`.

#### Scenario: Tactile controls respond cleanly and honor iOS accessibility preferences
- **WHEN** the user taps boiler `±1°C`, toggles heating, taps emergency stop, switches tabs, or enables Reduce Motion and Reduce Transparency in iOS Settings
- **THEN** interactive controls provide immediate visual and haptic feedback without animating tab switches or squishing list rows, and accessibility toggles gracefully switch to opaque chrome and opacity-only transitions

### Requirement: Translucent Adaptive Chrome and Multi-Device Spatial Proportions
`AdaptiveRootShell` and `ExtractionView` SHALL render edge-to-edge translucent `Material` chrome and bottom action dock (preserving photo-wallpaper readability scrims), MUST preserve `PreheatShellStatusCard` `0pt` geometry invariance and `>=48×48pt` (`>=48×56pt` primary) targets inside safe areas, SHALL center iPad portrait (`834×1194pt`) single-column content (`<=720pt`), and MUST eliminate stacked double headers on narrow iPhone viewports.

#### Scenario: iPad 11-inch portrait/landscape and iPhone 18 Pro Max maintain balanced proportions
- **WHEN** the app runs on iPad Pro 11-inch (`1194×834pt` / `834×1194pt`), iPad Pro 13-inch, and iPhone 18 Pro Max (`440×956pt` / `956×440pt`)
- **THEN** Rail (`80..104pt`) and Bottom Bar switch strictly at existing breakpoints, `PreheatShellStatusCard` delta stays `0pt`, iPad portrait content stays centered (`<=720pt`), iPhone Beans avoids double headers, and emergency stop stays unobstructed

### Requirement: Deduplicated Home Bento Dashboard and Live Extraction Cockpit
`HomeView` SHALL remove the duplicate 2×2 reading card beneath the dual boiler dials while elevating dial pressure legibility (`.caption`, high contrast) and outer stale-telemetry status without shifting dial geometry (`0pt` in-place target readback, zero confirmation row/toast), and `ExtractionView` SHALL highlight the 4 immutable-color live metrics above a refined 60fps `Canvas` plot while keeping all hardware safety gates untouched.

#### Scenario: Boiler target adjustment updates strictly in place with zero duplicate telemetry cards
- **WHEN** the user adjusts brew or steam boiler target temperature on `HomeView` or enters `ExtractionView` during a Mock extraction
- **THEN** boiler dial target readback updates in place with `0pt` vertical shift, dial pressure stays legible (`>=12pt`), stale readings show `"—"` (`>1500ms`), immutable metric/stage/stop colors stay locked, and hardware safety blocking rules remain unchanged

### Requirement: Native Master-Detail Workbenches, Inset-Grouped Forms, and Verification Boundaries
`CurvesM1PickerView` SHALL adopt proportional Master-Detail width (`360pt` list pane) on wide screens and in-tab list-first drill-in (never modal `.sheet`) on narrow viewports; `AppSettingsM1View`, `MachineSettingsView`, and editor sheets SHALL use inset-grouped rows with `.tint(theme.switchOn)` toggles while keeping existing column placement and `accessibilityIdentifier` contracts; verification MUST distinguish unit tests, Mock simulator E2E, and pending real-hardware acceptance.

#### Scenario: Workbenches and grouped settings pass Universal Mock E2E without regression
- **WHEN** `swift test` and `HoyiAppUITests` run across iPad Pro 11-inch, iPad Pro 13-inch, and iPhone 18 Pro Max in Mock mode across light/dark, EN/ZH, `1.1×` font scale, and photo wallpaper
- **THEN** all M1/M2/M3 UI smoke flows pass with zero clipping or identifier regressions, `live/` storage remains untouched, and real BLE hardware actuation remains explicitly flagged pending physical HOYI verification
