(() => {
  'use strict';

  // =========================================================================
  // 1. 5x7 Dot-Matrix Industrial Renderer (matches OpenHOYI Studio LED dials)
  // =========================================================================
  const GLYPHS_5X7 = {
    '0': ['01110', '10001', '10011', '10101', '11001', '10001', '01110'],
    '1': ['00100', '01100', '00100', '00100', '00100', '00100', '01110'],
    '2': ['01110', '10001', '00001', '00110', '01000', '10000', '11111'],
    '3': ['11110', '00001', '00001', '01110', '00001', '00001', '11110'],
    '4': ['00010', '00110', '01010', '10010', '11111', '00010', '00010'],
    '5': ['11111', '10000', '11110', '00001', '00001', '10001', '01110'],
    '6': ['01110', '10000', '11110', '10001', '10001', '10001', '01110'],
    '7': ['11111', '00001', '00010', '00100', '01000', '01000', '01000'],
    '8': ['01110', '10001', '10001', '01110', '10001', '10001', '01110'],
    '9': ['01110', '10001', '10001', '01111', '00001', '00010', '01100'],
    '.': ['000', '000', '000', '000', '000', '010', '010'],
    '<': ['00010', '00100', '01000', '10000', '01000', '00100', '00010'],
  };

  function renderDotMatrices() {
    const NS = 'http://www.w3.org/2000/svg';
    document.querySelectorAll('.dot-host').forEach((host) => {
      const text = host.dataset.dotText || '';
      const color = host.dataset.dotColor || 'var(--ink)';
      const heightPx = Number(host.dataset.dotSize) || 34;
      const pitch = 5;
      const radius = 1.85;
      const gapCols = 1;
      const glyphs = Array.from(text).map((ch) => GLYPHS_5X7[ch] || GLYPHS_5X7['0']);
      let totalCols = 0;
      glyphs.forEach((g, idx) => {
        totalCols += g[0].length + (idx < glyphs.length - 1 ? gapCols : 0);
      });
      const vbW = Math.max(1, totalCols * pitch);
      const vbH = 7 * pitch;

      const svg = document.createElementNS(NS, 'svg');
      svg.setAttribute('viewBox', `0 0 ${vbW} ${vbH}`);
      svg.setAttribute('height', String(heightPx));
      svg.setAttribute('class', 'dot-matrix-svg');
      svg.setAttribute('aria-hidden', 'true');

      let colOffset = 0;
      glyphs.forEach((rows) => {
        const cols = rows[0].length;
        for (let r = 0; r < 7; r++) {
          for (let c = 0; c < cols; c++) {
            const on = rows[r][c] === '1';
            const dot = document.createElementNS(NS, 'circle');
            dot.setAttribute('cx', String((colOffset + c) * pitch + pitch / 2));
            dot.setAttribute('cy', String(r * pitch + pitch / 2));
            dot.setAttribute('r', String(radius));
            dot.setAttribute('fill', on ? color : 'var(--dot-off)');
            svg.appendChild(dot);
          }
        }
        colOffset += cols + gapCols;
      });
      host.textContent = '';
      host.appendChild(svg);
    });
  }

  // =========================================================================
  // 2. Studio Light / OLED Dark Theme Toggle
  // =========================================================================
  const root = document.documentElement;
  const themeMeta = document.getElementById('meta-theme-color');
  const themeToggle = document.getElementById('theme-toggle');

  function applyTheme(mode, persist) {
    const dark = mode === 'dark';
    root.setAttribute('data-theme', dark ? 'dark' : 'light');
    if (themeMeta) themeMeta.setAttribute('content', dark ? '#000000' : '#F2F2EF');
    if (themeToggle) themeToggle.setAttribute('aria-pressed', String(dark));
    if (persist) {
      try { localStorage.setItem('openhoyi_site_theme', dark ? 'dark' : 'light'); } catch (_) {}
    }
  }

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

  if (themeToggle) {
    themeToggle.addEventListener('click', () => {
      const next = root.getAttribute('data-theme') === 'dark' ? 'light' : 'dark';
      applyTheme(next, true);
    });
  }

  // =========================================================================
  // 3. Bilingual ZH / EN Switcher (Zero External Dependencies)
  // =========================================================================
  const I18N_EN = {
    _title: 'OpenHOYI for iOS & iPadOS — Native SwiftUI Coffee Console',
    skip_main: 'Skip to content',
    nav_preview: 'Preview',
    nav_features: 'Features',
    nav_install: 'Self-Sign Guide',
    nav_compat: 'Compatibility',
    nav_curve: 'Curve Relay ↗',
    nav_download: 'Get IPA',
    hero_badge: 'Pure Swift 6 / SwiftUI · iPad Landscape Console + iPhone 18 Pro Max Universal Single-Target',
    hero_h1_line1: 'HOYI precision engineering,',
    hero_h1_line2: 'crafted natively for iPad & iPhone',
    hero_lede: 'An independent personal pure Swift / SwiftUI client. Built with OpenHOYI Studio porcelain & OLED dark aesthetics, byte-accurate HOYI BLE protocol & 12 Bluetooth scale adapters, uncompromised hardware safety gates, 6+1 smooth curves, 23-group Android-compatible backup, 4-protocol native HOYI.AI advisor, plus LAN BeanShelf sync & 26-tool Open MCP server. Zero telemetry.',
    rel_spec: 'Universal arm64 Unsigned IPA · iOS/iPadOS 17.0+',
    rel_sha_label: 'SHA-256',
    copy_btn: 'Copy',
    rel_status_fallback: 'Milestone M1–M6 · 92,285-symbol stack audit 0 bailouts',
    hero_cta_download: 'Download Unsigned IPA',
    hero_cta_install: 'Self-Sign Guide',
    tab_home: 'Studio Console',
    tab_extract: 'Live 6+1 Curves',
    tab_ai: 'HOYI.AI 4-Protocol',
    preview_hint: 'Click ◐ in the top bar to switch Studio Light / OLED Dark live',
    mock_home_title: 'Studio Bar Console',
    mock_preheat: 'Preheat 0pt Pill · 93.0°C',
    mock_brew_boiler: 'BREW BOILER',
    mock_inline_readback: 'In-place readback · Coalesced ±1°C queue',
    mock_steam_boiler: 'STEAM BOILER',
    mock_steam_note: '0x80 isolated · Never fabricates stale temp',
    slot_a: 'Light Roast 4-Stage Flow',
    slot_b: 'Kasuya 10-Pour Preset',
    slot_c: 'Classic 9 bar Espresso',
    slot_d: '6 bar Flat Floral',
    mock_default_bean: 'Default Bean: Ethiopia Bensa G1 · 232g',
    mock_ext_title: '6+1 Live Extraction · Left-Lever Observe',
    kpi_p: 'Pressure bar',
    kpi_f: 'Cup / Water Flow',
    kpi_t: 'Brew Temp °C',
    kpi_w: 'Yield / Lever',
    mock_shared_axis: 'Shared Right Flow Axis 0–5',
    mock_observe_left: 'Pure Left-Lever Manual (observeOnly) · BLE E-Stop Honestly Hidden',
    mock_ai_guard: 'Zero Control · Zero Direct Write · Keychain Isolated',
    mock_ai_q: 'Flow spiked late in this shot with slight astringency — draft a gentler decline?',
    mock_ai_a: 'Puck erosion spotted after 18s. Extending pre-infusion +1s and tapering 1.8 → 1.3 mL/s. Draft proposal ready without modifying your curve library.',
    mock_prop_name: 'Light Floral · Gentle Taper v2',
    mock_prop_btn: 'Review & Save in Native Editor →',
    phone_title: 'Beans · 3-Layer Bento',
    phone_bean_name: 'Esmeralda Red Geisha',
    phone_last_cup: '<1 Cup Left',
    phone_rem: 'Remaining (g)',
    phone_cups: 'Est. Cups',
    phone_roast: 'Roast Profile',
    phone_roast_v: 'Light · Agtron 76',
    phone_origin: 'Origin & Terroir',
    phone_origin_v: 'Panama · Washed',
    phone_backup: '2-Way Backup',
    phone_backup_v: '23-Group ZIP Sync',
    phone_rinse: 'Rinse Guard',
    phone_rinse_v: 'Skip Flush Deduct',
    phone_peak: 'D+12 · Peak Flavor',
    rail_home: 'Home',
    rail_curves: 'Curves',
    rail_extract: 'Brew',
    rail_beans: 'Beans',
    tool_sidestore: 'SideStore (Recommended)',
    tool_xcode: 'Xcode Source Build',
    stage_caption: 'Interactive Studio design-token preview synced directly from HoyiThemeTokens locked colors & 5×7 dot matrix (illustrative, not physical hardware capture).',
    hl1_t: 'Uncompromised Safety Gates',
    hl1_d: '0xBFFF alarm mask, F_FULLFSYNC recovery barrier, zero blind retries on unknown writes.',
    hl2_t: 'Shared Flow Axis + 1€ Filter',
    hl2_d: 'WATER_FLOW & FLOW share right axis; monochrome left lever; raw telemetry untouched.',
    hl3_t: 'Android Bidirectional Backup',
    hl3_d: 'Includes persistent default bean & 3-layer Bento archive; local BLE & AI keys strictly excluded.',
    hl4_t: 'Native HOYI.AI Advisor',
    hl4_d: 'DeepSeek / OpenAI / Claude / Gemini + zero-cost offline PDFKit/Vision, zero machine control.',
    feat_title: 'Built for daily bar reliability and native craft',
    feat_lede: 'Engineered around strict BLE protocol invariants, honest verification boundaries, and clear separation of shipped vs. evolving capabilities.',
    f1_tag: 'BLE & Hardware Safety · M1–M5a / M6a',
    f1_title: 'Byte-Accurate HOYI Protocol + BLE Resync + Local MetricKit',
    f1_desc: 'Strictly isolates 0x40/0x80 live telemetry from 0x83 setting frames with high-frequency event dispatch and ±1°C coalescing. M6a ports upstream PR #381 frame boundary resync & mid-extraction uplink preservation plus live-sandbox-only Apple MetricKit local diagnostics.',
    f1_g1: 'Control enabled exclusively on 1.1.3–1.1.6; all other firmware locked UNSUPPORTED read-only',
    f1_g2: 'All alarms except C16 hard-block extraction start to prevent blind commands',
    f1_g3: 'Persists marker via F_FULLFSYNC before record; GATT callback ≠ hardware execution',
    f1_g4: 'Covers BOOKOO, Felicita, TIMEMORE, Acaia, and DiFluid specified protocols',
    f2_tag: 'Curves, Scrub & Net Yield · M5a / M5f / M6b',
    f2_title: '6+1 Smooth Curves, Single-Shot Raw Scrub, 1€ Filter & Net Yield',
    f2_desc: 'Factory and custom curves share one Fritsch–Carlson monotone cubic spline pipeline. Adds shared right-axis WATER_FLOW/FLOW, monochrome left lever, display-only BeverageWeightEstimator segments, and M6b zero-interpolation historical scrub probe with discrete haptics.',
    f2_toggle_on: '1€ Smooth ON · Compare Raw',
    f2_toggle_off: 'Raw Telemetry · Enable 1€ Filter',
    f2_note: 'Pure display layer: never mutates raw samples, TSV/CSV, 12-col AI projection, stop-by-weight, or bean deduction.',
    f3_tag: 'Beans, History Filters & Backup · M5a / M5g / M6b',
    f3_title: '3-Layer Bento Beans, History Search/Filters & 23-Group Backup',
    f3_desc: '3-layer Bento detail card with dual 5×7 dot-matrix remaining grams & cup counter (warm gold <1 cup highlight) and low-pressure rinse guard. M5g reconciles authoritative shot metadata, and M6b adds history search, multi-dimensional filters, and a Studio summary bar.',
    f3_inc_title: '✓ Included in 23-Group Cross-Platform ZIP',
    f3_exc_title: '✕ Strictly Excluded from Backup',
    f4_tag: 'HOYI.AI Advisor · M5b / M5e–M5g',
    f4_title: '4-Protocol Native HOYI.AI Advisor (Zero Control · Zero Write)',
    f4_desc: 'Pure Swift 6 native wire adapters (including stateless OpenAI /v1/responses routing) with strict SSRF & no-redirect firewall. Ships 15/16 strictly read-only & anti-ABA draft proposal tools, cross-tool single-shot review, rich inline Markdown tables, 200k lossless compaction, EXIF-stripped images, and dual-track document extraction.',
    f4_p1: '4 hardcoded HTTPS endpoints · web_search · pre-network .inFlight OCR barrier',
    f4_p2: 'Opt-in LAN HTTP / local Ollama support (omits Authorization header when key is empty)',
    f4_p3: 'Native Messages SSE streaming with strict message_stop termination check',
    f4_p4: 'Header-only x-goog-api-key (never in URL) · thoughtSignature roundtrip',
    f5_tag: 'Ecosystem & Bar UX · M5c / M6b Shipped',
    f5_title: 'BeanShelf Sync, 26-Tool Open MCP, In-Process AppIntents & Bar Board',
    f5_desc: 'Foreground-only Network.framework LAN server (9-endpoint BeanShelf sync + 26-tool Open MCP with 12-gate sleep & 8-slot SSE Hub). M6b adds single-target in-process AppIntents (Siri / Shortcuts / Action Button), Studio Bar Standby Dashboard (auto-dismissing on any safety risk), and a global haptics toggle.',
    f6_tag: 'Engineering Red Lines & Scope',
    f6_title: 'Zero Telemetry · No Printer · 1 MB Stack Guard',
    f6_c1: 'Zero Third-Party Telemetry: No RUM, TDEM, analytics, or crash SDKs — data stays strictly local.',
    f6_c2: 'No Direction-4 Thermal Printer: Deliberately omitted to keep the iOS/iPadOS client lean and focused.',
    f6_c3: 'Single-Target Universal Self-Sign: iPad + iPhone share 1 free Apple ID App ID quota.',
    f6_c4: '92,285-Symbol Stack Depth Gate: 0 bailouts / max 7,881 (<12,000) protecting iOS 1 MB real-device stack.',
    inst_title: 'Personal Apple ID Self-Signing & 7-Day Renewal Guide',
    inst_lede: 'OpenHOYI ships as an unsigned Universal arm64 IPA. Its single-target architecture consumes only 1 free Apple ID App ID (no paid developer account or extension quotas needed).',
    ss_1_t: 'Download Unsigned IPA & Verify SHA-256',
    ss_1_d: 'Download OpenHOYI-M6-unsigned.ipa from GitHub Releases into the iOS Files app and verify against SHA256SUMS.txt.',
    ss_2_t: 'Sign & Install via SideStore (+)',
    ss_2_d: 'Open SideStore (with local WireGuard / StosVPN loopback active) and import the IPA. Only 1 App ID is consumed.',
    ss_3_t: 'Trust Certificate & Enable Developer Mode',
    ss_3_d: 'Go to Settings → General → VPN & Device Management to trust your personal Apple ID certificate and confirm iOS 17+ Developer Mode is ON.',
    as_1_t: 'Run AltServer on macOS/Windows (Same Wi-Fi)',
    as_1_d: 'Start AltServer on your computer and keep your iPad/iPhone on the same LAN or connected over USB.',
    as_2_t: 'Import IPA into AltStore',
    as_2_d: 'Use Share → Open in AltStore or tap "+" inside My Apps to sign and install OpenHOYI-M6-unsigned.ipa.',
    as_3_t: 'Refresh Every 7 Days Over Wi-Fi',
    as_3_d: 'Tap Refresh before expiration to renew in place with zero data loss.',
    sl_1_t: 'Connect Device via USB & Drag IPA',
    sl_1_d: 'Launch Sideloadly on macOS/Windows, plug in your iPad/iPhone, and drop OpenHOYI-M6-unsigned.ipa.',
    sl_2_t: 'Sign with Personal Apple ID',
    sl_2_d: 'Keep standard Normal Install mode and click Start to sign and deploy.',
    sl_3_t: 'Renew In-Place — Never Uninstall First',
    sl_3_d: 'Always re-sign over the existing install with the same Apple ID & Bundle ID.',
    xc_1_t: 'Create Local Signing Config (Git-Ignored)',
    xc_1_d: 'Copy Config/LocalSigning.xcconfig.example to Config/LocalSigning.xcconfig and set your personal DEVELOPMENT_TEAM & PRODUCT_BUNDLE_IDENTIFIER.',
    xc_2_t: 'Generate Project & Run on Device',
    xc_2_d: 'Run xcodegen generate at the repo root, open OpenHOYI.xcodeproj, and run HoyiApp (or OpenHOYI-Mock sandbox) on your device.',
    xc_3_t: 'Run Stack & Safety Gates Before Packaging',
    xc_3_d: 'Use the built-in scripts to verify arm64 Release symbol stack depth (<12,000) and public-safety audit.',
    renew_title: '7-Day Renewal & Anti-Data-Loss Rules',
    renew_1: 'Never uninstall an expired app: uninstalling wipes the container. Re-signing in place with the same Apple ID + Bundle ID restores access cleanly.',
    renew_2: 'Out-of-sandbox 5-slot rolling backups: export 23-group ZIP backups to the Files app (iCloud Drive or On My iPad) and keep 5 rolling snapshots outside the app container.',
    renew_3: 'Physically isolated Mock sandbox: explore every screen and 4-protocol AI advisor safely in mock-sandbox/ with zero BLE traffic and zero mutation of live/.',
    compat_title: 'Honest Verification Boundaries & Scale Compatibility',
    compat_lede: 'Mocks and unit tests never substitute for real-machine hardware acceptance. Below is the exact boundary of what is verified vs. pending physical hardware.',
    bnd_ok_t: '✓ Verified via Unit Tests / Mock / Simulators (M1–M6)',
    bnd_ok_1: 'All 495 Swift unit tests (protocol codecs, safety FSM, 12 scale adapters, 23-group backup roundtrip, M5d–M5g history cleanup & reconciliation, OpenAI Responses API, M5f net beverage weight + AI cross-tool review, NWListener loopback E2E for BeanShelf & Open MCP, M6a #381 BLE resync + local MetricKit, and M6b scrub/filters/standby/AppIntents).',
    bnd_ok_2: 'Isolated Mock sandbox + 9 sharded dual-device XCUITest classes on iPad 11" landscape & iPhone 18 Pro Max portrait/landscape (v0.6.0-m6 4-suite targeted run incl. M6bExperienceUITests 4/4 PASS on both devices).',
    bnd_ok_3: 'Release arm64 full-symbol stack depth audit: 92,285 symbols, 0 bailouts, max 7,881 (<12,000 limit, incl. in-process Metadata.appintents).',
    bnd_ok_4: 'OpenSpec strict validation 14/14 passed (14/14 archived, 0 errors/warnings), public safety audit 0 findings & GitHub Actions CI green.',
    bnd_wait_t: '! Pending Physical Hardware, OS Delivery & Live API Key Acceptance',
    bnd_wait_1: 'Physical HOYI machine (FW 1.1.3–1.1.6) & Bluetooth scale BLE control, stop-by-weight, passive left-lever (0x80), M6a mid-extraction BLE reconnect resync & late 0x83 recovery, short-rinse filtering, and M5f live segmented beverage weight recording.',
    bnd_wait_2: 'Physical iOS MetricKit crash/exit delivery, Siri / Shortcuts / Action Button AppIntents & live 12-gate sleep, physical Taptic haptics & live alarm standby dismissal, local-network & Bonjour interop, plus live multi-provider API Keys.',
    bnd_wait_3: 'Safety Notice: Never leave an active brew unattended; stay beside the machine on initial runs and keep physical hardware stop accessible.',
    scale_summary: 'Expand 12 Bluetooth Scale Protocol Adapters (5 Brands)',
    th_brand: 'Brand / Protocol Adapter',
    th_cap: 'Supported Capabilities & Notes',
    sc_bookoo: 'Weight, device flow rate, battery, hardware/auto tare, stop-by-weight',
    sc_felicita: 'Gram weight, battery estimate, tare & stop-by-weight (read-only mode uses app software tare)',
    sc_timemore: 'TES015/016/017 weight, flow, battery, tare & stop-by-weight; legacy timemore scale uses app software tare',
    sc_acaia: 'Gram weight, battery, manual/auto tare, stop-by-weight',
    sc_difluid: 'Gram weight, battery, tare & stop-by-weight (min firmware V300 / V010)',
    cb_title: 'Offline Curve Share Relay (Compatible with Upstream Links → iOS App)',
    cb_desc: 'Fully compatible with upstream boolean93.github.io/openhoyi/curve/#... and V1/V2 payloads. Decodes charts locally in-browser and launches openhoyi://curve#... directly into the iPad / iPhone app.',
    cb_demo: 'Preview Sample Curve ↗',
    cb_tool: 'Open Link Decoder',
    footer_ack: 'Independent personal pure Swift / SwiftUI client. Not affiliated with or endorsed by HOYI; provided AS-IS with zero third-party telemetry. Deep thanks to upstream Android open-source project boolean93/openhoyi (GPL v2) and its community.',
    footer_curve: 'Curve Relay',
    footer_upstream: 'Upstream Android ↗',
  };

  const I18N_ZH = {};
  document.querySelectorAll('[data-i18n]').forEach((el) => {
    I18N_ZH[el.dataset.i18n] = el.innerHTML;
  });
  I18N_ZH._title = document.title;

  const langToggle = document.getElementById('lang-toggle');
  let currentLang = 'zh';

  function applyLang(lang, persist) {
    currentLang = lang === 'en' ? 'en' : 'zh';
    document.documentElement.lang = currentLang === 'en' ? 'en' : 'zh-CN';
    document.title = currentLang === 'en' ? I18N_EN._title : I18N_ZH._title;
    if (langToggle) langToggle.textContent = currentLang === 'en' ? '中文' : 'EN';
    document.querySelectorAll('[data-i18n]').forEach((el) => {
      const key = el.dataset.i18n;
      if (currentLang === 'en' && I18N_EN[key] !== undefined) {
        if (key === 'footer_ack') {
          el.innerHTML = 'Independent personal pure Swift / SwiftUI client. Not affiliated with or endorsed by HOYI; provided AS-IS with zero third-party telemetry. Deep thanks to upstream Android open-source project <a href="https://github.com/boolean93/openhoyi" rel="noopener">boolean93/openhoyi</a> (GPL v2) and its community.';
        } else {
          el.textContent = I18N_EN[key];
        }
      } else if (I18N_ZH[key] !== undefined) {
        el.innerHTML = I18N_ZH[key];
      }
    });
    updateFilterButtonLabel();
    if (persist) {
      try { localStorage.setItem('openhoyi_site_lang', currentLang); } catch (_) {}
    }
  }

  // =========================================================================
  // 4. Interactive Preview Switcher, 1€ Filter Demo, & Self-Sign Tool Tabs
  // =========================================================================
  const screenButtons = Array.from(document.querySelectorAll('[data-screen]'));
  const screenPanels = Array.from(document.querySelectorAll('[data-panel]'));
  const railItems = Array.from(document.querySelectorAll('[data-rail]'));

  screenButtons.forEach((btn) => {
    btn.addEventListener('click', () => {
      const target = btn.dataset.screen;
      screenButtons.forEach((b) => b.setAttribute('aria-pressed', String(b === btn)));
      screenPanels.forEach((p) => p.classList.toggle('is-visible', p.dataset.panel === target));
      railItems.forEach((r) => r.classList.toggle('is-active', r.dataset.rail === target));
    });
  });

  const filterBtn = document.getElementById('filter-toggle-btn');
  const smoothPath = document.getElementById('curve-smooth-path');
  const rawPath = document.getElementById('curve-raw-path');
  const filterLabel = document.getElementById('filter-label');
  let smoothingOn = true;

  function updateFilterButtonLabel() {
    if (!filterBtn) return;
    if (currentLang === 'en') {
      filterBtn.textContent = smoothingOn ? I18N_EN.f2_toggle_on : I18N_EN.f2_toggle_off;
    } else {
      filterBtn.textContent = smoothingOn ? '平滑已开启 · 点击对比原始' : '原始直通中 · 开启 1€ 平滑';
    }
    if (filterLabel) {
      filterLabel.textContent = smoothingOn ? '1€ Filter · Pure Display' : 'Raw Samples · Direct Pass-through';
    }
  }

  if (filterBtn && smoothPath && rawPath) {
    filterBtn.addEventListener('click', () => {
      smoothingOn = !smoothingOn;
      filterBtn.setAttribute('aria-pressed', String(smoothingOn));
      smoothPath.style.opacity = smoothingOn ? '1' : '0';
      rawPath.style.opacity = smoothingOn ? '0.45' : '1';
      rawPath.setAttribute('stroke', smoothingOn ? 'var(--muted)' : 'var(--c-water-flow)');
      rawPath.setAttribute('stroke-width', smoothingOn ? '1.5' : '2.4');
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
  // 5. Copy Helpers (SHA-256 & Verification Command)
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
  // 6. GitHub Releases API Live Hydration (Graceful Fallback to v0.6.0-m6)
  // =========================================================================
  function hydrateLatestRelease() {
    if (typeof fetch !== 'function' || typeof AbortController !== 'function') return;
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), 5000);
    fetch('https://api.github.com/repos/PuGuanyu/openhoyi-iOS/releases/latest', {
      signal: ctrl.signal,
      headers: { Accept: 'application/vnd.github+json' },
    })
      .then((res) => (res.ok ? res.json() : Promise.reject(new Error('HTTP ' + res.status))))
      .then((rel) => {
        if (!rel || typeof rel.tag_name !== 'string') return;
        const assets = Array.isArray(rel.assets) ? rel.assets : [];
        const ipa = assets.find((a) => a && typeof a.name === 'string' && a.name.endsWith('.ipa') &&
          typeof a.browser_download_url === 'string' &&
          a.browser_download_url.startsWith('https://github.com/PuGuanyu/openhoyi-iOS/releases/download/'));
        const tagEl = document.getElementById('rel-tag');
        const dlBtn = document.getElementById('rel-download-btn');
        const specEl = document.getElementById('rel-spec');
        if (tagEl) tagEl.textContent = rel.tag_name;
        if (dlBtn) {
          dlBtn.href = ipa ? ipa.browser_download_url : (rel.html_url || 'https://github.com/PuGuanyu/openhoyi-iOS/releases/latest');
        }
        if (ipa && Number.isFinite(ipa.size) && ipa.size > 0 && specEl) {
          const mb = (ipa.size / (1024 * 1024)).toFixed(1);
          specEl.textContent = currentLang === 'en'
            ? `Universal arm64 Unsigned IPA · iOS/iPadOS 17.0+ · ${mb} MB`
            : `Universal arm64 未签名 IPA · iOS/iPadOS 17.0+ · ${mb} MB`;
        }
        if (ipa && typeof ipa.digest === 'string' && /^sha256:[a-f0-9]{64}$/i.test(ipa.digest)) {
          const hex = ipa.digest.slice(7);
          const shortEl = document.getElementById('rel-sha-short');
          if (shortEl) shortEl.textContent = `${hex.slice(0, 8)}…${hex.slice(-6)}`;
          if (shaBtn) shaBtn.dataset.sha = hex;
        }
      })
      .catch(() => {
        // Repo may be private or network offline — static fallback remains active and valid.
      })
      .finally(() => clearTimeout(timer));
  }

  // Boot
  renderDotMatrices();
  const urlLang = new URLSearchParams(window.location.search).get('lang');
  let savedLang = null;
  try { savedLang = localStorage.getItem('openhoyi_site_lang'); } catch (_) {}
  if (urlLang === 'en' || (!urlLang && savedLang === 'en')) {
    applyLang('en', false);
  }
  if (langToggle) {
    langToggle.addEventListener('click', () => {
      applyLang(currentLang === 'zh' ? 'en' : 'zh', true);
    });
  }
  hydrateLatestRelease();
})();
