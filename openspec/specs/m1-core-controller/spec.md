# m1-core-controller Specification

## Purpose
定义 OpenHOYI iOS / iPadOS 单 Target Universal 核心中控（M1）的协议逐字节对齐、12 类蓝牙电子秤适配、串行安全状态机与持久化恢复屏障、有界诊断与沙盒物理隔离，以及面向 iPad 与 iPhone 18 Pro Max 的自适应安全交互契约。

## Requirements

### Requirement: Standalone Repository and Upstream Asset Isolation
The project SHALL live in a standalone private Swift repository with zero git remotes pointing to `boolean93/openhoyi`, and SHALL synchronize upstream TSV fixtures, 14 brew-feedback audio clips, `noto_sans_sc_variable.ttf`, and merged `Localizable.xcstrings` read-only with SHA-256 verification.

#### Scenario: Asset sync refuses mutating upstream and verifies parity
- **WHEN** `sync_upstream_assets.py` runs with `--out` pointing outside the read-only upstream `openhoyi` checkout
- **THEN** all synced fixtures and `Localizable.xcstrings` (`%N$s` converted to `%N$@`, `formatted="false"` preserved, leading `\@`/`\?` unescaped) match SHA-256 checksums and upstream `git status` remains clean

### Requirement: HOYI Coffee Machine Protocol and Whitelist Parity
`HoyiProtocol` SHALL encode and decode HOYI coffee machine frames (`0x01`–`0x20`, `0x83`, `0x40`, `0x80`, `0x83 0x40/0x80`) with zero byte diffs against upstream golden vectors, enforce firmware whitelist `1.1.3`–`1.1.6`, block alarms matching mask `0xBFFF` (allowing only `C16`), and reject all forbidden commands via `OutboundWritePolicy`.

#### Scenario: Golden vectors and forbidden opcodes verified
- **WHEN** `CoffeeProtocolGoldenTests` replays all 32,856 notifications, 1,793+ wire commands, 65,536 alarm masks, and forbidden opcodes (`0x17`, `0x21`, malformed `0x09`)
- **THEN** all golden decodings/encodings match byte-for-byte, `0x01` marks `sensitive = true`, and every forbidden or malformed frame is rejected

### Requirement: Twelve Live Scale Adapters and Reading Eligibility
`HoyiProtocol` SHALL support all 12 live Bluetooth scale adapters (including read-only software-tare scales) plus 3 offline candidate decoders, and SHALL enforce `ScaleReadingPolicy` (`-500.00g` to `+6000.00g`, `<= 1500ms` freshness, `±0.50g` near-zero, monotonic non-future timestamps).

#### Scenario: Valid cup removal and invalid spike/stale readings handled safely
- **WHEN** a scale delivers `-344.00g`, `+6001.00g`, `Int.min`, or a backwards/expired timestamp
- **THEN** `-344.00g` is accepted as valid weight, out-of-range or stale readings are rejected without refreshing freshness timestamps, and offline decoders remain ineligible for control

### Requirement: Serialized Session, Safety Gates, and Two-Phase Persistence Barriers
`HoyiSession` SHALL serialize GATT operations (capacity 64, urgent stop preemption, dequeue `beforeDispatch` re-check, never auto-retrying unknown writes), normalize CoreBluetooth UUID and legacy MAC identities via `DeviceIdentity`, persist unsettled writes/extractions/tares through `F_FULLFSYNC` marker-first barriers with `Ownership` tokens, and execute extraction, preheat, passive/lever, downlink self-recovery, thermal feedforward, and sequence abort rules.

#### Scenario: Mid-write disconnect or dequeue drift blocks unsafe actuation
- **WHEN** BLE drops during an in-flight write/split sleep packet or mode/alarm/scale state drifts before queue dispatch
- **THEN** queued writes are cancelled with zero bytes transmitted, in-flight unknowns lock new controls behind persisted markers until verified recovery, and a 7s silent `0x02` runs at most one `0x01` probe and one coffee-only reconnect

### Requirement: Bounded Diagnostics and Live-Mock Sandbox Isolation
`HoyiDiagnostics` SHALL write redacted bounded JSONL traces (256 KiB segment, 8 MiB total, 7-day retention, atomic gzip verification) and crash reports into exportable ZIPs, and `HoyiData` SHALL isolate `.live` and `.mock` storage under separate directories with Keychain credentials never written to backups or logs.

#### Scenario: Mock mode never touches live storage or live BLE
- **WHEN** runtime mode switches to `.mock`
- **THEN** live CoreBluetooth connections are forcibly closed, all reads/writes route strictly to `Application Support/mock-sandbox/`, and `Application Support/live/` remains untouched

### Requirement: Universal iPad and iPhone Adaptive Layout
`HoyiPresentation` and `HoyiApp` SHALL ship as a single self-signed Universal target (`TARGETED_DEVICE_FAMILY=1,2`) adapting cleanly across iPad landscape/portrait/Split View and iPhone portrait/landscape (including iPhone 18 Pro Max `440×956pt` / `956×440pt`) while respecting top system Dynamic Island and bottom Home Indicator safe areas.

#### Scenario: Universal layout breakpoints keep controls reachable inside safe areas
- **WHEN** the window resizes across iPad landscape (`1024×768pt`), Split View (`360×800pt`), and iPhone 18 Pro Max (`440×956pt` portrait / `956×440pt` landscape)
- **THEN** navigation switches between Rail (`!portrait && width >= 600pt`) and Bottom bar, two-pane activates at `width >= 840pt && height >= 360pt`, and emergency stop stays `>= 48×48pt` inside safe areas

### Requirement: Immutable Visual Semantics, Independent Typography, and Safety UI
`HoyiPresentation` and `HoyiApp` SHALL keep curve, live metric, and alarm/stop colors immutable across brand palettes, render UI text with native iOS/iPadOS system typography (`PingFang SC` + `SF Pro` + `SF Pro Rounded` tabular digits) scaled via independent 3-tier `0.9x`/`1.0x`/`1.1x` sizing (weights `300/400/500/550/700`), preserve `0pt` preheat shell geometry and in-place boiler readback, and display 7-priority extraction alerts without transient safety Toasts.

#### Scenario: Font scale and palette changes never break readability or active state
- **WHEN** the user switches brand palette or app font scale (`small`/`medium`/`large`) during active preheat or extraction
- **THEN** semantic chart/alarm colors remain fixed, native system typography scales cleanly without Dynamic Type compounding, preheat shell height stays `0pt` delta, active extraction and unsaved drafts remain intact, and safety notices stay persistent rather than transient Toasts
