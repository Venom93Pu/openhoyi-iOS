<div align="center">

<img src="website/assets/brand/icon-256.png" width="96" height="96" alt="OpenHOYI App Icon" />

# OpenHOYI for iOS &amp; iPadOS

**A native SwiftUI control center for HOYI espresso machines on iPad &amp; iPhone**

[![Latest Release](https://img.shields.io/badge/Release-v0.10.0-111111?style=flat-square)](https://github.com/Venom93Pu/openhoyi-iOS/releases/tag/v0.10.0)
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
- **Readable bar console**: Large dot-matrix brew and steam boiler temperatures stay legible from across the counter. Tap the frameless **Menu** button at the top of Home to open today's bean lineup, or adjust temperature, brew-ratio yield, or an advanced curve's final target weight for a single shot without altering your saved recipe.
- **Hardware safety first**: Control is enabled only on verified **`1.1.3`–`1.1.6`** firmware; all other versions stay read-only. Blocking machine alarms halt commands immediately, pulling the physical left brew lever enters read-only observation without showing misleading stop buttons, scale-required advanced curves refuse to start without a scale and stop immediately if the scale drops mid-shot, and real-device stability safeguards keep long countertop standby sessions dependable.
- **Everyday station polish**: Full-screen bar standby mode, 20-second boiler stability cues, low-battery Bluetooth scale alerts, guided descaling and backflush care checks (verifying steam is off and boiler cooled down), plus Siri and Shortcuts queries and safe sleep.

### Liquid-Weight-First 1–20 Stage Advanced Curves &amp; Guided Wizard
- **Go beyond 4 firmware stages**: Compose **1–20 stage advanced curves** freely mixing **constant pressure, pressure follow, flow control, and pump-off bloom pauses**—advancing automatically by live cup weight (g), time (s), or water volume (mL). Includes 4 built-in read-only advanced templates, lossless upgrade from traditional curves, lossy downgrade with clear notices, and **Advanced** category + **My Custom Only** library filters.
- **Build curves without memorizing raw numbers**: Pick from four familiar styles—**Classic 9 bar**, **Lever Decline**, **Light-Roast Long Bloom**, and **Gentle Low Pressure**—then tune pre-infusion, peak, and taper. Switch into full stage-by-stage editing whenever you want fine control.
- **Tap the chart to jump straight to a stage**: Tap any section on the top spline preview to highlight it and scroll right to its parameters.
- **Share v3 &amp; community imports**: Factory, traditional, and 1–20 stage advanced curves share one smooth chart renderer. **Share v3** links and QR codes decode locally in the built-in web relay (`website/curve/`) with full 1–20 stage previews and one-tap app import, alongside approximate imports from **Decent, GaggiMate, and Meticulous**.

### Predictive Stop-by-Weight &amp; 12 Bluetooth Scale Adapters
- **5 brands, 12 scale variants**: Works with popular models from BOOKOO, Felicita, TIMEMORE, Acaia, and DiFluid, supporting hardware/software tare and automatic stop-by-weight.
- **Gets closer to your target weight &amp; records true settled yield**: While connected to a scale, the app predicts pump stop early from live flow rate, observes post-stop dripping non-blockingly to refine future lag calibration, and saves the settled final cup weight to your shot history and AI review without inflating shot duration (preserving the pre-lift peak if you lift the cup early)—while stopping immediately if a scale disconnects or times out during a weight-driven shot.

### Live Ghost Reference, Stage Cut Lines &amp; Puck Diagnostics
- **Compare against your best shot &amp; trace stage transitions**: Pin or auto-match a 5-star shot from the same bean or curve as a subtle dashed reference overlay on the live extraction chart. Advanced curves display crisp stage transition markers across live charts, shot replay, dual-shot comparison, and shared posters, with safe extended CSV exports (6 core columns plus optional beverage weight, stage index, and lever opening).
- **Clear post-shot diagnostics**: Scrub horizontally across any saved shot to inspect exact recorded pressure, input flow, output flow, temperature, and beverage weight. Expand Puck Diagnostics to review resistance trends, conductance shifts, channeling spikes, and first-drip timing.

### Bottomless Shot Video Capture, Wireless Companion &amp; AI Visual Review
- **Silent multi-source capture (zero mic permission, zero BLE interference)**: Under **Devices → Camera**, record bottomless extractions automatically using built-in iPhone/iPad cameras, iPadOS 17+ external USB-C UVC cameras, a wireless iPhone Companion, or DIY LAN cameras (such as ESP32-CAM or Raspberry Pi) implementing the open `OpenHOYI Shot Camera v1` HTTP protocol. Recording starts and stops automatically across the post-stop drip tail and never blocks Bluetooth machine control or emergency stop.
- **iPad console + iPhone Wireless Camera Companion**: Put a second iPhone into full-screen Companion mode to pause its local BLE auto-reconnect, pair over local Wi-Fi via 6-digit PIN or QR code, and auto-transfer recorded clips back to your iPad. Capture and snapshots are strictly locked to the active full-screen Companion view to prevent background capture.
- **Bidirectional curve-synced playback**: Scrub the saved extraction chart to seek the shot video frame-by-frame, or play at `0.5×` / `1×` speed to drive the live chart cursor, with `±0.5s` manual offset calibration. Clips live in a backup-excluded rolling cache (30 clips / 1 GiB default) with 30-day pinning and Photos export.
- **Model-agnostic AI visual review**: Opening HOYI.AI deep analysis automatically stages an EXIF-stripped 3×3 telemetry-aligned keyframe contact sheet (plus anomaly close-up when calibrated, or honest video-time-only frames when uncalibrated) across DeepSeek Flash, OpenAI, Claude, and Gemini. Automatic 3-line shot reviews remain telemetry-only by default, with an opt-in visual toggle gated by explicit privacy confirmation that auto-resets whenever your provider, base URL, or API key changes.

### HOYI.AI Brewing Advisor, Full-Module Action Cards &amp; HD Long Posters
- **Four native AI protocols with unbounded deep analysis**: Connect directly to **DeepSeek, OpenAI-compatible endpoints (including local Ollama), Anthropic Claude, or Google Gemini**. Default step and duration caps are removed, full 1–20 stage advanced curves and built-in advanced presets are projected cleanly (with zero synthetic pressure on bloom pauses), and write guards prevent accidental legacy downgrade of Schema 4 curves. Optional 3-line shot recaps automatically match your active app language (Simplified Chinese / English) and evaluate the final settled drip weight, alongside bean bag photo / PDF discussion.
- **Full-module action cards with one-tap apply &amp; inline Undo**: Ask HOYI.AI to calibrate bean stock, mark bags finished or restore them, switch your default bean, prepare a dose, rename/categorize custom curves, assign quick preset slots (including built-in advanced presets), or clean up bad shots and old curves (up to 6 cards per turn). Lightweight updates apply in one tap with inline Undo; destructive actions require red confirmation with per-item checkboxes and lossless Undo (including bean refunds). Every mutation requires same-turn read verification first—AI never silently modifies data or controls hardware.
- **Export AI reports as HD long images &amp; combine with shot curves**: Turn any AI analysis into a crisp 1080px Porcelain or Obsidian long poster with optional 6+1 extraction curve, bean notes, puck summary, and bar signature—or toggle **Include AI Report** right inside the Shot Share poster workbench. Save to Photos, share via iOS Share Sheet, or copy clean text in one tap.
- **Three-way curve collaboration**: Ask AI to draft a starting curve for your active bean from inside the editor, fine-tune an AI curve proposal with the wizard or tap-to-edit chart, or send a work-in-progress draft to AI for feedback.

### Local Wi-Fi Direct Sync + iCloud Drive Across Devices
- **One-tap incremental Wi-Fi sync (no folder picker or paid account needed)**: Turn on **Act as Sync Host** on one device and pair another device on the same Wi-Fi via automatic discovery + 6-digit PIN, QR code, or host approval. Shot history, raw telemetry curves and stage-transition markers, traditional and 1–20 stage custom curves, pour sequences, beans (including soft-delete status), default bean, themes/wallpapers, text-only AI chats, and **saved AI analysis reports** all sync incrementally—working reliably even with third-party re-signing tools while staying backward-compatible with older peers.
- **iCloud Drive folder sync kept as an option**: On Xcode / AltStore / SideStore setups where the system Files folder picker is available, you can still point your devices to a shared iCloud Drive subfolder.
- **Secrets stay local**: Machine passwords, AI keys, LAN pairing tokens, and offline demo data stay strictly in each device's local Keychain and are never synced. Full ZIP export/import (including stage-marker sidecars) also stays compatible with Android OpenHOYI backups.

### Frameless Home Bean Menu, Smart Grind Recommendations &amp; Open Ecosystem
- **Frameless Home Bean Menu &amp; history-weighted grind guidance**: Open today's bean menu right from the top of Home. Without changing storage schemas, the app computes a recency- and rating-weighted reference grind from your actual brew logs (separating espresso from filter, down-weighting low-rated outliers, and surfacing your latest next-shot adjustment note), falling back to each bean's **Initial reference grind** when no logs exist, with an optional toggle to show or hide grind rows on front cards.
- **Complete bean tracking**: Track active and archived bags with remaining weight, estimated shots left, and reference grind; low-bean reminders, automatic post-shot deduction, one-tap **Mark Finished / Restore**, and safe **Delete Batch** (with a 6-second top Undo bar), plus quick post-shot ratings and multi-filter history search.
- **Connected coffee tools**: Export or upload shots straight to **Visualizer.coffee**, sync beans over local Wi-Fi from the **Devices** tab with **BeanShelf** (preserving soft-delete tombstones), or turn on the foreground **Open MCP** server (28 tools, updated for full 1–20 stage advanced curves, built-in advanced presets, and anti-downgrade write validation) so Mac AI clients can work safely with your brewing and bean data.

---

## 3-Step Free Self-Signing Install

One Universal installer covers both **iPad and iPhone** and uses just **1 free Apple ID App ID**—no jailbreak and no paid Apple Developer account required.

1. **Download the unsigned IPA**
   Download [`OpenHOYI-v0.10.0-unsigned.ipa`](https://github.com/Venom93Pu/openhoyi-iOS/releases/download/v0.10.0/OpenHOYI-v0.10.0-unsigned.ipa) from [GitHub Releases (v0.10.0)](https://github.com/Venom93Pu/openhoyi-iOS/releases/tag/v0.10.0) (and optionally verify integrity with `SHA256SUMS.txt` on the same page).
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

All core logic, safety guards, and iPad/iPhone UI flows have been verified through unit tests, the isolated offline Mock sandbox, and dual-simulator UI testing (**verified in unit tests / Mock / simulators**). However, **simulated tests are never a substitute for real espresso hardware**—the following real-hardware items remain **pending physical-device acceptance**:

- Live **1–20 stage advanced curve real-time hot-switching** (`0x02`) on a physical HOYI machine (`1.1.3`–`1.1.6`) across pressure, follow, flow, and bloom transitions—plus physical Bluetooth scale mid-shot disconnect emergency stop, mid-shot BLE recovery, real scale tare and adaptive drip-lag learning, and guided descaling checks;
- Local Wi-Fi auto-discovery, 6-digit PIN / QR pairing, and full incremental sync between physical iPads/iPhones, long-term iCloud Drive folder sync, plus local-network Bonjour discovery for BeanShelf and Open MCP;
- Physical iPhone/iPad camera recording (focus/AE-AF lock and torch), iPadOS 17+ USB-C external UVC cameras, cross-device physical iPad ↔ iPhone Wireless Camera Companion recording/transfer, physical ESP32-CAM / Raspberry Pi `OpenHOYI Shot Camera v1` cameras, and live multimodal API visual reviews;
- On-device Siri / Shortcuts invocation, Taptic Engine feedback, paid live AI provider calls, and direct Visualizer.coffee uploads;

Please stay beside the machine during your first real runs and report any hardware quirks via [GitHub Issues](https://github.com/Venom93Pu/openhoyi-iOS/issues).

<details>
<summary><strong>Developer Verification &amp; Release Audit Details (v0.10.0)</strong></summary>

#### Automated Gates &amp; Audits (`v0.10.0` · Verified in Unit Tests / Mock / Simulators)

| Check | Result |
|---|---|
| SwiftPM unit tests (8 test targets) | **669 / 669 PASS** (48 XCTest + 621 Swift Testing: `HoyiProtocolTests` 54, `HoyiSessionTests` 72, `HoyiBluetoothTests` 81, `HoyiDataTests` 167, `HoyiDiagnosticsTests` 18, `HoyiPresentationTests` 122, `HoyiAITests` 93, `HoyiNetworkTests` 62 — covering Schema 4 advanced curves, Share v3, `HotSwitchExecutionController` &amp; scale-disconnect emergency stop, `stage-markers` sidecars &amp; backward-compatible sync, `BeanGrindRecommendation`, 9-tier Dynamic Island, 6+3 CSV, and full 1–20 stage HOYI.AI / Open MCP parity + anti-downgrade guards) |
| Web Share v3 cross-codec tests (Node) | **17 / 17 PASS** (`scripts/test_web_curve_v3.mjs`; `node --check website/curve/curve.js` &amp; `website/app.js` OK, zero RUM/analytics) |
| Dual-simulator sharded Mock XCUITests (iPad Pro 11" M5 + iPhone 18 Pro Max) | 9-suite baseline all passing on both devices; `v0.10.0` targeted 5-suite regression **5 / 5 PASS** on both devices: `CoreBrewFlowUITests` (iPad 103.6s / iPhone 107.5s), `M2CurvesAndSequencesUITests` (`testM7b` 98.4s / 89.9s, `testM2` 53.5s / 147.4s), `M2BeansAndHistoryUITests` (iPad 169.3s / iPhone 135.9s), `M5aUpstreamSyncUITests` (iPad 96.6s / iPhone 91.0s), `M5bAiWorkbenchUITests` (iPad 210.5s / iPhone 229.6s) |
| Release `arm64` SwiftUI stack-depth audit (`scripts/audit_release_stack_depth.py`) | **`RELEASE_STACK_DEPTH_AUDIT_OK`**: `122,052` symbols, `DEMANGLE_BAILOUTS = 0`, `MAX_DEMANGLED = 10,903` (`OVER_12K = 0`, well below the `< 12,000` real-device 1 MB stack limit) |
| OpenSpec strict validation &amp; `Info.plist` | Active **30 / 30 PASS** &amp; Archived **25 / 25 PASS** (0 errors, 0 warnings); `plutil -lint Config/Info.plist: OK`; zero `.entitlements` added |
| Public safety &amp; privacy audit (`scripts/audit_public_safety.py`) | **0 findings** (across remotes, git config, commit history, and tracked/historical blobs) |
| Unsigned IPA SHA-256 | [`OpenHOYI-v0.10.0-unsigned.ipa`](https://github.com/Venom93Pu/openhoyi-iOS/releases/download/v0.10.0/OpenHOYI-v0.10.0-unsigned.ipa): `6a13a70ca1cd142e704e19ed2bbadcde35238a796ae9eb3fa88fb528840964bd` ([Release v0.10.0](https://github.com/Venom93Pu/openhoyi-iOS/releases/tag/v0.10.0)) |

#### Pending Physical Hardware &amp; Live Network Acceptance

- **Physical HOYI machine (`1.1.3`–`1.1.6`) live `0x02` stage hot-switching &amp; physical scale disconnect stop**: real-machine transitions across 1–20 stage constant pressure / follow / flow / bloom steps (weight, time, and water triggers), single-shot final target weight override, immediate emergency stop on physical Bluetooth scale power-off/disconnect, and `0x08` lever-write guard.
- Physical HOYI machine (`1.1.3`–`1.1.6`) runs across all 4 semantic curve styles, single-shot overrides, predictive stop-by-weight &amp; drip-lag learning, passive physical left-lever observation, mid-shot BLE frame resynchronization, descaling safety gates, and 20-second boiler thermal stability.
- Physical Bluetooth scale tare confirmation, scale switch/reconnect beverage-weight segmentation, and low-battery alerts.
- Cross-device physical iPad / iPhone Local Wi-Fi Full Sync: Local Network permission prompts, Bonjour peer discovery, 6-digit PIN / QR / host-approval pairing, Schema 4 curves &amp; `stage-markers` cross-device sync, DHCP IP refresh, and chunked large-wallpaper transfer; plus native iCloud Drive folder sync and Photos add-only permission prompts.
- On-device MetricKit crash/exit payload delivery, Siri / Shortcuts / Action Button execution (including live machine sleep safety gates), Taptic feedback, and live alarm auto-dismissal on the bar standby screen.
- On-device cross-device Bonjour discovery for BeanShelf / Open MCP, and background drain/resume lifecycle.
- Live paid multi-provider HOYI.AI long-reasoning conversations (unbounded tool calls), AI curve drafting &amp; review round-trips, DeepSeek OCR consent flow, and live Visualizer.coffee uploads.

</details>

---

## License, Credits &amp; Safety Disclaimer

- **License**: Licensed under the **[GNU General Public License v2.0](LICENSE)**, aligned with upstream.
- **Credits**: Deep appreciation to [boolean93/openhoyi](https://github.com/boolean93/openhoyi) and the open-source coffee community for protocol discoveries, curve sharing formats, and inspiration.
- **Safety**: Espresso machines operate at high temperature and high pressure. **Never brew unattended.** Please read [SECURITY.md](SECURITY.md) before connecting to real hardware.
