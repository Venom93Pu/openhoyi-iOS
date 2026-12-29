# m1-core-controller Specification Delta

## MODIFIED Requirements

### Requirement: Immutable Visual Semantics, Independent Typography, and Safety UI
`HoyiPresentation` and `HoyiApp` SHALL keep curve, live metric, and alarm/stop colors immutable across brand palettes, render UI text with native iOS/iPadOS system typography (`PingFang SC` + `SF Pro` + `SF Pro Rounded` tabular digits) scaled via independent 3-tier `0.9x`/`1.0x`/`1.1x` sizing (weights `300/400/500/550/700`), preserve `0pt` preheat shell geometry and in-place boiler readback, and display 7-priority extraction alerts without transient safety Toasts.

#### Scenario: Font scale and palette changes never break readability or active state
- **WHEN** the user switches brand palette or app font scale (`small`/`medium`/`large`) during active preheat or extraction
- **THEN** semantic chart/alarm colors remain fixed, native system typography scales cleanly without Dynamic Type compounding, preheat shell height stays `0pt` delta, active extraction and unsaved drafts remain intact, and safety notices stay persistent rather than transient Toasts
