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
        title: '首页中控：双锅炉控温、粉液比算重与单杯微调',
        desc: '换豆想临时改 1°C 或调整粉液比，直接在首页改完就冲，不会改坏原来的配方模板；锅炉温稳和蓝牙秤电量也能一眼看清。',
      },
      en: {
        title: 'Home Console: Dual-Boiler Temps, Brew Ratio & Single-Shot Tweaks',
        desc: 'Bump temperature by 1°C or calculate yield from dose and brew ratio right on Home without touching saved profiles, with clear boiler stability and scale battery status.',
      },
    },
    extraction: {
      indexLabel: '02 / 06',
      primaryLightboxIndex: 2,
      zh: {
        title: '实时萃取：叠一条旧杯参考线，连秤提前停泵',
        desc: '开冲时叠上同一支豆好喝的那一杯做虚线参考，快慢一眼看出来；连上蓝牙秤后按实时流速提前停泵，并自动校准余滴。',
      },
      en: {
        title: 'Live Brew: Reference Overlay & Predictive Stop',
        desc: 'Overlay a dashed reference curve from a favorite shot on the same bean, while predictive stop-by-weight adjusts after-drip timing from real flow.',
      },
    },
    curves: {
      indexLabel: '03 / 06',
      primaryLightboxIndex: 4,
      zh: {
        title: '曲线编辑：向导起步或逐段细改，点图直接跳段',
        desc: '可以从四种常见风格开始，几步调好预浸、主萃和尾段；点一下预览曲线就跳到对应段落，也能带着当前豆请 HOYI.AI 先起草。',
      },
      en: {
        title: 'Curve Editor: Guided Styles, Tap-to-Edit & AI Drafts',
        desc: 'Start from 4 common styles or edit every stage yourself. Tap any segment on the curve preview to jump straight to its settings, or ask HOYI.AI for a starting draft.',
      },
    },
    history: {
      indexLabel: '04 / 06',
      primaryLightboxIndex: 5,
      zh: {
        title: '历史复盘：阻力走势、通道位置与无底录像联动',
        desc: '横滑曲线逐秒看实测数据，同时看粉饼阻力、导流变化、通道位置和首滴时间；录了无底视频的话，曲线和画面同步走。',
      },
      en: {
        title: 'Shot History: Resistance Trends, Channeling & Synced Video',
        desc: 'Scrub second by second to inspect raw pressure, flow, puck resistance, channeling spots, and first drip, synced directly with bottomless video when recorded.',
      },
    },
    ai: {
      indexLabel: '05 / 06',
      primaryLightboxIndex: 6,
      zh: {
        title: 'HOYI.AI：自带 Key 复盘，只给建议不控机',
        desc: '支持 DeepSeek、OpenAI / Ollama、Claude 和 Gemini，每杯独立开页对话，结合曲线、粉饼和豆子信息给建议；任何改动都要你点确认。',
      },
      en: {
        title: 'HOYI.AI: BYOK Shot Review & Editable Drafts',
        desc: 'Connect DeepSeek, OpenAI / Ollama, Claude, or Gemini with per-shot threads that read your curves, puck metrics, and beans. Advisory only, with zero hardware access.',
      },
    },
    hub: {
      indexLabel: '06 / 06',
      primaryLightboxIndex: 7,
      zh: {
        title: '豆仓与同步：余量杯数清楚，iPad / iPhone 数据拉平',
        desc: '打开就能看每支豆还剩多少克、够冲几杯；同 Wi-Fi 输 6 位配对码或用 iCloud 就能让 iPad 和 iPhone 保持一致。',
      },
      en: {
        title: 'Beans & Sync: Bag Weight at a Glance + Multi-Device Sync',
        desc: 'Check remaining grams, resting days, and estimated shots left, and keep iPad and iPhone synced over local Wi-Fi or iCloud.',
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
        desc: '双锅炉温度状态、首页随手微调水温和粉液比算重，挂在吧台边看很清楚。',
      },
      en: {
        title: 'iPad Landscape Bar Console',
        desc: 'Dual-boiler temperature stability, inline tweaks, and brew-ratio yield calculation built for countertop use.',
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
        desc: '实时数字和提前停泵进度清晰好读，底部急停按钮避开系统手势条，随时点得到。',
      },
      en: {
        title: 'iPhone Live Brew Monitor',
        desc: 'Clear live telemetry and predictive auto-stop progress with a reachable bottom stop control.',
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
        title: '豆仓卡片与多设备同步',
        desc: '查看豆子余量、养豆天数和估算杯数；通过局域网 Wi-Fi 或 iCloud 让 iPad 和 iPhone 保持同步。',
      },
      en: {
        title: 'Bean Inventory & Multi-Device Sync',
        desc: 'Track bean weight, resting days, and estimated shots while keeping iPad and iPhone synced via Wi-Fi or iCloud.',
      },
    },
  ];

  // =========================================================================
  // 2. Bilingual ZH / EN Dictionary (100% aligned with index.html data-i18n)
  // =========================================================================
  const I18N_EN = {
    _title: 'OpenHOYI for iOS & iPadOS | Native iPad & iPhone Client for HOYI',
    skip_main: 'Skip to content',
    nav_preview: 'Screenshots',
    nav_features: 'Features',
    nav_install: 'Install',
    nav_compat: 'Compatibility',
    nav_curve: 'Curve Relay ↗',
    nav_download: 'Get IPA',
    hero_badge: 'iPad Bar Console + iPhone App · GPL-2.0 Open Source · Zero Tracking',
    hero_h1_line1: 'A native iPad & iPhone app',
    hero_h1_line2: 'for HOYI espresso machines',
    hero_lede: 'Connect over Bluetooth to your HOYI machine and scale to control boiler temperatures, run custom pressure/flow profiles, and watch shots live on iPad or iPhone. Prop up an iPhone to film your naked portafilter, and the clip syncs back to line up with your curve. Bring your own API key if you want AI shot reviews. One universal IPA, GPL-2.0 open source, zero telemetry.',
    rel_spec: 'Universal iPad & iPhone IPA (Unsigned) · iOS 17+',
    rel_sha_label: 'SHA-256',
    copy_btn: 'Copy',
    rel_status_fallback: 'Latest release · Works with a free Apple ID',
    hero_cta_download: 'Download Unsigned IPA',
    hero_cta_install: 'Install Guide',
    tab_home: 'Home',
    tab_extract: 'Live Brew',
    tab_curves: 'Curves',
    tab_history: 'History',
    tab_ai: 'HOYI.AI',
    tab_hub: 'Beans & Sync',
    preview_hint: 'Tap ◐ above to switch Light / OLED Dark · Click any screen to zoom',
    zoom_hint: 'Zoom',
    cap_ipad_home: 'iPad Landscape · Dual-boiler status & quick tweaks',
    cap_iphone_home: 'iPhone Portrait · One-hand beans & brew ratios',
    cap_ipad_ext: 'Live Brew · Compare against a saved reference shot',
    cap_iphone_ext: 'Pocket Monitor · Predictive stop-by-weight',
    cap_ipad_curves: 'Guided or Pro Stages · Tap the chart to edit any step',
    cap_ipad_history: 'Shot History · Puck resistance & channeling spots',
    cap_ipad_ai: 'HOYI.AI · Dial-in feedback & editable curve drafts',
    cap_ipad_hub: 'Bean inventory & cross-device sync',
    scene_home_t: GALLERY_SCENES.home.en.title,
    scene_home_d: GALLERY_SCENES.home.en.desc,
    gallery_fullscreen: 'Fullscreen ↗',
    hl1_t: 'Local Wi-Fi & iCloud Sync',
    hl1_d: 'Sync over local Wi-Fi with a 6-digit PIN or a shared iCloud Drive folder on a free Apple ID; paid signing adds a private iCloud container.',
    hl2_t: 'Up to 20-Stage Custom Curves',
    hl2_d: 'Mix constant pressure, pressure follow, flow control, and pump-off bloom triggered by weight, time, or water, and share via browser links.',
    hl3_t: 'Synced Bottomless Video',
    hl3_d: 'Use a spare iPhone as a wireless camera; clips transfer back to iPad, align to the shot curve, and jump straight to 0.5× slow motion on any moment AI flags.',
    hl4_t: 'Preheat Alerts, Audio Cues & Cup Wake',
    hl4_d: 'Estimates cold-start warmup time, plays subtle brew cues so you can watch the stream, dims to pure black when idle, and wakes when you set a cup on the scale.',
    feat_title: 'Practical tools for the espresso bar',
    feat_lede: 'No popups, no subscriptions, and no feature bloat. From boiler control, custom profiles, and naked-portafilter filming to BYOK reviews and multi-device sync, everything here exists for real shots at the counter.',
    fv14_tag: 'Bottomless Video · Auto-Align · Slow-Mo Review',
    fv14_title: 'Film your naked portafilter on an iPhone and review it synced to the curve',
    fv14_desc: 'Run the brew on iPad and prop a second iPhone in front of the portafilter in Camera Companion mode. Silent recording starts and stops with the shot, captures the post-stop drip tail, and transfers back automatically to line up with your pressure and flow graph.',
    fv14_g1_t: 'Tap the stream once to remember your camera angle',
    fv14_g1: 'If chrome reflections or a wide angle throw off automatic alignment, tap the stream once in Align Studio and the app remembers that spot for your mount, falling back cleanly if the tripod moves.',
    fv14_g2_t: 'Clickable AI timestamps right on the video timeline',
    fv14_g2: 'Moments mentioned in an AI review appear as pins along the scrubber, showing a short bottom caption as you pass them and jumping straight into 0.5× slow motion when tapped.',
    fv14_g3_t: 'Check 0.5× clips and 3×3 sheets without leaving chat',
    fv14_g3: 'Tap any moment inside HOYI.AI to loop ±2 seconds at 0.5× speed in place, or open the attached 3×3 contact sheet and photos full-screen with pinch-to-zoom.',
    fv14_g4_t: 'Multiple camera sources, zero impact on Bluetooth control',
    fv14_g4: 'Works with built-in cameras, iPadOS 17+ USB-C UVC cameras, wireless iPhone companions, and DIY LAN cameras. Capture holds zero machine-write handles, so camera or Wi-Fi drops never delay brewing or emergency stop.',
    f0_tag: 'Lever Clone · Blind Cupping · Consistency',
    f0_title: 'Turn great manual lever shots into auto profiles, or run blind A/B/C tests',
    f0_desc: 'When you pull a standout shot on the physical left lever, you do not have to rebuild it by hand. Clone any recorded shot into a runnable multi-stage curve at three detail levels, or hide recipe labels in Blind Cupping until you have tasted and scored every cup.',
    f0_g1_t: 'Clone manual lever shots into multi-stage curves',
    f0_g1: 'Preview 3–4, 5–8, or up to 16 stages overlaid on your real shot. Low-flow pauses become pump-off bloom steps, and one tap opens the draft in the curve editor.',
    f0_g2_t: '2–3 cup single-variable blind tasting',
    f0_g2: 'Test grind size, temperature, curve, or brew ratio with shuffled labels. Real settings stay hidden until reveal, snapshots stay saved past 30-day history pruning, and conclusions can append back to your bean notes.',
    f0_g3_t: 'Pressure-flow phase plot synced with shot video',
    f0_g3: 'Flip any shot chart between Timeline and Pressure-Flow phase view (including A/B overlays in Dual-Shot Comparison) while staying linked to the bottomless video playhead.',
    f0_g4_t: 'Consistency score against your own best shots',
    f0_g4: 'Compares each shot to your pinned Ghost reference first or a recent 5-shot median, honestly saying Baseline Pending when data is thin, and points out drift in preinfusion, peak pressure, resistance, or finish.',
    f1_tag: 'Multi-Device Sync · Wi-Fi & iCloud',
    f1_title: 'Keep iPad and iPhone in sync, whether you self-sign free or paid',
    f1_desc: 'Free Apple ID installs sync directly over home Wi-Fi with a 6-digit PIN or through a shared iCloud Drive folder. If you sign with a paid Apple Developer account, a hidden private iCloud container also syncs bean lots, freeze-paused resting timers, and compatible bean trackers.',
    f1_g1_t: '6-digit PIN Wi-Fi sync',
    f1_g1: 'Transfers only changed records across beans, curves, shot logs, wallpapers, and AI reports without needing the iOS folder picker.',
    f1_g2_t: 'Per-shot AI chats and image previews sync too',
    f1_g2: 'Global chats, per-shot threads, compressed image previews, and saved Markdown reports carry over so your second device can read, zoom, and export posters even without an API key configured.',
    f1_g3_t: 'Accurate bean stock and freeze-paused aging',
    f1_g3: 'Deduplicates brews across devices so bag weight stays accurate, pauses degassing days while beans are frozen, and shows read-only roast color and profile summaries.',
    f1_g4_t: 'Pauses mid-shot, keeps secrets local',
    f1_g4: 'Sync pauses during active shots. Machine passwords, raw MP4 videos, and mock data never leave the device; paid builds offer an opt-in shared Keychain toggle for AI keys (off by default).',
    f2_tag: 'Countertop · Preheat & Auto-Stop',
    f2_title: 'Preheat countdown, dark standby, and cup-drop wake',
    f2_desc: 'Learns how fast your boiler warms up from cold and estimates the minutes left, with an optional grouphead soak timer. You get one chime or lock-screen notification when ready, and quiet everyday 1°C tweaks.',
    f2_s1: 'OLED dim standby & cup wake: dims to a pure-black dot matrix with subtle anti-burn-in shift and restores brightness on exit. Tap to brighten, or set a cup on the scale to jump straight to brew prep.',
    f2_s2: 'Predictive auto-stop & settled weight: stops early based on live cup flow, waits quietly for after-drip to record true final yield, and halts right away if the scale disconnects.',
    f2_s3: 'Single-shot tweaks & bean menu: override temperature or target yield on Home without modifying saved profiles, and check history-weighted reference grind settings in the top Bean Menu.',
    f3_tag: 'Custom Curves · Wizard & Sharing',
    f3_title: 'Up to 20-stage profiles, with a plain-language wizard or full control',
    f3_desc: 'Combine constant pressure, pressure follow, flow control, and pump-off bloom across up to 20 steps triggered by weight, time, or water. Start from 4 built-in templates or the guided style wizard whenever you do not want to build from scratch.',
    f3_l1_t: 'Tap the curve preview to jump straight to a stage',
    f3_l1_d: 'Factory, classic, and 1–20 stage curves use one smooth preview. Tap any segment to jump to its controls, and pull-to-dismiss stays locked so landscape scrolling never loses edits.',
    f3_l2_t: 'Have AI draft a starting curve for your active bean',
    f3_l2_d: 'Ask AI to draft a profile from inside the editor using your current bean, or send a half-finished profile for a sanity check.',
    f3_l3_t: 'Share profiles with a link or QR poster',
    f3_l3_d: 'Export a QR card or Share v3 link that friends can preview locally in any browser with no server upload, then open directly in the app.',
    f4_tag: 'Audio Cues · Reference Curve · Puck Check',
    f4_title: 'Keep your eyes on the stream while audio cues track the shot',
    f4_desc: 'Turn on subtle audio cues in the brew bar for first drip, stage cuts, the final 3/2/1 g countdown, and channeling spikes. Sounds mix cleanly with background music and stay silent on pour-over, while a dashed reference curve shows whether this shot is running fast or slow.',
    f4_toggle_on: 'Smoothing ON · Compare Raw',
    f4_toggle_off: 'Raw Readings · Enable Smoothing',
    f4_note: 'Smoothing affects display only. Raw samples, auto-stop, and bean tracking stay untouched, and cup weight is never fabricated without a scale.',
    f5_tag: 'HOYI.AI · BYOK · Never Touches Hardware',
    f5_title: 'Bring your own API key, keep per-shot threads, and read reports in place',
    f5_desc: 'Connect your own DeepSeek, OpenAI (including local Ollama on your home Wi-Fi), Claude, or Gemini key. Each shot keeps its own chat thread, and saved reports open right inside Shot History as selectable Markdown text and tables, with one tap to keep chatting or export a 1080px poster with 4 bottomless keyframes. Close the sheet anytime to let long replies finish in the background. Every suggested edit asks for confirmation first, and AI has zero machine-control access.',
    f5_p1: 'Direct official endpoints, optional web search, and an explicit prompt before cloud OCR',
    f5_p2: 'Supports current reasoning models and free local Ollama servers on your LAN',
    f5_p3: 'Clean streaming replies with readable tables and dial-in notes',
    f5_p4: 'Keys stay in Apple Keychain and headers only, with adjustable thinking depth',
    f6_tag: 'Community · Machine Care',
    f6_title: 'Upload to Visualizer, import other machines\' profiles, and log descaling',
    f6_desc: 'Export shots or upload straight to Visualizer.coffee, and convert profiles from Decent, GaggiMate, or Meticulous with clear notes on any differences before saving. Descale and backflush guides verify steam is off and the boiler is at or below 60°C first.',
    f6_g1_t: 'Direct Visualizer.coffee upload',
    f6_g1: 'Export standard shot files or upload with your account. Offline mock mode never touches the network.',
    f6_g2_t: 'Import curves from other machines',
    f6_g2: 'Converts Decent, GaggiMate, and Meticulous curves and shows approximation notes before you save.',
    f6_g3_t: 'Safety-checked descale & backflush log',
    f6_g3: 'Confirms steam is off and boiler temperature is ≤60°C before guiding each step, and tracks intervals.',
    f6_g4_t: 'Quick tasting notes & low-bean reminders',
    f6_g4: 'Rate a shot right as it finishes, get a warm-gold heads-up when a bag has under one dose left, and skip deduction on quick flushes.',
    f7_tag: 'Hardware Safety · 12 Scales · Local Tools',
    f7_title: 'Strict firmware gating, 12 Bluetooth scales, and Android backup compatibility',
    f7_desc: 'Control is only enabled on verified HOYI 1.1.3–1.1.6 firmware; all other versions stay read-only. Blocking machine alarms halt commands immediately, and pulling the physical left brew lever switches to read-only observation. Also includes local Wi-Fi BeanShelf sync, Open MCP, a large-type standby screen, and Siri Shortcuts.',
    f7_inc_title: '✓ ZIP Backup Compatible with Android OpenHOYI',
    f7_chip_curves: 'Custom Curves',
    f7_chip_seq: 'Pour Sequences',
    f7_chip_beans: 'Beans & Default',
    f7_chip_hist: 'Shot History',
    f7_chip_chart: 'Display Prefs',
    f7_exc_title: '✕ Private Data Excluded from Backups',
    f7_ex_ble: 'Bluetooth Pairing & Machine Password',
    f7_ex_keys: 'AI & Sync Keys',
    f7_ex_mock: 'Offline Demo Data',
    f8_tag: 'How It\'s Built',
    f8_title: 'Zero tracking, 1 signing slot, and focused scope',
    f8_c1: 'Zero tracking or ads: no analytics, crash-reporting, or ad SDKs. Your brew logs stay strictly on your own devices and personal iCloud.',
    f8_c2: 'One universal IPA: iPad and iPhone share a single free Apple ID signing slot with no extra extensions eating your quota.',
    f8_c3: 'Built for long bar sessions: every release passes arm64 stack-depth checks, and the emergency stop stays reachable at the bottom.',
    f8_c4: 'GPL-2.0 open source: skips clutter like thermal receipt printers to stay lean while keeping ZIP backups compatible with Android OpenHOYI.',
    inst_title: 'Free Apple ID Install & 7-Day Renewal',
    inst_lede: 'No paid Apple Developer account and no jailbreak needed. One unsigned IPA works on both iPad and iPhone and uses only 1 free slot.',
    tool_sidestore: 'SideStore (Recommended)',
    tool_xcode: 'Xcode Source Build',
    ss_1_t: 'Download the Unsigned IPA & Check SHA-256',
    ss_1_d: 'Download OpenHOYI-v0.15.1-unsigned.ipa from GitHub Releases into the iOS Files app and check its SHA-256.',
    ss_2_t: 'Tap "+" in SideStore to Install',
    ss_2_d: 'Open SideStore (with its local loopback VPN enabled) and pick the IPA. It uses only 1 free slot and installs in seconds.',
    ss_3_t: 'Trust Your Certificate & Enable Developer Mode',
    ss_3_d: 'Go to Settings → General → VPN & Device Management to trust your Apple ID certificate and ensure iOS Developer Mode is ON.',
    as_1_t: 'Run AltServer on Your Computer (Same Wi-Fi)',
    as_1_d: 'Start AltServer on macOS or Windows and keep your iPad/iPhone on the same Wi-Fi network (or connected via USB).',
    as_2_t: 'Import the IPA into AltStore',
    as_2_d: 'Share the file to AltStore or tap "+" in My Apps to sign and install OpenHOYI-v0.15.1-unsigned.ipa.',
    as_3_t: 'Refresh Every 7 Days Without Losing Data',
    as_3_d: 'Tap Refresh over Wi-Fi before the 7-day certificate expires. No uninstall needed.',
    sl_1_t: 'Connect via USB & Drop the IPA',
    sl_1_d: 'Open Sideloadly on macOS or Windows, connect your iPad/iPhone, and drag in OpenHOYI-v0.15.1-unsigned.ipa.',
    sl_2_t: 'Sign with Your Personal Apple ID',
    sl_2_d: 'Keep standard install mode with no extra injections and click Start.',
    sl_3_t: 'Always Renew In-Place (Never Uninstall First)',
    sl_3_d: 'Enable Wi-Fi refresh or re-sign over the existing app with the same Apple ID to keep all data intact.',
    xc_1_t: 'Set Up Local Personal Signing',
    xc_1_d: 'Clone the repository, copy Config/LocalSigning.xcconfig.example to Config/LocalSigning.xcconfig, and enter your signing details.',
    xc_2_t: 'Generate & Run on Your Device',
    xc_2_d: 'Run xcodegen generate in the repo folder, open OpenHOYI.xcodeproj, and run HoyiApp.',
    xc_3_t: 'Try Every Screen Offline First',
    xc_3_d: 'Switch to the OpenHOYI-Mock scheme or enable offline demo mode inside the app. Demo data stays completely separate.',
    renew_title: '7-Day Renewal Tips',
    renew_1: 'Never uninstall an expired app: deleting it wipes local storage. Re-sign in place with the same Apple ID and everything returns.',
    renew_2: 'Keep your data outside the app: turn on Wi-Fi or iCloud Drive sync, or export backup ZIPs to Files so re-installs stay simple.',
    renew_3: 'Try offline before pairing: explore curves, beans, and AI review in built-in mock mode without touching real machine data.',
    compat_title: 'Hardware Support & Honest Test Status',
    compat_lede: 'Unit tests and simulators are useful, but they are not a substitute for brewing on a real machine. Here is what has been verified in software and what still needs physical hardware runs.',
    bnd_ok_t: '✓ Verified in Unit Tests & Dual Simulators (v0.15.1)',
    bnd_ok_1: '821 unit tests and 17 browser curve-decoder tests pass, covering resilient long-chat context compaction and internal-field redaction, video auto-alignment and tap-to-pin stream memory, weight-only scale outflow derivation, review moment extraction, synced per-shot AI sessions and image previews, 4-up poster keyframes, 1–20 stage curves, 12 scales, LAN sync, and Open MCP.',
    bnd_ok_2: 'Targeted HOYI.AI Workbench UI tests pass on both iPad Pro 11" and iPhone 18 Pro Max simulators (preserving the v0.15.0 3-suite 10/10 baseline across Align Studio, per-shot AI scope banners on compact iPhone landscape screens, and in-place History report reading).',
    bnd_ok_3: 'Passed strict OpenSpec validation (Active 37/37, Archived 37/37), full repository privacy checks (0 findings), and the Release arm64 stack-depth check (159,490 symbols, 0 bailouts, max depth 10,903 < 12,000). Default builds include zero paid entitlements so free Apple IDs sign cleanly.',
    bnd_ok_4: 'For the full test breakdown and audit log, expand the developer section at the bottom of the GitHub README.',
    bnd_wait_t: '! Still Needs Real Hardware & Live Network Verification',
    bnd_wait_1: 'Physical HOYI machines (1.1.3–1.1.6) & Bluetooth scales: real-time pressure/flow tracking during multi-stage and lever-cloned hot-switching, cold-start warmup accuracy, mid-shot scale-disconnect stops, cup-drop wake vs grinder vibration, drip-lag learning, and descale checks.',
    bnd_wait_2: 'Real camera capture, live AI APIs & physical sync: tap-to-pin narrow-stream alignment on real iPhone/Companion footage, live multi-provider API latency, Photos write prompts for 4-up keyframe posters, physical iPad-to-iPhone sync of per-shot chats and image previews, plus paid-signed private iCloud, shared AI Keychain, and Silent-Mode audio previews.',
    bnd_wait_3: 'Safety reminder: espresso machines run hot and under high pressure. Never brew unattended; stay beside the machine on your first runs, verify live readings update, and keep the physical stop switch within reach.',
    scale_summary: 'View All 12 Supported Bluetooth Scales (5 Brands)',
    th_brand: 'Brand & Models',
    th_cap: 'Supported Features',
    sc_bookoo: 'Live weight, scale flow rate, battery, auto tare & stop-by-weight',
    sc_felicita: 'Gram weight, battery estimate, tare & stop-by-weight (older read-only models use app tare)',
    sc_timemore: 'Weight, flow rate, battery, tare & stop-by-weight (older models use app software tare)',
    sc_acaia: 'Gram weight, battery, manual or auto tare & stop-by-weight',
    sc_difluid: 'Gram weight, battery, tare & stop-by-weight (recent official scale firmware recommended)',
    cb_title: 'Share v3 Curve Relay (Opens Straight in the App)',
    cb_desc: 'Supports 1–20 stage curves and stays compatible with Android OpenHOYI links. Preview curves and pour-over steps locally in your browser with no server upload, then tap once to import into the app.',
    cb_demo: 'Preview Sample Curve ↗',
    cb_tool: 'Open Link Decoder',
    footer_ack: 'Independent personal open-source client under GPL-2.0. Not affiliated with or endorsed by HOYI, provided AS-IS with zero tracking. Thanks to upstream Android project boolean93/openhoyi (GPL-2.0) and its community for pioneering protocol work.',
    footer_curve: 'Curve Relay',
    footer_upstream: 'Upstream Android ↗',
  };

  const DEFAULT_REL_SPEC_ZH = 'iPad / iPhone 通用安装包（未签名 IPA）· iOS 17+';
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
          el.innerHTML = 'Independent personal open-source client under <a href="https://github.com/Venom93Pu/openhoyi-iOS/blob/main/LICENSE" rel="noopener">GPL-2.0</a>. Not affiliated with or endorsed by HOYI, provided AS-IS with zero tracking. Thanks to upstream Android project <a href="https://github.com/boolean93/openhoyi" rel="noopener">boolean93/openhoyi</a> (GPL-2.0) and its community for pioneering protocol work.';
        } else if (key === 'bnd_ok_4') {
          el.innerHTML = 'For the full test breakdown and audit log, expand the developer section at the bottom of the <a href="https://github.com/Venom93Pu/openhoyi-iOS#readme" rel="noopener">GitHub README</a>.';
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
  // 8. GitHub Releases API Live Hydration (Graceful Fallback to v0.15.1)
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
          dlBtn.href = ipa ? ipa.browser_download_url : (rel.html_url || 'https://github.com/Venom93Pu/openhoyi-iOS/releases/tag/v0.15.1');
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
        // Repo may be private or network offline — static v0.15.1 fallback remains active and valid.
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
