(() => {
  'use strict';

  // =========================================================================
  // 1. Studio Screenshot Gallery Manifest (Contract: ./assets/screenshots/*)
  // =========================================================================
  const GALLERY_TABS = ['home', 'extraction', 'curves', 'history', 'ai', 'hub'];

  const GALLERY_SCENES = {
    home: {
      indexLabel: '01 / 06',
      primaryLightboxIndex: 0,
      zh: {
        title: '首页中控：双锅炉控温、粉液比算重与随手微调',
        desc: '换豆想临时改 1°C 或调整粉液比，直接在首页改完就冲，不会改坏原来的配方模板；锅炉真正站稳与蓝牙秤电量一目了然。',
      },
      en: {
        title: 'Bar Console: Dual-Boiler Control, Brew Ratio & Quick Tweaks',
        desc: 'Adjust temperature or calculate yield from your dose and brew ratio right on Home without altering saved recipes, with clear boiler stability and scale battery status.',
      },
    },
    extraction: {
      indexLabel: '02 / 06',
      primaryLightboxIndex: 2,
      zh: {
        title: '实时萃取：叠加高分参考轨，连秤自动预测提前停泵',
        desc: '开冲时叠上同一支豆好喝的那一杯做虚线参考，快慢一眼看清；连上蓝牙秤后会提前预测收尾，并随着每次冲煮自动校准余滴。',
      },
      en: {
        title: 'Live Brew: Ghost Reference Overlay & Predictive Auto-Stop',
        desc: 'Compare every shot live against a dashed Ghost curve from your best brew, while smart predictive stop learns after-drip timing for consistently accurate yield.',
      },
    },
    curves: {
      indexLabel: '03 / 06',
      primaryLightboxIndex: 4,
      zh: {
        title: '曲线创作：像调风味一样搭变压曲线，点图切段也能请 AI 帮忙',
        desc: '从四种经典风格起步，几步调好预浸、主萃与尾段；轻点预览曲线即可跳到对应段落，还能带着默认豆请 HOYI.AI 起草或复核。',
      },
      en: {
        title: 'Curve Studio: Guided Brew Styles, Tap-to-Edit & AI Collaboration',
        desc: 'Start from 4 classic espresso styles or flip to full stage editing anytime. Tap any part of the curve preview to jump straight to its controls, or ask HOYI.AI to draft.',
      },
    },
    history: {
      indexLabel: '04 / 06',
      primaryLightboxIndex: 5,
      zh: {
        title: '单杯复盘：直接看粉饼阻力走势与通道提醒',
        desc: '横向滑动曲线回看每一秒实测数据，直观呈现粉饼阻力、导流度、通道提醒、首滴时间和留水量，AI 也能据此给你调磨建议。',
      },
      en: {
        title: 'Shot Review: Puck Resistance Trends & Channeling Alerts',
        desc: 'Slide across the curve to inspect exact readings alongside puck resistance, flow conductance, channeling alerts, first drip, and retention—ready for AI dial-in advice.',
      },
    },
    ai: {
      indexLabel: '05 / 06',
      primaryLightboxIndex: 6,
      zh: {
        title: 'HOYI.AI 调豆助手：读懂单杯曲线并给出可编辑配方草稿',
        desc: '接入 DeepSeek、OpenAI / Ollama、Claude 与 Gemini，结合历史曲线、粉饼诊断与豆仓信息回答调磨问题；只出主意，绝不擅自控机或改库。',
      },
      en: {
        title: 'HOYI.AI Advisor: Shot Diagnostics & Editable Curve Drafts',
        desc: 'Connect DeepSeek, OpenAI / Ollama, Claude, or Gemini to analyze your shots, puck behavior, and beans—always advisory only, never touching hardware or overwriting recipes.',
      },
    },
    hub: {
      indexLabel: '06 / 06',
      primaryLightboxIndex: 7,
      zh: {
        title: '豆仓与同步：余量杯数一目了然，免费账号也能跨端自动同步',
        desc: '打开就知道每支豆还剩多少克、够冲几杯（不足一杯暖金提示）；在 iPad 和 iPhone 选同一个 iCloud 云盘文件夹，数据自动保持一致。',
      },
      en: {
        title: 'Beans & Sync: Remaining Cups at a Glance + Free iCloud Sync',
        desc: 'See remaining grams, peak flavor days, and cup estimates right away, and keep iPad and iPhone synced automatically through any shared iCloud Drive folder.',
      },
    },
  };

  const LIGHTBOX_SLIDES = [
    {
      tab: 'home',
      device: 'iPadOS',
      light: './assets/screenshots/ipad-home-light.webp',
      dark: './assets/screenshots/ipad-home-dark.webp',
      zh: {
        title: 'iPad 横屏首页中控台',
        desc: '双锅炉实时温稳监控、首页随手微调水温与粉液比算重，专为放在吧台长时间使用打造。',
      },
      en: {
        title: 'iPad Landscape Bar Console',
        desc: 'Dual-boiler temperature stability, inline tweaks, and brew-ratio yield calculation built for desktop bar use.',
      },
    },
    {
      tab: 'home',
      device: 'iOS',
      light: './assets/screenshots/iphone-home-light.webp',
      dark: './assets/screenshots/iphone-home-dark.webp',
      zh: {
        title: 'iPhone 竖屏首页中控',
        desc: '同一个安装包原生适配 iPhone 竖屏，单手就能切常用配方、算粉液比和查看蓝牙秤状态。',
      },
      en: {
        title: 'iPhone Portrait Console',
        desc: 'The same app adapts natively to iPhone portrait for one-handed preset switching, brew ratios, and scale readiness.',
      },
    },
    {
      tab: 'extraction',
      device: 'iPadOS',
      light: './assets/screenshots/ipad-extraction-light.webp',
      dark: './assets/screenshots/ipad-extraction-dark.webp',
      zh: {
        title: 'iPad 实时萃取与参考曲线叠底',
        desc: '压力、注水/出液流速、水温与液重同屏呈现，叠加高分历史虚线参考曲线，萃取节奏一眼掌握。',
      },
      en: {
        title: 'iPad Live Brew & Ghost Reference Curve',
        desc: 'Pressure, water & cup flow, temperature, and weight plotted cleanly with a live dashed Ghost reference curve.',
      },
    },
    {
      tab: 'extraction',
      device: 'iOS',
      light: './assets/screenshots/iphone-extraction-light.webp',
      dark: './assets/screenshots/iphone-extraction-dark.webp',
      zh: {
        title: 'iPhone 随身实时看萃取',
        desc: '清晰易读的实时数字与预测提前停泵进度，底部急停按钮避开系统手势条，随时点得到。',
      },
      en: {
        title: 'iPhone Live Brew Monitor',
        desc: 'Clear live telemetry and predictive auto-stop progress with an unobstructed bottom stop control.',
      },
    },
    {
      tab: 'curves',
      device: 'iPadOS',
      light: './assets/screenshots/ipad-curve-semantic-light.webp',
      dark: './assets/screenshots/ipad-curve-semantic-dark.webp',
      zh: {
        title: '曲线风味向导、点图切段与 AI 起草',
        desc: '无需写复杂参数，几步搭出变压曲线；轻点预览图直接跳到对应段，也能一键请 HOYI.AI 起草或复核。',
      },
      en: {
        title: 'Curve Style Wizard, Tap-to-Edit & AI Draft',
        desc: 'Build a pressure/flow profile in a few flavor-first steps, tap the curve to jump between stages, or collaborate with HOYI.AI.',
      },
    },
    {
      tab: 'history',
      device: 'iPadOS',
      light: './assets/screenshots/ipad-history-physics-light.webp',
      dark: './assets/screenshots/ipad-history-physics-dark.webp',
      zh: {
        title: '单杯复盘与粉饼状态诊断',
        desc: '手指滑过曲线即可逐秒回看原始数据，同步展示粉饼阻力走势、导流度、通道提醒与留水量。',
      },
      en: {
        title: 'Shot Review & Puck Diagnostics',
        desc: 'Scrub second-by-second shot data alongside puck resistance trends, conductance, channeling alerts, and water retention.',
      },
    },
    {
      tab: 'ai',
      device: 'iPadOS',
      light: './assets/screenshots/ipad-ai-light.webp',
      dark: './assets/screenshots/ipad-ai-dark.webp',
      zh: {
        title: 'HOYI.AI 调豆助手与可视化曲线草稿',
        desc: '结合历史曲线、粉饼诊断与豆仓信息解答调磨问题，给出的配方草稿进入编辑器确认后才会保存。',
      },
      en: {
        title: 'HOYI.AI Advisor & Visual Curve Drafts',
        desc: 'Combines shot curves, puck diagnostics, and bean notes to suggest dial-in tweaks and editable curve drafts.',
      },
    },
    {
      tab: 'hub',
      device: 'iPadOS',
      light: './assets/screenshots/ipad-beans-sync-light.webp',
      dark: './assets/screenshots/ipad-beans-sync-dark.webp',
      zh: {
        title: '豆仓卡片与免费账号 iCloud 云盘同步',
        desc: '直观查看豆子余量、赏味期和估算杯数；选好同一个 iCloud 云盘文件夹，iPad 和 iPhone 自动保持同步。',
      },
      en: {
        title: 'Bean Inventory & Free-Account iCloud Sync',
        desc: 'Track bean weight, peak flavor window, and cup counts while keeping iPad and iPhone synced via iCloud Drive.',
      },
    },
  ];

  // =========================================================================
  // 2. Bilingual ZH / EN Dictionary (100% aligned with index.html data-i18n)
  // =========================================================================
  const I18N_EN = {
    _title: 'OpenHOYI for iOS & iPadOS — Native Coffee Console for iPad & iPhone',
    skip_main: 'Skip to content',
    nav_preview: 'Interface',
    nav_features: 'Features',
    nav_install: 'Install Guide',
    nav_compat: 'Compatibility',
    nav_curve: 'Curve Relay ↗',
    nav_download: 'Get IPA',
    hero_badge: 'Native iPad Bar Console + iPhone Companion · GPL-2.0 Open Source · Zero Tracking',
    hero_h1_line1: 'HOYI espresso craft,',
    hero_h1_line2: 'crafted natively for iPad & iPhone',
    hero_lede: 'An independent native Apple app for HOYI espresso machines. Designed in Studio warm white and OLED pure black, v0.14.4 upgrades the 100% offline video↔curve auto-alignment engine (4×4 anti-aliased grid sampling, global AE/AWB drift cancellation, orientation-agnostic Top-48 self-locking stream ROI, vibration-pump floor subtraction, and dual-domain edge-derivative NCC) alongside the zero-scroll Align Studio, OpenAI Responses encrypted reasoning continuity, background HOYI.AI streaming, native private iCloud & coffee-hub/v1/ sync, the Extraction Lab, 5-category Settings, acoustic radar, 1–20 stage curves, and Local Wi-Fi sync. One app for both iPad and iPhone—all data stays yours.',
    rel_spec: 'Universal iPad & iPhone Package (Unsigned IPA) · iOS 17+',
    rel_sha_label: 'SHA-256',
    copy_btn: 'Copy',
    rel_status_fallback: 'Latest Release · Free Personal Apple ID Self-Sign Ready',
    hero_cta_download: 'Download Unsigned IPA',
    hero_cta_install: 'Install & Renewal Guide',
    tab_home: 'Bar Console',
    tab_extract: 'Live Brew',
    tab_curves: 'Curve Studio',
    tab_history: 'Shot Review',
    tab_ai: 'HOYI.AI',
    tab_hub: 'Beans & Sync',
    preview_hint: 'Click ◐ above to switch Light / OLED Dark screenshots live · Click any screen to zoom',
    zoom_hint: 'Zoom',
    cap_ipad_home: 'Landscape Console · Dual-Boiler Control & Quick Tweaks',
    cap_iphone_home: 'One-Hand Portrait · Brew Ratios & Favorite Presets',
    cap_ipad_ext: 'Live Brew · Top-Rated Ghost Curve Overlay',
    cap_iphone_ext: 'Pocket Monitor · Predictive Auto-Stop',
    cap_ipad_curves: 'Style Wizard ⇄ Pro Stages · Tap Curve to Jump & AI Draft',
    cap_ipad_history: 'Shot Review · Puck Resistance, Conductance & Channeling Alerts',
    cap_ipad_ai: 'HOYI.AI Dial-In Advisor · Shot Review & Editable Curve Drafts',
    cap_ipad_hub: 'Bean Inventory & Free-Account iCloud Drive Auto Sync',
    scene_home_t: GALLERY_SCENES.home.en.title,
    scene_home_d: GALLERY_SCENES.home.en.desc,
    gallery_fullscreen: 'Fullscreen ↗',
    hl1_t: 'Local Wi-Fi + Native Private iCloud Bridge',
    hl1_d: 'Free self-signing keeps 6-PIN LAN sync & iCloud folder sync; paid signing unlocks a hidden private iCloud container & CoffeeHub bridge.',
    hl2_t: '1–20 Stage Advanced Curves',
    hl2_d: 'Mix constant pressure, flow control, and pump-off bloom by weight, time, or water—with 4 built-in templates and Share v3 previews.',
    hl3_t: 'Shot Video & AI Visual Review',
    hl3_d: 'Multi-sample clock sync & offline visual stream auto-alignment, zero-scroll Align Studio with First Drip/Stop anchors & ±0.1s nudges, horizon-level capture, one-tap 90° rotation, and 3×3 AI keyframe sheets.',
    hl4_t: 'Preheat ETA, Acoustic Radar & Cup Wake',
    hl4_d: 'Self-learning preheat alerts, music-friendly audio espresso cues, and 5×7 OLED dim standby with cup-drop wake.',
    feat_title: 'Thoughtful tools for every cup at your bar',
    feat_lede: 'Clean, legible, and free of clutter—from v0.14.4 vibration-resilient self-locking ROI video auto-alignment and zero-scroll Align Studio to OpenAI Responses reasoning continuity, native private iCloud & CoffeeHub sync, the Extraction Lab, 1–20 stage curves, and Local Wi-Fi sync.',
    fv14_tag: 'v0.14.0 · Native Private iCloud · CoffeeHub Bridge · Shared AI Keychain',
    fv14_title: 'Hidden Private iCloud Container, coffee-hub/v1/ Ecosystem Bridge, Freeze-Paused Aging & Opt-In Shared AI Keychain',
    fv14_desc: 'v0.14.0 establishes the shared coffee-ecosystem sync layer while keeping free Apple ID self-signing 100% intact: default builds carry zero paid entitlements and keep Local Wi-Fi + folder-picker sync working out of the box; paid Apple Developer builds unlock a hidden private Ubiquity Container for bidirectional bean/brew sync, freeze-paused degassing clocks, RoastSee & Kaffelogic read-only context, opt-in shared iCloud Keychain AI sync, and idle-gated deep links.',
    fv14_g1_t: 'Hidden Private iCloud Container (Zero Free-Sign Regression)',
    fv14_g1: 'Uses a private data scope that stays hidden from the iOS Files app; free self-signed and third-party re-signed builds cleanly fall back to folder-picker + LAN sync with zero errors.',
    fv14_g2_t: 'coffee-hub/v1/ Bridge & Freeze-Paused Bean Aging',
    fv14_g2: 'Bidirectionally syncs bean lots, atomic freeze-paused rest clocks (subtracting accumulated frozen days), and deduplicated brew ledgers with compatible bean-hub apps.',
    fv14_g3_t: 'RoastSee / Kaffelogic Cards & HOYI.AI / MCP Context',
    fv14_g3: 'Surfaces read-only RoastSee Fusion moisture/density/Agtron readings and Kaffelogic Nano 7 roast summaries in bean details and injects them 1:1 into HOYI.AI and Open MCP.',
    fv14_g4_t: 'Opt-In Shared AI Keychain & Idle-Gated Deep Links',
    fv14_g4: 'Optionally shares AI keys across same-Apple-ID iPad/iPhone (off by default, auto-rotates visual Grant v2 epochs on key updates, machine passwords stay local) with safe openhoyi://brew ⇄ beanhub://bean handoff.',
    f0_tag: 'Extraction Lab · Lever-to-Auto Clone · Blind Cupping · P–Q Phase Portrait',
    f0_title: 'Clone Great Lever Shots into Advanced Curves, Run Anti-Spoiler Blind Tests, and Sync P–Q Phase Loops With Video',
    f0_desc: 'Built-in Extraction Lab keeps the 5-category Settings hub and single-track AI review clean: deterministically fit any recorded shot into a valid Schema 4 advanced profile across Simple / Balanced / Detailed tiers; run 2–3 cup single-variable blind tastings (live brew or history pick) with masked recipes until reveal and snapshot-backed bean writeback; and switch Shot History or Dual-Shot Comparison into a video-synced P–Q phase portrait with honest 0–100 consistency scoring.',
    f0_g1_t: 'Lever-to-Auto 3-Tier Curve Clone',
    f0_g1: 'Compare Simple (3–4), Balanced (5–8), and Detailed (up to 16) fits with live measured-vs-fitted overlays & RMSE summaries; auto-maps low-flow soaks to bloom, degrades unscaled shots honestly to water/time exits, and prefills the Advanced Curve Editor.',
    f0_g2_t: 'Anti-Spoiler Blind Cupping Lab (2–3 Cups)',
    f0_g2: 'Open from the History toolbar to test grind, temp, curve, or brew ratio with shuffled codes; masks real variables until reveal, saves 30-day-trim-safe snapshots, appends idempotent bean notes, and offers one-tap HOYI.AI interpretation.',
    f0_g3_t: 'Video-Synced P–Q Phase Portrait',
    f0_g3: 'Switch Shot History between Timeline and P–Q Phase with iso-resistance guides, channeling spike diamonds, and bidirectional bottomless video cursor sync—plus full-width A/B P–Q overlays in Dual-Shot Comparison.',
    f0_g4_t: 'Honest 0–100 Consistency & 4-Factor Drift',
    f0_g4: 'Benchmarks against a pinned same-curve Ghost shot first, then a recent 5-shot median (honestly reporting Baseline Pending with zero fabricated scores on cold start), breaking down preinfusion, peak pressure, resistance stability, and finish flow/time for UI & HOYI.AI.',
    f1_tag: 'Cross-Device Sync · Local Wi-Fi First',
    f1_title: 'Automatic Local Wi-Fi Full Sync Across iPad & iPhone—No Folder Picker Needed',
    f1_desc: 'Enable Act as Sync Host on one device and pair your other device over the same Wi-Fi with a 6-digit PIN, QR code, or one-tap host approval. Beans (including soft-delete status), traditional and 1–20 stage advanced curves, stage markers, shot history, wallpapers, and AI reports stay incrementally in sync even under third-party re-signing, with iCloud Drive kept as an option.',
    f1_g1_t: '6-Digit PIN Direct Sync',
    f1_g1: 'Exchanges only changed files over your local Wi-Fi with automatic conflict merging and chunked wallpaper transfer.',
    f1_g2_t: 'AI Chats & Reports Synced',
    f1_g2: 'Syncs text-only chats and standalone AI analysis reports so peer devices can read and share reports even without an API key.',
    f1_g3_t: 'Never Double-Deducts Beans',
    f1_g3: 'Deduplicates every shot across devices so your remaining bean weight always stays accurate.',
    f1_g4_t: 'Pauses While Brewing, Keys Stay Local',
    f1_g4: 'Automatically pauses during active shots; machine passwords and demo data never leave your device, and AI keys stay local by default.',
    f2_tag: 'Bar Presence · Preheat & Dim Standby',
    f2_title: 'Self-Learning Preheat Countdown, 5×7 OLED Dim Standby & Cup Wake',
    f2_desc: 'Learns your boiler heating pace to show a steady warmup countdown with an optional grouphead soak timer, playing a foreground chime or sending a lock-screen alert when ready (quiet on ±1°C tweaks), alongside Home\'s frameless bean menu and grind guidance.',
    f2_s1: '5×7 OLED Dim Standby & Two-Tier Wake: Pure-black off-dot-free matrix with anti-burn-in shift restores brightness on exit; tap to brighten standby, set a cup on your Bluetooth scale to jump into brew prep, and alarms dismiss instantly.',
    f2_s2: 'Predictive Auto-Stop & True Cup Yield: Uses live flow to stop early, refines after-drip calibration, records settled cup weight, and halts immediately on scale disconnect.',
    f2_s3: 'Single-Shot Tweaks & Reference Grind: Adjust temperature or an advanced curve\'s target weight right on Home without editing saved recipes, with initial reference grind fallback on new bags.',
    f3_tag: 'Advanced Curves · Clear Copy & Quick Templates',
    f3_title: '1–20 Stage Liquid-Weight Curves + One-Tap Templates & Style Wizard',
    f3_desc: 'Freely mix constant pressure, pressure follow, flow control, and pump-off bloom across 1–20 stages triggered by weight, time, or water. Unified Classic | Advanced switch, in-editor Apply Template menu for 4 built-in presets, plain-language action hints, collapsible Safety Fallback, and Save & Use → activation.',
    f3_l1_t: 'Tap the Curve to Jump, Scroll Safely in Landscape',
    f3_l1_d: 'One smooth renderer for factory, traditional, and 1–20 stage curves; tap any stage to edit and scroll freely without accidental sheet dismissal.',
    f3_l2_t: 'Full AI & MCP Understanding',
    f3_l2_d: 'HOYI.AI and Open MCP read all 1–20 stages cleanly (zero fake bloom pressure) and block accidental legacy overwrites.',
    f3_l3_t: 'Share v3 Links & Posters',
    f3_l3_d: 'Share QR posters or v3 links that friends can preview locally in any browser and import straight into the app.',
    f4_tag: 'Acoustic Radar · Live Ghost · Puck Check',
    f4_title: 'Eyes-Free Acoustic Shot Radar, Live Ghost Overlay & Puck Diagnostics',
    f4_desc: 'Toggle 3-mode pure-memory audio cues from the Extraction top bar (mixing cleanly with music and staying silent on pour-over) for first drip, stage cuts, 3/2/1 g countdown, and channeling alerts—alongside dashed Ghost curves, stage markers, puck resistance, and extended CSV.',
    f4_toggle_on: 'Smoothing ON · Compare Raw',
    f4_toggle_off: 'Raw Readings · Enable Smoothing',
    f4_note: 'Smoothing is display-only to keep lines easy to read—it never alters raw recordings, auto-stop, or bean tracking, and never fakes scale readings.',
    f5_tag: 'HOYI.AI · Advisory Only · Never Controls Machine',
    f5_title: 'Four AI Providers With Full-Module Action Cards, Inline Undo & HD Posters',
    f5_desc: 'Connect DeepSeek, OpenAI (including native Responses API encrypted reasoning continuity and local Ollama on your home Wi-Fi), Claude, or Gemini with efficient single-shot deep review—combining read-only same-bean/same-curve comparison, live consistency benchmarks, empty-filter normalization, and clear full-history metadata without pruning any tools. Close the AI sheet (×) anytime to keep running in the background with status badges across tabs and bounded iOS background preservation; propose up to 6 confirmed action cards per turn with inline Undo and 1080px long-poster export. Strictly zero silent writes and zero hardware control.',
    f5_p1: 'Direct official endpoints, optional web search, and explicit confirmation before cloud image OCR',
    f5_p2: 'Automatically supports latest models and works with free local Ollama on your LAN',
    f5_p3: 'Native streaming replies with clean tables and readable dial-in advice',
    f5_p4: 'Keys stay in Apple Keychain & secure headers, with adjustable reasoning depth',
    f6_tag: 'Community · Care & Everyday Polish',
    f6_title: 'Visualizer.coffee Upload, Multi-Machine Import & Descale Guide',
    f6_desc: 'Stay connected with the specialty coffee community and keep your machine healthy: share shots to Visualizer.coffee, bring in curves from popular machines, follow safety-checked descale & backflush guides, and rate cups right after brewing.',
    f6_g1_t: 'Visualizer.coffee Direct Upload',
    f6_g1: 'Export standard shot files or upload directly with your account; offline demo mode never sends network traffic.',
    f6_g2_t: 'Import Curves from Other Machines',
    f6_g2: 'Convert curves from Decent, GaggiMate, and Meticulous with clear notes on any approximations before saving.',
    f6_g3_t: 'Safe Descale & Maintenance Log',
    f6_g3: 'Checks that steam is off and boiler is ≤60°C before guiding descale or backflush steps, and tracks intervals.',
    f6_g4_t: 'Quick Tasting Note & Smart Beans',
    f6_g4: 'Rate each cup right as it finishes, spot <1 cup beans in warm gold, and skip bean deduction on quick flushes.',
    f7_tag: 'Reliable Control · 12 Scales · Local Ecosystem',
    f7_title: 'Safe Machine Control, 12 Bluetooth Scales, BeanShelf & Open MCP',
    f7_desc: 'Hardware control is enabled only on verified HOYI firmware (1.1.3–1.1.6), with automatic safety blocking on machine alarms and reconnect recovery mid-shot. Also includes local Wi-Fi BeanShelf sync, Open MCP, a large-type Bar Standby screen, and Siri Shortcuts.',
    f7_inc_title: '✓ Full Backup Compatible with Android OpenHOYI',
    f7_chip_curves: 'Custom Curves',
    f7_chip_seq: 'Pour Sequences',
    f7_chip_beans: 'Beans & Default',
    f7_chip_hist: 'Shot History',
    f7_chip_chart: 'Display Prefs',
    f7_exc_title: '✕ Private Data That Stays on This Device',
    f7_ex_ble: 'Bluetooth Pairing & Machine Password',
    f7_ex_keys: 'AI & Sync Keys',
    f7_ex_mock: 'Offline Demo Data',
    f8_tag: 'Principles & Focused Scope',
    f8_title: 'Zero Tracking · 1 Free Slot · Built for Long Bar Sessions',
    f8_c1: 'Zero Tracking or Ads: No analytics or ad SDKs—your brew history and notes belong strictly on your devices and personal cloud.',
    f8_c2: 'One App for Both Devices: iPad and iPhone share just 1 free Apple ID self-signing slot with no extra extension slots consumed.',
    f8_c3: 'Crash-Safe & Mistap-Safe: Engineered for long, worry-free bar sessions on real devices with unobstructed stop controls.',
    f8_c4: 'Focused GPL-2.0 Craft: Leaves out thermal printer clutter to stay fast and lean while preserving Android backup compatibility.',
    inst_title: 'Free Personal Apple ID Install & 7-Day Renewal Guide',
    inst_lede: 'One package runs natively on both iPad and iPhone while using just 1 free Apple ID slot. No paid developer membership required, and iCloud Drive sync works right away.',
    tool_sidestore: 'SideStore (Recommended)',
    tool_xcode: 'Xcode Source Build',
    ss_1_t: 'Download the Unsigned IPA & Check SHA-256',
    ss_1_d: 'Download OpenHOYI-v0.14.4-unsigned.ipa from GitHub Releases into the iOS Files app and check its SHA-256.',
    ss_2_t: 'Tap "+" in SideStore to Install',
    ss_2_d: 'Open SideStore (with its local loopback VPN enabled) and pick the IPA. It uses only 1 free slot and installs in seconds.',
    ss_3_t: 'Trust Your Certificate & Enable Developer Mode',
    ss_3_d: 'Go to Settings → General → VPN & Device Management to trust your Apple ID certificate and ensure iOS Developer Mode is ON.',
    as_1_t: 'Run AltServer on Your Computer (Same Wi-Fi)',
    as_1_d: 'Start AltServer on macOS or Windows and keep your iPad/iPhone on the same Wi-Fi network (or connected via USB).',
    as_2_t: 'Import the IPA into AltStore',
    as_2_d: 'Share the file to AltStore or tap "+" in My Apps to sign and install OpenHOYI-v0.14.4-unsigned.ipa.',
    as_3_t: 'Refresh Every 7 Days Without Losing Data',
    as_3_d: 'Tap Refresh over Wi-Fi before the 7-day certificate expires—no uninstall needed.',
    sl_1_t: 'Connect via USB & Drop the IPA',
    sl_1_d: 'Open Sideloadly on macOS or Windows, connect your iPad/iPhone, and drag in OpenHOYI-v0.14.4-unsigned.ipa.',
    sl_2_t: 'Sign with Your Personal Apple ID',
    sl_2_d: 'Keep standard install mode with no extra injections and click Start.',
    sl_3_t: 'Always Renew In-Place—Never Uninstall First',
    sl_3_d: 'Enable Wi-Fi refresh or re-sign over the existing app with the same Apple ID to keep all data intact.',
    xc_1_t: 'Set Up Local Personal Signing',
    xc_1_d: 'Clone the repository, copy Config/LocalSigning.xcconfig.example to Config/LocalSigning.xcconfig, and enter your signing details.',
    xc_2_t: 'Generate & Run on Your Device',
    xc_2_d: 'Run xcodegen generate in the repo folder, open OpenHOYI.xcodeproj, and run HoyiApp.',
    xc_3_t: 'Try Every Screen Offline First',
    xc_3_d: 'Switch to the OpenHOYI-Mock scheme or enable offline demo mode inside the app—demo data is kept completely separate.',
    renew_title: '7-Day Renewal & Peace-of-Mind Tips',
    renew_1: 'Never uninstall an expired app: deleting it wipes local storage. Just re-sign in place with the same Apple ID and everything returns.',
    renew_2: 'Keep your data outside the app: turn on iCloud Drive auto sync or export backup ZIPs to Files so re-installs are effortless.',
    renew_3: 'Try offline before pairing: explore the curve studio, beans, and AI advisor in built-in demo mode without touching real machine data.',
    compat_title: 'Device Support & Honest Testing Progress',
    compat_lede: 'We clearly separate what is thoroughly verified in software from what benefits from ongoing real-machine testing.',
    bnd_ok_t: '✓ Thoroughly Verified in Software & Simulators (v0.14.4)',
    bnd_ok_1: '794 unit tests and 17 Web Share v3 cross-codec tests pass across v0.14.4 4×4 anti-aliased grid sampling, orientation-agnostic Top-48 self-locking stream ROI, global AE/AWB drift removal, vibration-floor subtraction, dual-domain edge-derivative NCC, and sparse BLE scale interpolation—plus OpenAI Responses encrypted reasoning replay, coffee-hub/v1/ bidirectional sync, the Extraction Lab, 1–20 stage curves, 12 scales, LAN sync, and Open MCP.',
    bnd_ok_2: 'v0.14.4 targeted regression dual-simulator UI suite passes 1/1 test (2/2 device runs) across iPad Pro 11" and iPhone 18 Pro Max (M8ShotVideoCaptureUITests 1/1) verifying shot video playback, the zero-scroll Align Studio sheet, synchronized mini telemetry curve, and ±0.1s precision nudges.',
    bnd_ok_3: 'Passed Release arm64 real-device stack-depth checks (154,912 symbols, 0 bailouts, max 10,903 < 12,000), strict OpenSpec validation (Active 37/37, Archived 34/34), and full open-source privacy audits (0 findings), with zero active paid entitlements in default free-signing builds.',
    bnd_ok_4: 'Want the full engineering test suite numbers and technical audit log? Expand the developer details at the bottom of the GitHub README.',
    bnd_wait_t: '! Pending Physical Hardware & Paid Developer Account Acceptance',
    bnd_wait_1: 'Physical machine (1.1.3–1.1.6) & Bluetooth scale runs: real-machine pressure/flow tracking accuracy on lever-cloned Schema 4 hot-switch curves and live multi-cup blind brewing, real cold-start heating slope convergence and soak cadence, live 1–20 stage hot-switching, physical scale disconnect stop, real scale cup-drop wake vs grinder/countertop vibration, after-drip learning, and ≤60°C descale checks.',
    bnd_wait_2: 'Physical capture auto-alignment, live OpenAI Responses & paid-signed iCloud / Keychain: physical iPhone/iPad & Wireless Companion multi-sample min-RTT clock sync, hardware PTS & offline visual auto-alignment accuracy across varied bar lighting, Align Studio First Drip/Stop snapping, live OpenAI /v1/responses high-reasoning deep reviews, bounded iOS background task preservation, plus paid-signed native private iCloud container (coffee-hub/v1/), opt-in shared iCloud Keychain, same-device beanhub:// ⇄ openhoyi:// deep links, Silent-Mode audio previews, Local Wi-Fi / iCloud sync, and Visualizer uploads.',
    bnd_wait_3: 'Safety Notice: Never leave an active brew unattended. Stay beside the machine during initial runs, confirm live readings update normally, and keep the physical hardware stop within reach.',
    scale_summary: 'View All 12 Supported Bluetooth Scales (5 Brands)',
    th_brand: 'Brand & Models',
    th_cap: 'Supported Features',
    sc_bookoo: 'Live weight, scale flow rate, battery, auto tare & stop-by-weight',
    sc_felicita: 'Gram weight, battery estimate, tare & stop-by-weight (older read-only models use app tare)',
    sc_timemore: 'Weight, flow rate, battery, tare & stop-by-weight (older models use app software tare)',
    sc_acaia: 'Gram weight, battery, manual or auto tare & stop-by-weight',
    sc_difluid: 'Gram weight, battery, tare & stop-by-weight (recent official scale firmware recommended)',
    cb_title: 'Share v3 Offline Recipe Relay (Open Directly in iPad / iPhone App)',
    cb_desc: 'Supports Share v3 (1–20 stage liquid-weight advanced curves) while staying compatible with Android OpenHOYI links. Preview high-res curves and pour-over steps locally in your browser—nothing is uploaded—then tap once to import into OpenHOYI on iPad or iPhone.',
    cb_demo: 'Preview Sample Curve ↗',
    cb_tool: 'Open Link Decoder',
    footer_ack: 'Independent personal open-source client licensed under GPL-2.0. Not affiliated with or endorsed by HOYI; provided AS-IS with zero third-party tracking. Deep thanks to upstream Android open-source project boolean93/openhoyi (GPL-2.0) and its community.',
    footer_curve: 'Curve Relay',
    footer_upstream: 'Upstream Android ↗',
  };

  const DEFAULT_REL_SPEC_ZH = 'iPad & iPhone 通用安装包（未签名 IPA）· iOS 17+';
  const I18N_ZH = {};
  document.querySelectorAll('[data-i18n]').forEach((el) => {
    I18N_ZH[el.dataset.i18n] = el.innerHTML;
  });
  I18N_ZH._title = document.title;

  let currentLang = 'zh';
  let currentTheme = 'light';
  let activeTab = 'home';
  let latestIpaSizeMb = null;
  let lightboxOpen = false;
  let lightboxIndex = 0;
  let lastFocusedBeforeLightbox = null;
  let smoothingOn = true;

  // =========================================================================
  // 3. Studio Light / OLED Dark Theme Toggle + Screenshot Live Sync
  // =========================================================================
  const root = document.documentElement;
  const themeMeta = document.getElementById('meta-theme-color');
  const themeToggle = document.getElementById('theme-toggle');
  const shotImages = Array.from(document.querySelectorAll('.shot-img'));

  function swapImageSource(img, nextSrc) {
    if (!img || !nextSrc || img.getAttribute('src') === nextSrc) return;
    img.classList.add('is-swapping');
    const preloader = new Image();
    let settled = false;
    const finish = () => {
      if (settled) return;
      settled = true;
      img.src = nextSrc;
      requestAnimationFrame(() => img.classList.remove('is-swapping'));
    };
    preloader.onload = finish;
    preloader.onerror = finish;
    preloader.src = nextSrc;
    if (preloader.complete) finish();
  }

  function syncScreenshotsToTheme(mode) {
    const isDark = mode === 'dark';
    shotImages.forEach((img) => {
      const targetSrc = isDark ? img.dataset.darkSrc : img.dataset.lightSrc;
      swapImageSource(img, targetSrc);
    });
    if (lightboxOpen) {
      renderLightboxSlide();
    }
  }

  function applyTheme(mode, persist) {
    const dark = mode === 'dark';
    currentTheme = dark ? 'dark' : 'light';
    root.setAttribute('data-theme', currentTheme);
    if (themeMeta) themeMeta.setAttribute('content', dark ? '#000000' : '#F2F2EF');
    if (themeToggle) themeToggle.setAttribute('aria-pressed', String(dark));
    syncScreenshotsToTheme(currentTheme);
    if (persist) {
      try { localStorage.setItem('openhoyi_site_theme', currentTheme); } catch (_) {}
    }
  }

  if (themeToggle) {
    themeToggle.addEventListener('click', () => {
      const next = currentTheme === 'dark' ? 'light' : 'dark';
      applyTheme(next, true);
    });
  }

  // =========================================================================
  // 4. Dual-Device 6-Tab Gallery Switcher
  // =========================================================================
  const galleryTabButtons = Array.from(document.querySelectorAll('[data-gallery-tab]'));
  const galleryPanels = Array.from(document.querySelectorAll('[data-gallery-panel]'));
  const stepIndexEl = document.getElementById('gallery-step-index');
  const captionTitleEl = document.getElementById('gallery-caption-title');
  const captionDescEl = document.getElementById('gallery-caption-desc');
  const galleryPrevBtn = document.getElementById('gallery-prev-btn');
  const galleryNextBtn = document.getElementById('gallery-next-btn');
  const galleryOpenBtn = document.getElementById('gallery-open-lightbox-btn');

  function updateGalleryCaption() {
    const scene = GALLERY_SCENES[activeTab] || GALLERY_SCENES.home;
    const copy = currentLang === 'en' ? scene.en : scene.zh;
    if (stepIndexEl) stepIndexEl.textContent = scene.indexLabel;
    if (captionTitleEl) captionTitleEl.textContent = copy.title;
    if (captionDescEl) captionDescEl.textContent = copy.desc;
  }

  function activateGalleryTab(tabKey, focusTabButton) {
    if (!GALLERY_SCENES[tabKey]) return;
    activeTab = tabKey;
    galleryTabButtons.forEach((btn) => {
      const isSelected = btn.dataset.galleryTab === tabKey;
      btn.setAttribute('aria-selected', String(isSelected));
      btn.tabIndex = isSelected ? 0 : -1;
      if (isSelected && focusTabButton) btn.focus();
    });
    galleryPanels.forEach((panel) => {
      const match = panel.dataset.galleryPanel === tabKey;
      panel.hidden = !match;
      panel.classList.toggle('is-active', match);
    });
    updateGalleryCaption();
  }

  galleryTabButtons.forEach((btn, idx) => {
    btn.tabIndex = idx === 0 ? 0 : -1;
    btn.addEventListener('click', () => activateGalleryTab(btn.dataset.galleryTab, false));
    btn.addEventListener('keydown', (e) => {
      if (e.key !== 'ArrowRight' && e.key !== 'ArrowLeft' && e.key !== 'Home' && e.key !== 'End') return;
      e.preventDefault();
      let nextIdx = idx;
      if (e.key === 'ArrowRight') nextIdx = (idx + 1) % galleryTabButtons.length;
      else if (e.key === 'ArrowLeft') nextIdx = (idx - 1 + galleryTabButtons.length) % galleryTabButtons.length;
      else if (e.key === 'Home') nextIdx = 0;
      else if (e.key === 'End') nextIdx = galleryTabButtons.length - 1;
      activateGalleryTab(galleryTabButtons[nextIdx].dataset.galleryTab, true);
    });
  });

  if (galleryPrevBtn) {
    galleryPrevBtn.addEventListener('click', () => {
      const i = GALLERY_TABS.indexOf(activeTab);
      const prev = GALLERY_TABS[(i - 1 + GALLERY_TABS.length) % GALLERY_TABS.length];
      activateGalleryTab(prev, false);
    });
  }

  if (galleryNextBtn) {
    galleryNextBtn.addEventListener('click', () => {
      const i = GALLERY_TABS.indexOf(activeTab);
      const next = GALLERY_TABS[(i + 1) % GALLERY_TABS.length];
      activateGalleryTab(next, false);
    });
  }

  // =========================================================================
  // 5. Fullscreen Accessible Lightbox (Keyboard, Focus Trap, Touch Swipe)
  // =========================================================================
  const lightboxEl = document.getElementById('lightbox');
  const lightboxImg = document.getElementById('lightbox-img');
  const lightboxDevice = document.getElementById('lightbox-device');
  const lightboxThemePill = document.getElementById('lightbox-theme-pill');
  const lightboxTitle = document.getElementById('lightbox-title');
  const lightboxDesc = document.getElementById('lightbox-desc');
  const lightboxCounter = document.getElementById('lightbox-counter');
  const lightboxCloseBtn = document.getElementById('lightbox-close-btn');
  const lightboxPrevBtn = document.getElementById('lightbox-prev-btn');
  const lightboxNextBtn = document.getElementById('lightbox-next-btn');
  const lightboxStage = document.getElementById('lightbox-stage');
  const lightboxTriggers = Array.from(document.querySelectorAll('[data-lightbox-index]'));

  function updateTriggerA11yLabels() {
    lightboxTriggers.forEach((btn) => {
      const idx = Number(btn.dataset.lightboxIndex);
      const slide = LIGHTBOX_SLIDES[idx];
      if (!slide) return;
      const copy = currentLang === 'en' ? slide.en : slide.zh;
      btn.setAttribute('aria-label', currentLang === 'en' ? `Open fullscreen: ${copy.title}` : `放大查看：${copy.title}`);
      const img = btn.querySelector('img');
      if (img) img.alt = copy.title;
    });
    if (galleryPrevBtn) galleryPrevBtn.setAttribute('aria-label', currentLang === 'en' ? 'Previous screen' : '上一个界面');
    if (galleryNextBtn) galleryNextBtn.setAttribute('aria-label', currentLang === 'en' ? 'Next screen' : '下一个界面');
    if (lightboxCloseBtn) lightboxCloseBtn.setAttribute('aria-label', currentLang === 'en' ? 'Close fullscreen preview' : '关闭大图预览');
    if (lightboxPrevBtn) lightboxPrevBtn.setAttribute('aria-label', currentLang === 'en' ? 'Previous screenshot' : '上一张截图');
    if (lightboxNextBtn) lightboxNextBtn.setAttribute('aria-label', currentLang === 'en' ? 'Next screenshot' : '下一张截图');
  }

  function renderLightboxSlide() {
    const slide = LIGHTBOX_SLIDES[lightboxIndex];
    if (!slide || !lightboxImg) return;
    const copy = currentLang === 'en' ? slide.en : slide.zh;
    const src = currentTheme === 'dark' ? slide.dark : slide.light;
    if (lightboxImg.getAttribute('src') !== src) {
      lightboxImg.src = src;
    }
    lightboxImg.alt = copy.title;
    if (lightboxDevice) lightboxDevice.textContent = slide.device;
    if (lightboxThemePill) {
      lightboxThemePill.textContent = currentTheme === 'dark'
        ? (currentLang === 'en' ? 'OLED Dark' : 'OLED 纯黑')
        : (currentLang === 'en' ? 'Studio Light' : 'Studio 暖白');
    }
    if (lightboxTitle) lightboxTitle.textContent = copy.title;
    if (lightboxDesc) lightboxDesc.textContent = copy.desc;
    if (lightboxCounter) lightboxCounter.textContent = `${lightboxIndex + 1} / ${LIGHTBOX_SLIDES.length}`;
  }

  function openLightbox(index) {
    if (!lightboxEl) return;
    const total = LIGHTBOX_SLIDES.length;
    lightboxIndex = ((index % total) + total) % total;
    lastFocusedBeforeLightbox = document.activeElement instanceof HTMLElement ? document.activeElement : null;
    lightboxOpen = true;
    renderLightboxSlide();
    lightboxEl.hidden = false;
    document.body.classList.add('lightbox-open');
    if (lightboxCloseBtn) lightboxCloseBtn.focus();
  }

  function closeLightbox() {
    if (!lightboxEl || !lightboxOpen) return;
    lightboxOpen = false;
    lightboxEl.hidden = true;
    document.body.classList.remove('lightbox-open');
    if (lastFocusedBeforeLightbox && typeof lastFocusedBeforeLightbox.focus === 'function') {
      lastFocusedBeforeLightbox.focus();
    }
    lastFocusedBeforeLightbox = null;
  }

  function stepLightbox(delta) {
    const total = LIGHTBOX_SLIDES.length;
    lightboxIndex = (lightboxIndex + delta + total) % total;
    const slide = LIGHTBOX_SLIDES[lightboxIndex];
    if (slide && slide.tab && slide.tab !== activeTab) {
      activateGalleryTab(slide.tab, false);
    }
    renderLightboxSlide();
  }

  lightboxTriggers.forEach((btn) => {
    btn.addEventListener('click', () => {
      openLightbox(Number(btn.dataset.lightboxIndex) || 0);
    });
  });

  if (galleryOpenBtn) {
    galleryOpenBtn.addEventListener('click', () => {
      const scene = GALLERY_SCENES[activeTab] || GALLERY_SCENES.home;
      openLightbox(scene.primaryLightboxIndex || 0);
    });
  }

  document.querySelectorAll('[data-lightbox-close]').forEach((el) => {
    el.addEventListener('click', closeLightbox);
  });
  if (lightboxPrevBtn) lightboxPrevBtn.addEventListener('click', () => stepLightbox(-1));
  if (lightboxNextBtn) lightboxNextBtn.addEventListener('click', () => stepLightbox(1));

  document.addEventListener('keydown', (e) => {
    if (!lightboxOpen) return;
    if (e.key === 'Escape') {
      e.preventDefault();
      closeLightbox();
    } else if (e.key === 'ArrowLeft') {
      e.preventDefault();
      stepLightbox(-1);
    } else if (e.key === 'ArrowRight') {
      e.preventDefault();
      stepLightbox(1);
    } else if (e.key === 'Tab') {
      const focusables = [lightboxCloseBtn, lightboxPrevBtn, lightboxNextBtn].filter(Boolean);
      if (focusables.length === 0) return;
      const first = focusables[0];
      const last = focusables[focusables.length - 1];
      if (e.shiftKey && document.activeElement === first) {
        e.preventDefault();
        last.focus();
      } else if (!e.shiftKey && document.activeElement === last) {
        e.preventDefault();
        first.focus();
      }
    }
  });

  // Mobile touch swipe navigation inside lightbox
  if (lightboxStage) {
    let touchStartX = 0;
    let touchStartY = 0;
    let trackingTouch = false;

    lightboxStage.addEventListener('touchstart', (e) => {
      if (e.touches.length !== 1) {
        trackingTouch = false;
        return;
      }
      touchStartX = e.touches[0].clientX;
      touchStartY = e.touches[0].clientY;
      trackingTouch = true;
    }, { passive: true });

    lightboxStage.addEventListener('touchend', (e) => {
      if (!trackingTouch || !e.changedTouches.length) return;
      trackingTouch = false;
      const dx = e.changedTouches[0].clientX - touchStartX;
      const dy = e.changedTouches[0].clientY - touchStartY;
      if (Math.abs(dx) > 44 && Math.abs(dx) > Math.abs(dy) * 1.35) {
        stepLightbox(dx < 0 ? 1 : -1);
      }
    }, { passive: true });
  }

  // =========================================================================
  // 6. Bilingual Switcher + Curve Smoothing Demo + Self-Sign Tabs
  // =========================================================================
  const langToggle = document.getElementById('lang-toggle');
  const filterBtn = document.getElementById('filter-toggle-btn');
  const smoothPath = document.getElementById('curve-smooth-path');
  const rawPath = document.getElementById('curve-raw-path');
  const filterLabel = document.getElementById('filter-label');

  function updateReleaseSpecText() {
    const specEl = document.getElementById('rel-spec');
    if (!specEl) return;
    if (latestIpaSizeMb) {
      specEl.textContent = currentLang === 'en'
        ? `Universal iPad & iPhone Package (Unsigned IPA) · iOS 17+ · ${latestIpaSizeMb} MB`
        : `iPad & iPhone 通用安装包（未签名 IPA）· iOS 17+ · ${latestIpaSizeMb} MB`;
    } else {
      specEl.textContent = currentLang === 'en' ? I18N_EN.rel_spec : DEFAULT_REL_SPEC_ZH;
    }
  }

  function updateFilterButtonLabel() {
    if (!filterBtn) return;
    if (currentLang === 'en') {
      filterBtn.textContent = smoothingOn ? I18N_EN.f4_toggle_on : I18N_EN.f4_toggle_off;
    } else {
      filterBtn.textContent = smoothingOn ? '平滑已开启 · 对比原始' : '原始采样 · 开启曲线平滑';
    }
    if (filterLabel) {
      filterLabel.textContent = smoothingOn
        ? (currentLang === 'en' ? 'Smart Curve Smoothing + Ghost' : '智能曲线平滑 + 参考轨')
        : (currentLang === 'en' ? 'Raw Readings + Ghost' : '原始读数 + 参考轨');
    }
  }

  function applyLang(lang, persist) {
    currentLang = lang === 'en' ? 'en' : 'zh';
    document.documentElement.lang = currentLang === 'en' ? 'en' : 'zh-CN';
    document.title = currentLang === 'en' ? I18N_EN._title : I18N_ZH._title;
    if (langToggle) langToggle.textContent = currentLang === 'en' ? '中文' : 'EN';
    document.querySelectorAll('[data-i18n]').forEach((el) => {
      const key = el.dataset.i18n;
      if (currentLang === 'en' && I18N_EN[key] !== undefined) {
        if (key === 'footer_ack') {
          el.innerHTML = 'Independent personal open-source client licensed under <a href="https://github.com/Venom93Pu/openhoyi-iOS/blob/main/LICENSE" rel="noopener">GPL-2.0</a>. Not affiliated with or endorsed by HOYI; provided AS-IS with zero third-party tracking. Deep thanks to upstream Android open-source project <a href="https://github.com/boolean93/openhoyi" rel="noopener">boolean93/openhoyi</a> (GPL-2.0) and its community.';
        } else if (key === 'bnd_ok_4') {
          el.innerHTML = 'Want the full engineering test suite numbers and technical audit log? Expand the developer details at the bottom of the <a href="https://github.com/Venom93Pu/openhoyi-iOS#readme" rel="noopener">GitHub README</a>.';
        } else {
          el.textContent = I18N_EN[key];
        }
      } else if (I18N_ZH[key] !== undefined) {
        el.innerHTML = I18N_ZH[key];
      }
    });
    updateReleaseSpecText();
    updateFilterButtonLabel();
    updateGalleryCaption();
    updateTriggerA11yLabels();
    if (lightboxOpen) renderLightboxSlide();
    if (persist) {
      try { localStorage.setItem('openhoyi_site_lang', currentLang); } catch (_) {}
    }
  }

  if (filterBtn && smoothPath && rawPath) {
    filterBtn.addEventListener('click', () => {
      smoothingOn = !smoothingOn;
      filterBtn.setAttribute('aria-pressed', String(smoothingOn));
      smoothPath.style.opacity = smoothingOn ? '1' : '0';
      rawPath.style.opacity = smoothingOn ? '0.45' : '1';
      rawPath.setAttribute('stroke', smoothingOn ? 'var(--muted)' : 'var(--c-water-flow)');
      rawPath.setAttribute('stroke-width', smoothingOn ? '1.4' : '2.4');
      updateFilterButtonLabel();
    });
  }

  const toolButtons = Array.from(document.querySelectorAll('[data-tool]'));
  const toolPanels = Array.from(document.querySelectorAll('[data-tool-panel]'));
  toolButtons.forEach((btn) => {
    btn.addEventListener('click', () => {
      const t = btn.dataset.tool;
      toolButtons.forEach((b) => b.setAttribute('aria-pressed', String(b === btn)));
      toolPanels.forEach((p) => { p.hidden = p.dataset.toolPanel !== t; });
    });
  });

  // =========================================================================
  // 7. Copy Helpers (SHA-256 & Verification Command)
  // =========================================================================
  function bindCopy(btnId, textGetter) {
    const btn = document.getElementById(btnId);
    if (!btn) return;
    btn.addEventListener('click', () => {
      const text = textGetter();
      const mark = () => {
        const prev = btn.textContent;
        btn.textContent = currentLang === 'en' ? 'Copied ✓' : '已复制 ✓';
        setTimeout(() => { btn.textContent = prev; }, 1500);
      };
      if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(text).then(mark).catch(() => {});
      }
    });
  }

  const shaBtn = document.getElementById('copy-sha-btn');
  bindCopy('copy-sha-btn', () => (shaBtn && shaBtn.dataset.sha) || '');
  bindCopy('copy-cmd-btn', () => {
    const cmd = document.getElementById('verify-cmd');
    return cmd ? cmd.textContent : 'shasum -a 256 -c SHA256SUMS.txt';
  });

  // =========================================================================
  // 8. GitHub Releases API Live Hydration (Graceful Fallback to v0.14.4)
  // =========================================================================
  function hydrateLatestRelease() {
    if (typeof fetch !== 'function' || typeof AbortController !== 'function') return;
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), 5000);
    fetch('https://api.github.com/repos/Venom93Pu/openhoyi-iOS/releases/latest', {
      signal: ctrl.signal,
      headers: { Accept: 'application/vnd.github+json' },
    })
      .then((res) => (res.ok ? res.json() : Promise.reject(new Error('HTTP ' + res.status))))
      .then((rel) => {
        if (!rel || typeof rel.tag_name !== 'string') return;
        const assets = Array.isArray(rel.assets) ? rel.assets : [];
        const ipa = assets.find((a) => a && typeof a.name === 'string' && a.name.endsWith('.ipa') &&
          typeof a.browser_download_url === 'string' &&
          a.browser_download_url.startsWith('https://github.com/Venom93Pu/openhoyi-iOS/releases/download/'));
        const tagEl = document.getElementById('rel-tag');
        const dlBtn = document.getElementById('rel-download-btn');
        if (tagEl) {
          tagEl.textContent = rel.tag_name;
          if (tagEl.tagName === 'A' && typeof rel.html_url === 'string' &&
              rel.html_url.startsWith('https://github.com/Venom93Pu/openhoyi-iOS/releases/')) {
            tagEl.href = rel.html_url;
          }
        }
        if (dlBtn) {
          dlBtn.href = ipa ? ipa.browser_download_url : (rel.html_url || 'https://github.com/Venom93Pu/openhoyi-iOS/releases/tag/v0.14.4');
        }
        if (ipa && Number.isFinite(ipa.size) && ipa.size > 0) {
          latestIpaSizeMb = (ipa.size / (1024 * 1024)).toFixed(1);
          updateReleaseSpecText();
        }
        if (ipa && typeof ipa.digest === 'string' && /^sha256:[a-f0-9]{64}$/i.test(ipa.digest)) {
          const hex = ipa.digest.slice(7);
          const shortEl = document.getElementById('rel-sha-short');
          if (shortEl) shortEl.textContent = `${hex.slice(0, 8)}…${hex.slice(-6)}`;
          if (shaBtn) shaBtn.dataset.sha = hex;
        }
      })
      .catch(() => {
        // Repo may be private or network offline — static v0.14.4 fallback remains active and valid.
      })
      .finally(() => clearTimeout(timer));
  }

  // Boot (run after all state, DOM references, and handlers are initialized)
  const urlTheme = new URLSearchParams(window.location.search).get('theme');
  let savedTheme = null;
  try { savedTheme = localStorage.getItem('openhoyi_site_theme'); } catch (_) {}
  if (urlTheme === 'dark' || urlTheme === 'light') {
    applyTheme(urlTheme, false);
  } else if (savedTheme === 'dark' || savedTheme === 'light') {
    applyTheme(savedTheme, false);
  } else if (window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches) {
    applyTheme('dark', false);
  }

  const urlLang = new URLSearchParams(window.location.search).get('lang');
  let savedLang = null;
  try { savedLang = localStorage.getItem('openhoyi_site_lang'); } catch (_) {}
  if (urlLang === 'en' || (!urlLang && savedLang === 'en')) {
    applyLang('en', false);
  } else {
    updateFilterButtonLabel();
    updateGalleryCaption();
    updateTriggerA11yLabels();
  }
  if (langToggle) {
    langToggle.addEventListener('click', () => {
      applyLang(currentLang === 'zh' ? 'en' : 'zh', true);
    });
  }
  hydrateLatestRelease();
})();
