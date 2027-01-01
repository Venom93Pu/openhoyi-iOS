<div align="center">

<img src="website/assets/brand/icon-256.png" width="96" height="96" alt="OpenHOYI App Icon" />

# OpenHOYI for iOS &amp; iPadOS

**A native SwiftUI control center for HOYI espresso machines on iPad &amp; iPhone**

[![Latest Release](https://img.shields.io/badge/Release-v0.9.1-111111?style=flat-square)](https://github.com/Venom93Pu/openhoyi-iOS/releases/latest)
[![License](https://img.shields.io/badge/License-GPL--2.0-2E7D32?style=flat-square)](LICENSE)
[![Platform](https://img.shields.io/badge/Platform-iOS%20%2F%20iPadOS%2017%2B-0A84FF?style=flat-square)](#3-step-free-self-signing-install)
[![Swift](https://img.shields.io/badge/Built%20with-Swift%206%20%C2%B7%20SwiftUI-F05138?style=flat-square)](#build-from-source)
[![Universal](https://img.shields.io/badge/Universal-iPad%20%2B%20iPhone-B87333?style=flat-square)](#3-step-free-self-signing-install)

[简体中文](README.md) | **English** · [Website](https://venom93pu.github.io/openhoyi-iOS/) · [Download Latest IPA](https://github.com/Venom93Pu/openhoyi-iOS/releases/latest) · [Security](SECURITY.md) · [Contributing](CONTRIBUTING.md)

</div>

---

OpenHOYI for iOS &amp; iPadOS is an independently built, pure Swift / SwiftUI client designed to turn an iPad into a clear countertop espresso console while adapting cleanly to iPhone portrait and landscape screens. One Universal installer covers both iPad and iPhone using just **1 free Apple ID signing slot**. Zero third-party analytics—your passwords and API keys never leave your device.

> Sincere thanks to the upstream Android open-source project [boolean93/openhoyi](https://github.com/boolean93/openhoyi) (GPL-2.0) for pioneering protocol analysis and product ideas. This repository is an independent native iOS / iPadOS implementation, **not an official HOYI app and not endorsed by the manufacturer**.

---

## Screenshots

Captured directly from the native app on iPad landscape and iPhone portrait, showcasing both **Studio Light** and **OLED Dark** themes.

<table>
  <tr>
    <td width="50%" align="center">
      <img src="website/assets/screenshots/ipad-home-light.webp" alt="iPad Landscape Studio Light Bar Console" width="100%" />
      <br />
      <sub><strong>Studio Light Console</strong> · Dot-matrix boiler readouts, quick temperature tweaks, and preset slots</sub>
    </td>
    <td width="50%" align="center">
      <img src="website/assets/screenshots/ipad-home-dark.webp" alt="iPad Landscape OLED Dark Console" width="100%" />
      <br />
      <sub><strong>OLED Dark Console</strong> · High-contrast bar instrumentation for dim morning coffee stations</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="website/assets/screenshots/ipad-extraction-light.webp" alt="iPad Live Extraction with Ghost Reference Overlay" width="100%" />
      <br />
      <sub><strong>Live Extraction &amp; Ghost Overlay</strong> · Pressure, flow, and beverage weight alongside a reference shot</sub>
    </td>
    <td width="50%" align="center">
      <img src="website/assets/screenshots/ipad-curve-semantic-light.webp" alt="iPad Guided Curve Wizard and Tap-to-Edit Chart" width="100%" />
      <br />
      <sub><strong>Guided Curve Wizard &amp; Tap-to-Edit</strong> · Shape flavor profiles intuitively or tap any stage to edit</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="website/assets/screenshots/ipad-history-physics-light.webp" alt="iPad Shot Review and Puck Physics Diagnostics" width="100%" />
      <br />
      <sub><strong>Shot Review &amp; Puck Diagnostics</strong> · Scrub exact points, inspect resistance curves, and spot channeling</sub>
    </td>
    <td width="50%" align="center">
      <img src="website/assets/screenshots/ipad-ai-light.webp" alt="iPad HOYI.AI Advisor and Curve Drafts" width="100%" />
      <br />
      <sub><strong>HOYI.AI Brewing Advisor</strong> · Four native model protocols with editable curve draft proposals</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="website/assets/screenshots/iphone-home-light.webp" alt="iPhone Portrait Home Screen" width="260" />
      <br />
      <sub><strong>iPhone Portrait Home</strong> · Safe-area aware controls for quick preheat and bean selection</sub>
    </td>
    <td width="50%" align="center">
      <img src="website/assets/screenshots/iphone-extraction-light.webp" alt="iPhone Portrait Live Extraction" width="260" />
      <br />
      <sub><strong>iPhone Portrait Live Extraction</strong> · Live telemetry with a fixed bottom emergency stop button</sub>
    </td>
  </tr>
</table>

---

## Highlights

### Reliable Native Espresso Machine Control
- **Readable bar console**: Large dot-matrix brew and steam boiler temperatures stay legible from across the counter. Adjust target temperature or brew-ratio weight on the spot for a single shot without altering your saved curve template.
- **Hardware safety first**: Control is enabled only on verified **`1.1.3`–`1.1.6`** firmware; all other versions stay read-only. Blocking machine alarms halt commands immediately, pulling the physical left brew lever enters read-only observation without showing misleading stop buttons, and real-device stability safeguards keep long countertop standby sessions dependable.
- **Everyday station polish**: Full-screen bar standby mode, 20-second boiler stability cues, low-battery Bluetooth scale alerts, guided descaling and backflush care checks (verifying steam is off and boiler cooled down), plus Siri and Shortcuts queries and safe sleep.

### Smooth Pressure/Flow Curves &amp; Guided Wizard
- **Build curves without memorizing raw numbers**: Pick from four familiar styles—**Classic 9 bar**, **Lever Decline**, **Light-Roast Long Bloom**, and **Gentle Low Pressure**—then tune pre-infusion, peak, and taper. Switch into full stage-by-stage editing whenever you want fine control.
- **Tap the chart to jump straight to a stage**: Tap any section on the top spline preview to highlight it and scroll right to its parameters.
- **Import from the community**: Factory and custom curves share one smooth chart renderer. Import approximate profiles from **Decent, GaggiMate, and Meticulous** (with clear conversion notes) or open shared upstream curve links directly.

### Predictive Stop-by-Weight &amp; 12 Bluetooth Scale Adapters
- **5 brands, 12 scale variants**: Works with popular models from BOOKOO, Felicita, TIMEMORE, Acaia, and DiFluid, supporting hardware/software tare and automatic stop-by-weight.
- **Gets closer to your target weight &amp; records true settled yield**: While connected to a scale, the app predicts pump stop early from live flow rate, observes post-stop dripping non-blockingly to refine future lag calibration, and saves the settled final cup weight to your shot history and AI review without inflating shot duration (preserving the pre-lift peak if you lift the cup early)—while protecting against unexpected scale disconnects.

### Live Ghost Reference &amp; Puck Diagnostics
- **Compare against your best shot in real time**: Pin or auto-match a 5-star shot from the same bean or curve as a subtle dashed reference overlay on the live extraction chart.
- **Clear post-shot diagnostics**: Scrub horizontally across any saved shot to inspect exact recorded pressure, input flow, output flow, temperature, and beverage weight. Expand Puck Diagnostics to review resistance trends, conductance shifts, channeling spikes, and first-drip timing.

### HOYI.AI Brewing Advisor, Full-Module Action Cards &amp; HD Long Posters
- **Four native AI protocols with unbounded deep analysis**: Connect directly to **DeepSeek, OpenAI-compatible endpoints (including local Ollama), Anthropic Claude, or Google Gemini**. Default step and duration caps are removed so complex multi-shot dial-in reviews finish naturally (with instant manual stop anytime). Optional 3-line shot recaps automatically match your active app language (Simplified Chinese / English) and evaluate the final settled drip weight, alongside bean bag photo / PDF discussion.
- **Full-module action cards with one-tap apply &amp; inline Undo**: Ask HOYI.AI to calibrate bean stock, mark bags finished or restore them, switch your default bean, prepare a dose, rename/categorize custom curves, assign quick preset slots, or clean up bad shots and old curves (up to 6 cards per turn). Lightweight updates apply in one tap with inline Undo; destructive actions require red confirmation with per-item checkboxes and lossless Undo (including bean refunds). Every mutation requires same-turn read verification first—AI never silently modifies data or controls hardware.
- **Export AI reports as HD long images &amp; combine with shot curves**: Turn any AI analysis into a crisp 1080px Porcelain or Obsidian long poster with optional 6+1 extraction curve, bean notes, puck summary, and bar signature—or toggle **Include AI Report** right inside the Shot Share poster workbench. Save to Photos, share via iOS Share Sheet, or copy clean text in one tap.
- **Three-way curve collaboration**: Ask AI to draft a starting curve for your active bean from inside the editor, fine-tune an AI curve proposal with the wizard or tap-to-edit chart, or send a work-in-progress draft to AI for feedback.

### Local Wi-Fi Direct Sync + iCloud Drive Across Devices
- **One-tap incremental Wi-Fi sync (no folder picker or paid account needed)**: Turn on **Act as Sync Host** on one device and pair another device on the same Wi-Fi via automatic discovery + 6-digit PIN, QR code, or host approval. Shot history, raw telemetry curves, custom profiles, pour sequences, beans (including soft-delete status), default bean, themes/wallpapers, text-only AI chats, and **saved AI analysis reports** all sync incrementally—working reliably even with third-party re-signing tools.
- **iCloud Drive folder sync kept as an option**: On Xcode / AltStore / SideStore setups where the system Files folder picker is available, you can still point your devices to a shared iCloud Drive subfolder.
- **Secrets stay local**: Machine passwords, AI keys, LAN pairing tokens, and offline demo data stay strictly in each device's local Keychain and are never synced. Full ZIP export/import also stays compatible with Android OpenHOYI backups.

### Bean Cellar Lifecycle &amp; Open Ecosystem
- **Complete bean tracking**: Track active and archived bags with remaining weight, estimated shots left, and last grind setting; low-bean reminders, automatic post-shot deduction, one-tap **Mark Finished / Restore**, and safe **Delete Batch** (with a 6-second top Undo bar), plus quick post-shot ratings and multi-filter history search.
- **Connected coffee tools**: Export or upload shots straight to **Visualizer.coffee**, sync beans over local Wi-Fi from the **Devices** tab with **BeanShelf** (preserving soft-delete tombstones), or turn on the foreground **Open MCP** server (28 tools, including default bean and batch soft-delete under explicit write scopes) so Mac AI clients can work safely with your brewing and bean data.

---

## 3-Step Free Self-Signing Install

One Universal installer covers both **iPad and iPhone** and uses just **1 free Apple ID App ID**—no jailbreak and no paid Apple Developer account required.

1. **Download the unsigned IPA**
   Grab the latest `OpenHOYI-v0.9.1-unsigned.ipa` from [GitHub Releases](https://github.com/Venom93Pu/openhoyi-iOS/releases/latest) (and optionally verify it with `SHA256SUMS.txt` on the same page).
2. **Install with your preferred sideloading tool**
   - **SideStore (recommended, computer-free refresh)**: Open SideStore on your iPad/iPhone, tap `+`, and choose the downloaded IPA.
   - **AltStore**: Run AltServer on macOS/Windows over the same Wi-Fi (or USB) and import the IPA in AltStore.
   - **Sideloadly**: Connect over USB, drop the IPA in, keep standard Normal Install mode, and sign with your personal Apple ID.
3. **Trust the certificate &amp; enable Developer Mode**
   Go to **Settings → General → VPN &amp; Device Management** to trust your personal Apple ID certificate, and make sure **Developer Mode** is enabled on iOS / iPadOS 17+.

> **Keeping Your Data Safe Across 7-Day Renewals**
> - **Never uninstall an expired build**—uninstalling wipes local app storage. Simply re-sign over the existing app using the same Apple ID and Bundle ID to restore everything in place.
> - Enable **Local Wi-Fi Sync** or **iCloud Drive folder sync**, or periodically export a ZIP backup under **Settings → Backup &amp; Restore** to the Files app.
> - Want to explore the full UI without connecting a machine? Turn on the built-in offline Mock mode—mock data stays completely isolated from live machine data.

---

## Build from Source

- **Requirements**: macOS, Xcode 16+ (Swift 6.0 / iOS 17+ SDK), [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

```bash
git clone https://github.com/Venom93Pu/openhoyi-iOS.git
cd openhoyi-iOS
cp Config/LocalSigning.xcconfig.example Config/LocalSigning.xcconfig
# Fill in your personal DEVELOPMENT_TEAM and PRODUCT_BUNDLE_IDENTIFIER in Config/LocalSigning.xcconfig
xcodegen generate
open OpenHOYI.xcodeproj
```

- **`HoyiApp` scheme**: Connects to real HOYI hardware and Bluetooth scales.
- **`OpenHOYI-Mock` scheme**: Runs in an isolated offline mock sandbox with zero real Bluetooth traffic or API calls.

See [CONTRIBUTING.md](CONTRIBUTING.md) for full setup details and pre-PR checks.

---

## Hardware Compatibility &amp; Honest Verification Status

### HOYI Espresso Machine Firmware

| Firmware | Support Level | Notes |
|---|---|---|
| **`1.1.3` – `1.1.6`** | Full control &amp; live telemetry | Verified control protocol: boiler temps, curves, extraction, stop-by-weight, and care wizard |
| Other versions | Read-only observation | Locked read-only to prevent unsafe behavior on unverified firmware |

### Supported Bluetooth Scales (5 Brands, 12 Variants)

| Brand | Supported Models / Protocols | Capabilities |
|---|---|---|
| **BOOKOO** | Standard &amp; Ultra | Weight, flow rate, battery, hardware/auto tare, stop-by-weight |
| **Felicita** | Standard &amp; legacy read-only | Weight, battery estimate, tare, stop-by-weight (software tare on legacy) |
| **TIMEMORE** | DOT, Basic3 Link, ESP, legacy read-only | Weight, flow rate, battery, tare, stop-by-weight (software tare on legacy) |
| **Acaia** | A-series (PROCHBT), AP-series (Lunar / Pearl / Pyxis) | Weight, battery, manual/auto tare, stop-by-weight |
| **DiFluid** | Microbalance EE, Microbalance Ti DD | Weight, battery, tare, stop-by-weight |

### Honest Testing Boundary

All core logic, safety guards, and iPad/iPhone UI flows have been verified through unit tests, the isolated offline Mock sandbox, and dual-simulator UI testing. However, **simulated tests are never a substitute for real espresso hardware**:

- Live brewing and control on a physical HOYI machine (`1.1.3`–`1.1.6`), mid-shot Bluetooth recovery, real scale tare and adaptive drip-lag learning, and guided descaling checks;
- Local Wi-Fi auto-discovery, 6-digit PIN / QR pairing, and full incremental sync between physical iPads/iPhones, long-term iCloud Drive folder sync, plus local-network Bonjour discovery for BeanShelf and Open MCP;
- On-device Siri / Shortcuts invocation, Taptic Engine feedback, paid live AI provider calls, and direct Visualizer.coffee uploads;

Please stay beside the machine during your first real runs and report any hardware quirks via [GitHub Issues](https://github.com/Venom93Pu/openhoyi-iOS/issues).

<details>
<summary><strong>Developer Verification &amp; Release Audit Details (v0.9.1)</strong></summary>

#### Automated Gates &amp; Audits (`v0.9.1`)

| Check | Result |
|---|---|
| SwiftPM unit tests (8 test targets) | **607 / 607 PASS** (48 XCTest + 559 Swift Testing: protocol codec, safety state machines, 12 scale adapters, backup round-trip, history reconciliation, **predictive stop &amp; non-blocking post-stop settled drip weight persistence with early cup-lift peak &amp; spike guards**, puck physics, curve semantic wizard, **locale-matched automatic AI shot reviews &amp; chat prompts (zh-Hans/en)**, unbounded HOYI.AI turns &amp; 6-card full-module actions, bean v4 soft-delete &amp; `BeanLifecycleOps`, LAN/iCloud incremental sync, BeanShelf soft-delete isolation, and 28-tool Open MCP loopback E2E) |
| Dual-simulator sharded Mock XCUITests (iPad Pro 11" + iPhone 18 Pro Max) | 9-suite baseline all passing on both devices; `v0.9.1` targeted 3-suite regression **3 / 3 PASS** on both devices: `CoreBrewFlowUITests` (iPad 91.3s / iPhone 101.4s), `M2BeansAndHistoryUITests` (iPad 129.0s / iPhone 101.9s), `M5bAiWorkbenchUITests` (iPad 250.9s / iPhone 252.1s) |
| Release `arm64` SwiftUI stack-depth audit (`scripts/audit_release_stack_depth.py`) | **`RELEASE_STACK_DEPTH_AUDIT_OK`**: `115,900` symbols, `DEMANGLE_BAILOUTS = 0`, `MAX_DEMANGLED = 9,227` (`OVER_12K = 0`, well below the `< 12,000` real-device 1 MB stack limit) |
| OpenSpec strict validation &amp; `Info.plist` | Active **26 / 26 PASS** &amp; Archived **24 / 24 PASS** (0 errors, 0 warnings); `plutil -lint Config/Info.plist: OK`; zero `.entitlements` added |
| Public safety &amp; privacy audit (`scripts/audit_public_safety.py`) | **0 findings** |
| `v0.9.1` unsigned IPA SHA-256 | `e0792eafc530fce28f2e8ac2d5702e59008383ac51b518cf06ae4e00cf1a560d` |

#### Pending Physical Hardware &amp; Live Network Acceptance

- Physical HOYI machine (`1.1.3`–`1.1.6`) runs across all 4 semantic curve styles, single-shot overrides, predictive stop-by-weight &amp; drip-lag learning, passive physical left-lever observation, mid-shot BLE frame resynchronization, descaling safety gates, and 20-second boiler thermal stability.
- Physical Bluetooth scale tare confirmation, scale switch/reconnect beverage-weight segmentation, and low-battery alerts.
- Cross-device physical iPad / iPhone Local Wi-Fi Full Sync: Local Network permission prompts, Bonjour peer discovery, 6-digit PIN / QR / host-approval pairing, DHCP IP refresh, chunked large-wallpaper transfer, and automatic post-shot sync; plus native iCloud Drive folder sync and Photos add-only permission prompts.
- On-device MetricKit crash/exit payload delivery, Siri / Shortcuts / Action Button execution (including live machine sleep safety gates), Taptic feedback, and live alarm auto-dismissal on the bar standby screen.
- On-device cross-device Bonjour discovery for BeanShelf / Open MCP, and background drain/resume lifecycle.
- Live paid multi-provider HOYI.AI long-reasoning conversations (unbounded tool calls), AI curve drafting &amp; review round-trips, DeepSeek OCR consent flow, and live Visualizer.coffee uploads.

</details>

---

## License, Credits &amp; Safety Disclaimer

- **License**: Licensed under the **[GNU General Public License v2.0](LICENSE)**, aligned with upstream.
- **Credits**: Deep appreciation to [boolean93/openhoyi](https://github.com/boolean93/openhoyi) and the open-source coffee community for protocol discoveries, curve sharing formats, and inspiration.
- **Safety**: Espresso machines operate at high temperature and high pressure. **Never brew unattended.** Please read [SECURITY.md](SECURITY.md) before connecting to real hardware.
