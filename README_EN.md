<div align="center">

<img src="website/assets/brand/icon-256.png" width="96" height="96" alt="OpenHOYI App Icon" />

# OpenHOYI for iOS &amp; iPadOS

**A native SwiftUI control center for HOYI espresso machines on iPad &amp; iPhone**

[![Latest Release](https://img.shields.io/badge/Release-v0.15.1-111111?style=flat-square)](https://github.com/Venom93Pu/openhoyi-iOS/releases/tag/v0.15.1)
[![License](https://img.shields.io/badge/License-GPL--2.0-2E7D32?style=flat-square)](LICENSE)
[![Platform](https://img.shields.io/badge/Platform-iOS%20%2F%20iPadOS%2017%2B-0A84FF?style=flat-square)](#3-step-free-self-signing-install)
[![Swift](https://img.shields.io/badge/Built%20with-Swift%206%20%C2%B7%20SwiftUI-F05138?style=flat-square)](#build-from-source)
[![Universal](https://img.shields.io/badge/Universal-iPad%20%2B%20iPhone-B87333?style=flat-square)](#3-step-free-self-signing-install)

[简体中文](README.md) | **English** · [Website](https://venom93pu.github.io/openhoyi-iOS/) · [Download Latest IPA](https://github.com/Venom93Pu/openhoyi-iOS/releases/latest) · [Security](SECURITY.md) · [Contributing](CONTRIBUTING.md)

</div>

---

OpenHOYI for iOS &amp; iPadOS is an independently built, pure Swift / SwiftUI client designed to turn an iPad into a clear countertop espresso console while adapting cleanly to iPhone portrait and landscape screens. One Universal installer covers both iPad and iPhone using just **1 free Apple ID signing slot**. Zero third-party analytics—your machine passwords and API keys stay local to your device by default.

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
- **Self-learning preheat countdown &amp; background ready alerts**: Learns your machine's heating pace across temperature zones to estimate remaining warmup time, with an optional grouphead soak timer (never disguising boiler temperature as a grouphead sensor). Plays a gentle foreground chime when ready and delivers a single deduplicated local notification when in the background or locked (quiet on everyday `±1°C` tweaks, and requests notification permission only when you opt in).
- **5×7 LED dot-matrix OLED dim standby &amp; cup-drop wake**: After idle time, the full-screen bar standby screen smoothly enters a pure-black 5×7 dot-matrix dim view (hiding unlit dots with periodic subtle pixel shift to protect OLED panels and restoring your original brightness on exit). Tap the screen to return to bright standby, or set a cup steadily onto your Bluetooth scale to leave standby straight into brew prep—with instant full-brightness dismissal on any blocking machine alarm.
- **Hardware safety first**: Control is enabled only on verified **`1.1.3`–`1.1.6`** firmware; all other versions stay read-only. Blocking machine alarms halt commands immediately, pulling the physical left brew lever enters read-only observation without showing misleading stop buttons, scale-required advanced curves refuse to start without a scale and stop immediately if the scale drops mid-shot, and real-device stability safeguards keep long countertop standby sessions dependable.
- **Clean 5-category Settings hub**: Organizes settings into 5 clear groups (**Appearance &amp; Display**, **Bar &amp; Sound**, **HOYI.AI Advisor**, **Sync &amp; Backup**, **System &amp; Diagnostics**)—rendering a `268pt` sidebar + active detail pane on wide screens and a grouped `NavigationStack` on narrow portrait screens—with all three audio previews consolidated into one place.
- **Everyday station polish**: 20-second boiler stability cues, low-battery Bluetooth scale alerts, guided descaling and backflush care checks (verifying steam is off and boiler cooled down), plus Siri and Shortcuts queries and safe sleep.

### Liquid-Weight-First 1–20 Stage Advanced Curves &amp; Clearer Curve Editor
- **Go beyond 4 firmware stages**: Compose **1–20 stage advanced curves** freely mixing **constant pressure, pressure follow, flow control, and pump-off bloom pauses**—advancing automatically by live cup weight (g), time (s), or water volume (mL). Includes 4 built-in read-only advanced templates, lossless upgrade from traditional curves, lossy downgrade with clear notices, and **Advanced** category + **My Custom Only** library filters.
- **Upstream-aligned natural copy &amp; one-tap quick templates**: A unified **Classic | Advanced** bar switch sits at the top of both editors, with an in-editor **Apply Template** menu for all 4 built-in advanced presets (with replacement confirmation) and an **App-Only** info badge. A 2×2 summary grid presents temperature, stages, cut mode, and cup target cleanly; every stage action shows a live plain-language explanation, separates mid-shot cuts from final stop rules, folds safety limits into a single expandable **Safety Fallback** row (auto-expanding whenever a curve carries a non-zero final weight offset), and offers **Save** alongside **Save &amp; Use →** for one-tap activation.
- **Build curves without memorizing raw numbers**: Pick from four familiar styles—**Classic 9 bar**, **Lever Decline**, **Light-Roast Long Bloom**, and **Gentle Low Pressure**—then tune pre-infusion, peak, and taper. Switch into full stage-by-stage editing whenever you want fine control.
- **Tap the chart to jump straight to a stage**: Tap any section on the top spline preview to highlight it and scroll right to its parameters; modal editors disable accidental pull-to-dismiss so scrolling in landscape never drops unsaved edits.
- **Share v3 &amp; community imports**: Factory, traditional, and 1–20 stage advanced curves share one smooth chart renderer. **Share v3** links and QR codes decode locally in the built-in web relay (`website/curve/`) with full 1–20 stage previews and one-tap app import, alongside approximate imports from **Decent, GaggiMate, and Meticulous**.

### Acoustic Espresso Radar, Predictive Stop-by-Weight &amp; 12 Bluetooth Scale Adapters
- **Eyes-free acoustic &amp; haptic espresso radar with reliable Silent-Mode previews**: Keep your eyes on the naked portafilter stream instead of staring at the chart. Both audio players now share a unified reference-counted `HoyiAudioSessionCoordinator` using legal `.playback` mixing/ducking (fixing Silent Mode muting and legacy `.ambient + .duckOthers` `OSStatus -50` failures), adding a `35 ms` DAC wake lead-in and warm ~420 ms dual-tone preheat chime. Preview preheat chime, 3-cue acoustic radar (first drop → stage switch → finish), and encouragement cues directly in **Settings → Bar &amp; Sound** with live playing toggles, mutual exclusion, and a gentle `< 3%` media-volume hint; toggle **Key Events** (default) / **Full** / **Off** in the Extraction top bar while staying silent on pour-over sequences.
- **5 brands, 12 scale variants**: Works with popular models from BOOKOO, Felicita, TIMEMORE, Acaia, and DiFluid, supporting hardware/software tare and automatic stop-by-weight.
- **Gets closer to your target weight &amp; records true settled yield**: While connected to a scale, the app predicts pump stop early from live flow rate, observes post-stop dripping non-blockingly to refine future lag calibration, and saves the settled final cup weight to your shot history and AI review without inflating shot duration (preserving the pre-lift peak if you lift the cup early)—while stopping immediately if a scale disconnects or times out during a weight-driven shot.

### Extraction Lab (v0.13.0): Lever-to-Auto Clone, Blind Cupping &amp; P–Q Phase Portrait
- **Clone great manual lever shots into 1–20 stage advanced curves**: Tap **Clone to Curve** on any recorded shot to deterministically fit its telemetry into a valid Schema 4 advanced profile. Switch live between **Simple (3–4)**, **Balanced (5–8, default)**, and **Detailed (up to 16)** stages while comparing measured vs. fitted curves, pressure RMSE, and inferred temperature; low-flow soaks map automatically to pump-off bloom, unscaled shots degrade honestly to water/time exits, and one tap hands the draft into the Advanced Curve Editor.
- **Anti-spoiler Blind A/B/C Cupping Lab**: Launch from the History toolbar (keeping the 5-category Settings hub and 5-tab layout lean) in either **Live Brew** or **Pick History Shots** mode. Isolate a single variable (grind, temperature, curve, or brew ratio) across 2–3 shuffled cups while masking real recipe names and settings until reveal, rate with **Blind Tasting Note** tags, save snapshot-backed archives isolated from 30-day history trimming, optionally write conclusions back to bean notes and shot journals, and ask HOYI.AI to interpret the revealed session.
- **Video-synced P–Q phase portrait &amp; 0–100 consistency score**: Toggle **Timeline / P–Q Phase** right above the Shot History chart to inspect pressure-flow resistance loops, iso-resistance guides, and channeling spikes with bidirectional cursor sync to bottomless shot videos—plus full-width A/B P–Q overlays in Dual-Shot Comparison. Consistency scores compare against a pinned same-curve Ghost shot first (then a recent 5-shot median, or honestly report **Baseline Pending** with zero fabricated scores), breaking drift down across preinfusion, peak pressure, resistance stability, and finish flow/time, exposed 1:1 to HOYI.AI.

### Live Ghost Reference, Stage Cut Lines &amp; Puck Diagnostics
- **Compare against your best shot &amp; trace stage transitions**: Pin or auto-match a 5-star shot from the same bean or curve as a subtle dashed reference overlay on the live extraction chart. Advanced curves display crisp stage transition markers across live charts, shot replay, dual-shot comparison, and shared posters, with safe extended CSV exports (6 core columns plus optional beverage weight, stage index, and lever opening).
- **Clear post-shot diagnostics**: Scrub horizontally across any saved shot to inspect exact recorded pressure, input flow, output flow, temperature, and beverage weight. Expand Puck Diagnostics to review resistance trends, conductance shifts, channeling spikes, and first-drip timing.

### Bottomless Shot Video Capture, Wireless Companion &amp; AI Visual Review
- **Silent multi-source capture (zero mic permission, zero BLE interference)**: Under **Devices → Camera**, record bottomless extractions automatically using built-in iPhone/iPad cameras, iPadOS 17+ external USB-C UVC cameras, a wireless iPhone Companion, or DIY LAN cameras (such as ESP32-CAM or Raspberry Pi) implementing the open `OpenHOYI Shot Camera v1` HTTP protocol. Recording starts and stops automatically across the post-stop drip tail and never blocks Bluetooth machine control or emergency stop.
- **iPad console + iPhone Wireless Camera Companion**: Put a second iPhone into full-screen Companion mode to pause its local BLE auto-reconnect, pair over local Wi-Fi via 6-digit PIN or QR code, and auto-transfer recorded clips back to your iPad. Capture and snapshots are strictly locked to the active full-screen Companion view to prevent background capture.
- **Precision tap-to-pin visual auto-alignment &amp; Bottomless Review Studio (v0.15.0)**: Capture retains multi-sample `GET /v1/camera/time` min-RTT clock calibration, stop-time first-frame recovery, and `CMSampleBuffer` PTS lag subtraction. In `v0.15.0`, the 100% offline visual aligner upgrades to `48×48` compact Top-16 delayed-baseline auto mode plus tap-to-pin remembered `16×16` local stream ROIs (precisely inverse-mapped across rotation and letterboxing, automatically falling back to full-frame auto mode if the tripod moves), enforces hardware-calibrated causality bounds (`±2.0s` / `[-1.0s, +3.5s]`) and strong edge-correlation gates, and derives cup outflow mini-curves from beverage weight for weight-only Bluetooth scales (such as DiFluid). A pure-Swift `ShotReviewMomentExtractor` pairs AI reviews with calibrated clips to render clickable timeline moment pins and live `±1.2s` bottom diagnosis captions in History playback, interactive evidence strips, an in-place `0.5× ±2.0s` looping clip-review sheet inside HOYI.AI, and a 1-tap zoomable 3×3 keyframe/photo lightbox—alongside one-tap 90° lossless rotation and the 30-clip / 1 GiB rolling cache.
- **Unified model-agnostic AI visual review**: Manage model vision capability badges, the top-level auto-review switch, opt-in visual auto-review (with Keychain Grant v2 consent that auto-resets on provider, base URL, or API key changes), and the app's single deep-review video attachment toggle (with a shortcut straight to **Devices → Camera**) all inside **Settings → HOYI.AI Advisor**. Shot History consolidates into one dynamic deep-review CTA and truthful source pill (`Curve + Video` / `Curve Only`), auto-staging an EXIF-stripped 3×3 telemetry-aligned contact sheet (plus anomaly close-up when calibrated) across DeepSeek Flash, OpenAI, Claude, and Gemini; the manual post-shot bar is renamed to **Quick Tasting Note** to stay distinct from AI reviews.

### HOYI.AI Brewing Advisor, Tool Harness 2.0, Synced Per-Shot Sessions &amp; HD Posters
- **Tool Harness 2.0 &amp; cross-device synced per-shot encrypted AI sessions (v0.15.0)**: Connect natively to **DeepSeek, OpenAI-compatible &amp; native Responses API (including local Ollama and stateless encrypted reasoning replay), Anthropic Claude, or Google Gemini**. `v0.15.0` introduces the single-call read-only `shot_review_dossier` bundle (24 local / 25 DeepSeek tools—returning shot metadata, compact 8-column telemetry `< 14 KiB`, puck physics, consistency benchmarks, recipe, bean detail, machine context, and calibrated video timestamps while registering seen IDs for read-before-propose), parallel read-only tool batch execution (keeping proposals strictly sequential), `<= 0` timestamp filter normalization in `extraction_history` (fixing OpenAI Responses strict-schema zero-fills), and tightened prompts. Every shot now keeps an independent encrypted session slot (shot-bound AAD + cascade cleanup on shot delete) with zoomable local &amp; synced image previews; per-shot sessions (with tombstones and peer re-encryption) and EXIF-stripped bounded JPEG previews (`ai/synced_previews/`, capped within the sync file budget) sync seamlessly across LAN / iCloud Drive / native private iCloud while preserving background streaming and bounded iOS background task preservation.
- **Full-module action cards with one-tap apply &amp; inline Undo**: Ask HOYI.AI to calibrate bean stock, mark bags finished or restore them, switch your default bean, prepare a dose, rename/categorize custom curves, assign quick preset slots (including built-in advanced presets), or clean up bad shots and old curves (up to 6 cards per turn). Lightweight updates apply in one tap with inline Undo; destructive actions require red confirmation with per-item checkboxes and lossless Undo (including bean refunds). Every mutation requires same-turn read verification first—AI never silently modifies data or controls hardware.
- **History in-place native Markdown report reader &amp; 4-up video keyframes in 1080px posters (v0.15.0)**: Saved AI Analysis Reports in Shot History now expand natively in place using selectable Markdown text, formatted tables, and local bottomless evidence thumbnails (readable offline even with zero API keys), cleanly separating **Expand/Collapse**, **Continue Shot Chat**, and **Export Long Image**. Exporting a 1080px Porcelain or Obsidian long poster defaults **Video Keyframes** ON whenever the bound shot has a ready local clip, rendering up to 4 upright, EXIF-stripped bottomless frames alongside optional 6+1 extraction curves, bean notes, puck summary, and bar signature (`<= 16000px` height cap).
- **Resilient long-chat context compaction &amp; natural-language replies (v0.15.1)**: Aligned with upstream PR `#389`. Summary compaction raises output headroom to `4,096` tokens with dedicated `60s` read / `90s` total timeouts, adds three-stage progressive input slimming, and trims `finishReason == .length` or oversized summaries cleanly at sentence/line boundaries. Soft-threshold compaction failures now skip silently with per-scope cooldown (at least 3 full turns or `+20k` tokens) instead of blocking replies, while hard-limit failures locally slide-trim only the oldest protocol turns while keeping 100% of visible chat intact (auth, key, rate-limit, cancel, and single oversized inputs still propagate cleanly). Background compaction reuses normal thinking progress copy, and both Chinese and English system prompts forbid exposing raw internal JSON field names or tool identifiers.
- **Three-way curve collaboration**: Ask AI to draft a starting curve for your active bean from inside the editor, fine-tune an AI curve proposal with the wizard or tap-to-edit chart, or send a work-in-progress draft to AI for feedback.

### Local Wi-Fi Direct Sync + Native Private iCloud &amp; CoffeeHub Bridge (Enhanced in v0.15.0)
- **One-tap incremental Wi-Fi sync (zero regression for free self-signing)**: Turn on **Act as Sync Host** on one device and pair another device on the same Wi-Fi via automatic discovery + 6-digit PIN, QR code, or host approval. Shot history, raw telemetry curves and stage-transition markers, traditional and 1–20 stage custom curves, pour sequences, beans (including soft-delete and freeze-paused aging state), default bean, themes/wallpapers, global &amp; **per-shot independent AI sessions**, EXIF-stripped bounded **AI image previews**, and **saved AI analysis reports** all sync incrementally—working reliably even with free Apple IDs and third-party re-signing while staying backward-compatible with older peers. Raw MP4 clips (`shot_media/`), uncompacted prompt images, machine passwords, and pairing tokens never leave your device.
- **Native private-scope iCloud container &amp; `coffee-hub/v1/` ecosystem bridge (paid signing opt-in)**: Default builds carry zero paid entitlements so free self-signing stays untouched. When signed with a paid Apple Developer account using [`Config/OpenHOYI.entitlements.example`](Config/OpenHOYI.entitlements.example), OpenHOYI unlocks a hidden private Ubiquity Container (`NSUbiquitousContainerIsDocumentScopePublic = false`, never cluttering the Files app) to exchange bean lots, **freeze-paused degassing clocks** (`frozenSinceISO` + accumulated frozen days), deduplicated brew ledgers, and tasting notes over `coffee-hub/v1/` with compatible bean-hub apps. Read-only **RoastSee Fusion** lab metrics and **Kaffelogic Nano 7** roast summaries surface in bean details, HOYI.AI, and Open MCP, alongside idle-gated `openhoyi://brew` ↔ `beanhub://bean` deep links (refusing automatic switches while brewing or preheating).
- **Opt-in shared iCloud Keychain AI credential sync (off by default)**: Paid-signed builds can opt in under **Settings → HOYI.AI Advisor** to share AI provider profiles and API keys across iPad and iPhone on the same Apple ID (never written to plaintext cloud folders or ZIP backups), automatically rotating visual consent Grant v2 epochs whenever a key updates. Machine passwords, LAN pairing tokens, and offline demo data always remain strictly local.
- **iCloud Drive folder sync &amp; Android-compatible backups kept**: Free-account devices with Files folder-picker support can still sync via a shared iCloud Drive subfolder, and full ZIP export/import (including stage-marker sidecars) remains compatible with Android OpenHOYI backups.

### Frameless Home Bean Menu, Smart Grind Recommendations &amp; Open Ecosystem
- **Frameless Home Bean Menu &amp; history-weighted grind guidance**: Open today's bean menu right from the top of Home. Without changing storage schemas, the app computes a recency- and rating-weighted reference grind from your actual brew logs (separating espresso from filter, down-weighting low-rated outliers, and surfacing your latest next-shot adjustment note), falling back to each bean's **Initial reference grind** when no logs exist, with an optional toggle to show or hide grind rows on front cards.
- **Complete bean tracking**: Track active and archived bags with remaining weight, estimated shots left, and reference grind; low-bean reminders, automatic post-shot deduction, one-tap **Mark Finished / Restore**, and safe **Delete Batch** (with a 6-second top Undo bar), plus quick post-shot ratings and multi-filter history search.
- **Connected coffee tools**: Export or upload shots straight to **Visualizer.coffee**, sync beans over local Wi-Fi from the **Devices** tab with **BeanShelf** (preserving soft-delete tombstones), or turn on the foreground **Open MCP** server (28 tools, updated for full 1–20 stage advanced curves, built-in advanced presets, and anti-downgrade write validation) so Mac AI clients can work safely with your brewing and bean data.

---

## 3-Step Free Self-Signing Install

One Universal installer covers both **iPad and iPhone** and uses just **1 free Apple ID App ID**—no jailbreak and no paid Apple Developer account required.

1. **Download the unsigned IPA**
   Download [`OpenHOYI-v0.15.1-unsigned.ipa`](https://github.com/Venom93Pu/openhoyi-iOS/releases/download/v0.15.1/OpenHOYI-v0.15.1-unsigned.ipa) from [GitHub Releases (v0.15.1)](https://github.com/Venom93Pu/openhoyi-iOS/releases/tag/v0.15.1) (and optionally verify integrity with `SHA256SUMS.txt` on the same page).
2. **Install with your preferred sideloading tool**
   - **SideStore (recommended, computer-free refresh)**: Open SideStore on your iPad/iPhone, tap `+`, and choose the downloaded IPA.
   - **AltStore**: Run AltServer on macOS/Windows over the same Wi-Fi (or USB) and import the IPA in AltStore.
   - **Sideloadly**: Connect over USB, drop the IPA in, keep standard Normal Install mode, and sign with your personal Apple ID.
3. **Trust the certificate &amp; enable Developer Mode**
   Go to **Settings → General → VPN &amp; Device Management** to trust your personal Apple ID certificate, and make sure **Developer Mode** is enabled on iOS / iPadOS 17+.

> **Keeping Your Data Safe Across 7-Day Renewals**
> - **Never uninstall an expired build**—uninstalling wipes local app storage. Simply re-sign over the existing app using the same Apple ID and Bundle ID to restore everything in place.
> - Enable **Local Wi-Fi Sync** or **iCloud Drive folder sync**, or periodically export a ZIP backup under **Settings → Sync &amp; Backup** to the Files app.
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

- Live **1–20 stage advanced curve real-time hot-switching** (`0x02`) on a physical HOYI machine (`1.1.3`–`1.1.6`) across pressure, follow, flow, and bloom transitions—plus real cold-start boiler heating slope convergence, physical Bluetooth scale mid-shot disconnect emergency stop, mid-shot BLE recovery, real scale tare and adaptive drip-lag learning, and guided descaling checks;
- Real-device audio, notifications, brightness, and vibration handling: physical Silent-Mode audio previews across all three sound channels, CoreAudio background music mixing/ducking and Bluetooth speaker DAC wake feel, Taptic Engine feedback, iPhone lock-screen and Apple Watch preheat local notification delivery, real `UIScreen.brightness` dimming and restoration on exit/background/alarm, and physical Bluetooth scale cup-drop wake vs grinder/countertop vibration rejection;
- Local Wi-Fi auto-discovery, 6-digit PIN / QR pairing, and full incremental sync between physical iPads/iPhones, long-term iCloud Drive folder sync, paid-developer native private iCloud container (`coffee-hub/v1/`) sync, opt-in shared iCloud Keychain AI sync, same-device `beanhub://` ↔ `openhoyi://` deep links, plus local-network Bonjour discovery for BeanShelf and Open MCP;
- Physical iPhone/iPad camera recording (focus/AE-AF lock and torch), iPadOS 17+ USB-C external UVC cameras, cross-device physical iPad ↔ iPhone Wireless Camera Companion recording/transfer, physical ESP32-CAM / Raspberry Pi `OpenHOYI Shot Camera v1` cameras, and live multimodal API visual reviews;
- On-device Siri / Shortcuts invocation, paid live AI provider calls, and direct Visualizer.coffee uploads;

Please stay beside the machine during your first real runs and report any hardware quirks via [GitHub Issues](https://github.com/Venom93Pu/openhoyi-iOS/issues).

<details>
<summary><strong>Developer Verification &amp; Release Audit Details (v0.15.1)</strong></summary>

#### Automated Gates &amp; Audits (`v0.15.1` · Verified in Unit Tests / Mock / Simulators)

| Check | Result |
|---|---|
| SwiftPM unit tests (8 test targets) | **821 / 821 PASS** (48 XCTest + 773 Swift Testing: `HoyiProtocolTests` 72, `HoyiSessionTests` 54, `HoyiDiagnosticsTests` 144, `HoyiBluetoothTests` 76, `HoyiNetworkTests` 18, `HoyiDataTests` 232, `HoyiPresentationTests` 81, `HoyiAITests` 144 — `v0.15.1` adds 9 `AiCompactionResilienceTests` covering soft-threshold silent skip + cooldown, hard-limit local sliding-window trim, three-stage input slimming, sentence-boundary trimming on `finishReason == .length`, `60s/90s` dedicated timeouts, `reportedInput` non-double-counting, auth/rate-limit propagation, and bilingual internal-field redaction, zero warnings) |
| Web Share v3 cross-codec tests (Node) | **17 / 17 PASS** (`scripts/test_web_curve_v3.mjs`; `node --check website/curve/curve.js` &amp; `website/app.js` OK, zero RUM/analytics) |
| Dual-simulator sharded Mock XCUITests (iPad Pro 11" M5 + iPhone 18 Pro Max) | `v0.15.1` targeted regression `M5bAiWorkbenchUITests` **PASS** on both devices (iPad 169s / iPhone 177s), preserving the `v0.15.0` 3-suite × 2-device (10/10) baseline across AI Workbench, sidebar budget card, and safe areas |
| Release `arm64` SwiftUI stack-depth audit (`scripts/audit_release_stack_depth.py`) | **`RELEASE_STACK_DEPTH_AUDIT_OK`**: `159,490` symbols, `DEMANGLE_BAILOUTS = 0`, `MAX_DEMANGLED = 10,903` (`OVER_12K = 0`, well below the `< 12,000` real-device 1 MB stack limit); bundled `Assets.car`, `CFBundleIcons`, and `CFBundleIcons~ipad` verified |
| OpenSpec strict validation &amp; `Info.plist` | Active **37 / 37 PASS** &amp; Archived **37 / 37 PASS** (0 errors, 0 warnings); `plutil -lint Config/Info.plist` &amp; `Config/OpenHOYI.entitlements.example` OK (zero active `.entitlements` in default free-signing builds, 23 `PreferenceGroup` cases unchanged) |
| Public safety &amp; privacy audit (`scripts/audit_public_safety.py`) | **0 findings** (across remotes, git config, commit history, and tracked/historical blobs) |
| Release Unsigned IPA SHA-256 | [`OpenHOYI-v0.15.1-unsigned.ipa`](https://github.com/Venom93Pu/openhoyi-iOS/releases/download/v0.15.1/OpenHOYI-v0.15.1-unsigned.ipa) (~30.96 MiB): `2e3758702c7f81381aa11efddda2df1e5ed4f973f058d706f9a518e9697abb09` ([Release v0.15.1](https://github.com/Venom93Pu/openhoyi-iOS/releases/tag/v0.15.1)) |

#### Pending Physical Hardware &amp; Paid Developer Account Acceptance

- **Live long-chat compaction &amp; field-redaction fidelity (`v0.15.1`)**: verify real-API 4,096-token summary latency, soft-threshold silent cooldown recovery, and natural-language replies (zero exposed internal JSON keys or tool names) across all four live provider APIs with real keys.
- **Bottomless Review Studio, live Tool Harness 2.0 &amp; cross-device per-shot AI/preview sync (`v0.15.0`)**: verify tap-to-pin remembered `16×16` stream ROIs, causality bounds, and weight-derived outflow mini-curves on physical iPhone/iPad videos with far-distance narrow streams and weight-only Bluetooth scales (such as DiFluid); verify live multi-provider `shot_review_dossier` &amp; parallel read-only tool latency with real API keys, Photos add-only save prompts for 4-up keyframe posters, and physical iPad ↔ iPhone LAN/iCloud sync of per-shot encrypted sessions and EXIF-stripped image previews.

- **Physical bottomless capture vibration-resilient auto-alignment &amp; companion clock calibration (`v0.14.4`)**: verify `4×4` anti-aliased grid extraction, Top-48 self-locking ROI, vibration-pump floor subtraction, and dual-domain edge NCC on physical iPhone/iPad bottomless videos (including off-center/rotated clips with chrome reflections and steady 20s plateaus), and inspect `shot_video.auto_align` metrics in exported diagnostics alongside Align Studio anchor snapping.
- **Live OpenAI `/v1/responses` high-reasoning deep review (`v0.14.2`)**: run multi-step single-shot deep reviews against a real OpenAI API key with thinking enabled (e.g., `gpt-6.3-astra` at high reasoning effort) on a physical iPad/iPhone to confirm live `reasoning.encrypted_content` replay eliminates repeated `extraction_history` calls and records `responsesApi=true` / `replayedReasoning` cleanly in diagnostics.
- **Physical camera orientation, live cloud deep review &amp; iOS background task preservation (`v0.14.1`)**: verify `AVCaptureDevice.RotationCoordinator` landscape/portrait horizon capture on physical iPhone (including Wireless Companion) and iPad, mid-recording rotation stability, landscape QR scanner preview, lossless rotated Photos export, live multi-provider single-shot deep review comparison convergence, and bounded iOS background task survival across screen lock or brief app switching.

- **Paid Apple Developer native private iCloud &amp; shared Keychain (`v0.14.0`)**: after signing with a paid Apple Developer account and `Config/OpenHOYI.entitlements`, verify cross-device private-scope Ubiquity Container (`coffee-hub/v1/`) sync, offline conflict convergence, cold `.icloud` placeholder materialization, opt-in `coffeehub.ai.keys.v1` shared iCloud Keychain rotation + Grant v2 invalidation, and same-device `beanhub://bean/<id>` ↔ `openhoyi://brew?beanId=<id>` deep-link handoff &amp; active-brew safety blocking.
- **Physical lever-cloned hot-switch tracking &amp; live multi-cup blind brewing (`v0.13.0`)**: real-machine pressure/flow tracking accuracy when running cloned Schema 4 multi-stage curves via `0x02` hot-switching on a physical HOYI (`1.1.3`–`1.1.6`), plus live back-to-back 2–3 cup blind cupping with physical hardware and live HOYI.AI interpretation.

- **Physical Silent-Mode audio previews, CoreAudio mixing/ducking &amp; Bluetooth DAC feel (`v0.12.1`)**: audible playback on physical iPhone/iPad with Silent Mode engaged across all three sound previews, clean background music mixing &amp; `.duckOthers` restoration, `< 3%` media-volume hint behavior, and clean Bluetooth speaker attack with the `35 ms` DAC wake lead-in.
- **Physical cameras, Wireless Companion &amp; DIY LAN cameras (`v0.12.0`)**: real iPhone/iPad silent capture (focus/AE-AF lock and torch), iPadOS 17+ USB-C external UVC capture, cross-device physical iPad ↔ iPhone `Shot Camera v1` pairing/transfer, physical ESP32-CAM / Raspberry Pi cameras, and live multimodal API visual reviews.
- **Physical HOYI cold-start heating slope &amp; lock-screen alerts (`v0.11.0`)**: real 3-zone EMA heating slope convergence and ETA accuracy, optional grouphead soak timing, and physical iPhone lock-screen / Apple Watch local notification delivery and permission-denied fallback.
- **Physical audio mixing, OLED brightness restoration &amp; cup-drop vibration rejection (`v0.11.0`)**: `BrewAcousticSynthPlayer` CoreAudio background music mixing and Taptic feel, real `UIScreen.brightness` dim/restore across tap, cup wake, backgrounding, and alarm exits, plus physical Bluetooth scale cup-drop wake under grinder and countertop vibration.
- **Physical HOYI machine (`1.1.3`–`1.1.6`) live `0x02` stage hot-switching &amp; physical scale disconnect stop**: real-machine transitions across 1–20 stage constant pressure / follow / flow / bloom steps (weight, time, and water triggers), single-shot final target weight override, immediate emergency stop on physical Bluetooth scale power-off/disconnect, and `0x08` lever-write guard.
- Physical HOYI machine (`1.1.3`–`1.1.6`) runs across all 4 semantic curve styles, single-shot overrides, predictive stop-by-weight &amp; drip-lag learning, passive physical left-lever observation, mid-shot BLE frame resynchronization, descaling safety gates, and 20-second boiler thermal stability.
- Physical Bluetooth scale tare confirmation, scale switch/reconnect beverage-weight segmentation, and low-battery alerts.
- Cross-device physical iPad / iPhone Local Wi-Fi Full Sync: Local Network permission prompts, Bonjour peer discovery, 6-digit PIN / QR / host-approval pairing, Schema 4 curves &amp; `stage-markers` cross-device sync, DHCP IP refresh, and chunked large-wallpaper transfer; plus native iCloud Drive folder sync and Photos add-only permission prompts.
- On-device MetricKit crash/exit payload delivery, Siri / Shortcuts / Action Button execution (including live machine sleep safety gates), and live alarm auto-dismissal on the bar standby screen.
- On-device cross-device Bonjour discovery for BeanShelf / Open MCP, and background drain/resume lifecycle.
- Live paid multi-provider HOYI.AI long-reasoning conversations (unbounded tool calls), AI curve drafting &amp; review round-trips, DeepSeek OCR consent flow, and live Visualizer.coffee uploads.

</details>

---

## License, Credits &amp; Safety Disclaimer

- **License**: Licensed under the **[GNU General Public License v2.0](LICENSE)**, aligned with upstream.
- **Credits**: Deep appreciation to [boolean93/openhoyi](https://github.com/boolean93/openhoyi) and the open-source coffee community for protocol discoveries, curve sharing formats, and inspiration.
- **Safety**: Espresso machines operate at high temperature and high pressure. **Never brew unattended.** Please read [SECURITY.md](SECURITY.md) before connecting to real hardware.
