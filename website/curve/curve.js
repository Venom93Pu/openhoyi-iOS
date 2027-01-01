(() => {
  'use strict';

  const VERSION_V1 = 1;
  const VERSION_V2 = 2;
  const VERSION_V3 = 3;
  const MAX_SUPPORTED_VERSION = 3;
  const V3_CATEGORIES = ['深烘', '中烘', '浅烘', '超萃'];
  const V3_CATEGORY_EN = {
    '深烘': 'Dark Roast',
    '中烘': 'Medium Roast',
    '浅烘': 'Light Roast',
    '超萃': 'High Extraction',
  };
  const V3_ACTIONS = ['pressure_constant', 'pressure_follow', 'flow', 'bloom'];
  const V3_EXIT_TYPES = ['weight', 'time', 'water'];
  const COLOR_ADV_PRESSURE = 'var(--c-adv-pressure)';
  const COLOR_ADV_FLOW = 'var(--c-adv-flow)';
  const COLOR_BLOOM = 'var(--c-bloom)';
  const ADV_FLOW_SHADES = [
    'var(--c-adv-flow)',
    'var(--c-adv-flow-2)',
    'var(--c-adv-flow-3)',
    'var(--c-adv-flow-4)',
  ];
  const SVG_NS = 'http://www.w3.org/2000/svg';
  const MAX_PAYLOAD_CHARS = 2048;
  const MAX_NAME_BYTES = 300;
  const MIN_SETTLE_SECONDS = 4;
  const HIGH_PRESSURE_WARNING_TENTHS_BAR = 20;
  const SAMPLE_V1_PAYLOAD = 'AXddD6AAbgIEBgAAHgD6GgFeFAEsDgDIABzmtYXng5joirHpppkgwrcg5Y-Y5rWB5riQ6ZmNln0';

  const hasDom = typeof window !== 'undefined' && typeof document !== 'undefined';

  // Theme sync (browser only)
  function initTheme() {
    if (!hasDom) return;
    const root = document.documentElement;
    const themeMeta = document.getElementById('meta-theme-color');
    const themeToggle = document.getElementById('theme-toggle');
    function applyTheme(mode, persist) {
      const dark = mode === 'dark';
      root.setAttribute('data-theme', dark ? 'dark' : 'light');
      if (themeMeta) themeMeta.setAttribute('content', dark ? '#000000' : '#F2F2EF');
      if (persist) { try { localStorage.setItem('openhoyi_site_theme', dark ? 'dark' : 'light'); } catch (_) {} }
    }
    const urlTheme = new URLSearchParams(window.location.search).get('theme');
    let savedTheme = null;
    try { savedTheme = localStorage.getItem('openhoyi_site_theme'); } catch (_) {}
    if (urlTheme === 'dark' || urlTheme === 'light') applyTheme(urlTheme, false);
    else if (savedTheme === 'dark' || savedTheme === 'light') applyTheme(savedTheme, false);
    else if (window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches) applyTheme('dark', false);
    if (themeToggle) {
      themeToggle.addEventListener('click', () => {
        applyTheme(root.getAttribute('data-theme') === 'dark' ? 'light' : 'dark', true);
      });
    }
  }
  initTheme();

  // Bilingual sync
  const STR = {
    zh: {
      back_home: '官网首页 ↗',
      wx_1: '点右上角 ···',
      wx_2: '选择「在 Safari 中打开」',
      wx_3: '一键拉起 OpenHOYI',
      open_app: '一键打开 OpenHOYI 导入 ↗',
      copy_share: '复制网页分享链接',
      copy_deep: '复制 openhoyi:// 直达协议',
      copied: '已复制 ✓',
      load_sample: '加载示例曲线预览',
      conv_title: '离线配方链接解析与 iOS 拉起工具',
      conv_desc: '直接粘贴安卓版分享链接（boolean93.github.io/openhoyi/curve/#...）、openhoyi://curve#... 或配方分享码，浏览器纯本地解码并生成 iPad / iPhone 一键导入按钮。',
      decode_btn: '本地解码并预览',
      dl_title: 'OpenHOYI for iOS & iPadOS',
      dl_sub: 'v0.10.0 · 原生 iPad / iPhone 客户端 · 零追踪 · 免费 Apple ID 可安装',
      dl_btn: '获取 IPA ↗',
      foot_privacy: '配方数据仅存在本地链接片段（#）中并在浏览器离线解码，永不上传任何服务器。<a href="https://github.com/Venom93Pu/openhoyi-iOS" rel="noopener">Venom93Pu/openhoyi-iOS</a>（GPL-2.0）兼容上游 <a href="https://github.com/boolean93/openhoyi" rel="noopener">boolean93/openhoyi</a> 分享格式。',
      hero_eyebrow_std: 'OPENHOYI · iOS / iPadOS',
      hero_title_std: '点击下方按钮直接拉起 OpenHOYI 导入预览',
      hero_eyebrow_wx: '内置浏览器拦截了应用协议拉起',
      hero_title_wx: '点右上角「···」→ 在 Safari 打开，即可一键导入曲线',
      err_invalid_t: '配方链接无效或已损坏',
      err_invalid_b: '无法解析这条曲线数据或校验未通过。请确认链接完整，或点击下方按钮加载示例曲线。',
      err_ver_t: '需要更新页面或 OpenHOYI',
      pressure: '压力',
      flow: '流速',
      bloom: '闷蒸',
      rest: '停顿',
      chart_title_std: '萃取目标曲线',
      chart_title_adv: '高级多段目标预览 · 1–20 段液重优先',
      adv_mode_pill: '高级 · 液重优先',
      adv_by_stage: '按段结束',
      adv_kpi_temp: '萃取水温',
      adv_kpi_weight: '目标液重',
      adv_kpi_water: '安全水量',
      adv_mix_pf: '压流混搭',
      adv_mix_f: '纯流速',
      adv_mix_p: '纯压力',
      adv_has_bloom: '含闷蒸',
      adv_need_scale: '需蓝牙秤',
      adv_note_scale: '按液重切段：本配方含液重切换步骤，萃取前请先连接蓝牙秤。',
      adv_note_hotswitch: '高级曲线由 OpenHOYI App 在萃取中实时切换阶段，不会写入咖啡机机身拨杆。',
      adv_chart_aria: '高级多段目标预览图',
    },
    en: {
      back_home: 'Home ↗',
      wx_1: 'Tap top-right ···',
      wx_2: 'Choose "Open in Safari"',
      wx_3: 'Launch OpenHOYI directly',
      open_app: 'Open in OpenHOYI App ↗',
      copy_share: 'Copy Web Share Link',
      copy_deep: 'Copy openhoyi:// Deep Link',
      copied: 'Copied ✓',
      load_sample: 'Load Sample Recipe',
      conv_title: 'Offline Recipe Link Decoder & iOS Launcher',
      conv_desc: 'Paste an Android share link (boolean93.github.io/openhoyi/curve/#...), openhoyi://curve#..., or recipe code. Decoded 100% locally in your browser to open directly on iPad/iPhone.',
      decode_btn: 'Decode Locally',
      dl_title: 'OpenHOYI for iOS & iPadOS',
      dl_sub: 'v0.10.0 · Native iPad & iPhone App · Zero Tracking · Free Apple ID Ready',
      dl_btn: 'Get IPA ↗',
      foot_privacy: 'Recipe data stays exclusively in the local URL fragment (#) and is decoded offline in-browser. <a href="https://github.com/Venom93Pu/openhoyi-iOS" rel="noopener">Venom93Pu/openhoyi-iOS</a> (GPL-2.0) is compatible with upstream <a href="https://github.com/boolean93/openhoyi" rel="noopener">boolean93/openhoyi</a>.',
      hero_eyebrow_std: 'OPENHOYI · iOS / iPadOS',
      hero_title_std: 'Launch OpenHOYI directly to preview & confirm import',
      hero_eyebrow_wx: 'In-App Browser Blocked App Launch',
      hero_title_wx: 'Tap "···" → Open in Safari to launch OpenHOYI',
      err_invalid_t: 'Invalid or Corrupted Recipe Link',
      err_invalid_b: 'Could not decode this recipe link or checksum failed. Check the full link or load the sample curve below.',
      err_ver_t: 'Newer Share Format',
      pressure: 'Pressure',
      flow: 'Flow',
      bloom: 'Bloom',
      rest: 'Rest',
      chart_title_std: 'Extraction Profile',
      chart_title_adv: 'Advanced Multi-Stage Profile · 1–20 Stages',
      adv_mode_pill: 'Advanced · Weight-First',
      adv_by_stage: 'By Stage',
      adv_kpi_temp: 'Brew Temp',
      adv_kpi_weight: 'Target Weight',
      adv_kpi_water: 'Safety Water',
      adv_mix_pf: 'Pressure + Flow',
      adv_mix_f: 'Flow Only',
      adv_mix_p: 'Pressure Only',
      adv_has_bloom: 'With Bloom',
      adv_need_scale: 'Scale Required',
      adv_note_scale: 'Weight-based cuts: this profile switches stages by beverage weight—connect a Bluetooth scale before brewing.',
      adv_note_hotswitch: 'Advanced profiles switch stages live from the OpenHOYI app and are not written to the machine brew lever.',
      adv_chart_aria: 'Advanced multi-stage profile preview',
    },
  };

  let lang = 'zh';
  if (hasDom) {
    try { if (localStorage.getItem('openhoyi_site_lang') === 'en') lang = 'en'; } catch (_) {}
    if (new URLSearchParams(window.location.search).get('lang') === 'en') lang = 'en';
  }

  let langBtn = hasDom ? document.getElementById('lang-toggle') : null;
  function t(key) { return (STR[lang] && STR[lang][key]) || STR.zh[key] || key; }
  function applyLang(next, persist) {
    lang = next === 'en' ? 'en' : 'zh';
    if (!hasDom) return;
    document.documentElement.lang = lang === 'en' ? 'en' : 'zh-CN';
    langBtn = document.getElementById('lang-toggle');
    if (langBtn) langBtn.textContent = lang === 'en' ? '中文' : 'EN';
    document.querySelectorAll('[data-i18n]').forEach((el) => {
      const key = el.dataset.i18n;
      if (key === 'foot_privacy') {
        el.innerHTML = t(key);
      } else {
        el.textContent = t(key);
      }
    });
    if (persist) { try { localStorage.setItem('openhoyi_site_lang', lang); } catch (_) {} }
  }

  // =========================================================================
  // CRC-16/CCITT-FALSE & V1/V2/V3 Binary Decoder (Byte-Compatible with Swift)
  // =========================================================================
  function crc16(bytes, length) {
    let crc = 0xffff;
    for (let i = 0; i < length; i++) {
      crc ^= (bytes[i] & 0xff) << 8;
      for (let b = 0; b < 8; b++) {
        crc = (crc & 0x8000) !== 0 ? ((crc << 1) ^ 0x1021) & 0xffff : (crc << 1) & 0xffff;
      }
    }
    return crc;
  }

  function decodeBase64Url(input) {
    if (!input || input.length > MAX_PAYLOAD_CHARS || input.length % 4 === 1 || !/^[A-Za-z0-9_-]+$/.test(input)) {
      throw new Error('Invalid base64url payload');
    }
    let padded = input.replace(/-/g, '+').replace(/_/g, '/');
    while (padded.length % 4 !== 0) padded += '=';
    const binary = atob(padded);
    const out = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) out[i] = binary.charCodeAt(i);
    const canonical = btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
    if (canonical !== input) throw new Error('Non-canonical base64url payload');
    return out;
  }

  function decodeUtf8(bytes, offset, length) {
    return new TextDecoder('utf-8', { fatal: true }).decode(bytes.subarray(offset, offset + length));
  }

  function formatFixed(raw, decimals) {
    const sign = raw < 0 ? '-' : '';
    const abs = Math.abs(raw);
    if (decimals === 0) return sign + String(abs);
    const factor = decimals === 1 ? 10 : 100;
    const whole = Math.floor(abs / factor);
    const frac = String(abs % factor).padStart(decimals, '0').replace(/0+$/, '');
    return frac ? `${sign}${whole}.${frac}` : `${sign}${whole}`;
  }

  function formatDuration(seconds) {
    const total = Math.max(1, Math.round(seconds));
    if (total < 120) return `${total}s`;
    const mins = Math.floor(total / 60);
    const rem = total % 60;
    return rem > 0 ? `${mins}m ${rem}s` : `${mins}m`;
  }

  function decodeV1Body(bytes, start, end) {
    if (end - start < 10) throw new Error('Payload too short');
    let offset = start;
    const need = (n) => { if (offset + n > end) throw new Error('Truncated payload'); };
    const u8 = () => { need(1); return bytes[offset++]; };
    const u16 = () => { need(2); const v = (bytes[offset] << 8) | bytes[offset + 1]; offset += 2; return v; };
    const i16 = () => { const v = u16(); return v >= 0x8000 ? v - 0x10000 : v; };

    if (u8() !== VERSION_V1) throw new Error('Invalid v1 version');
    const flags1 = u8();
    const schema = flags1 & 0x03;
    if (schema < 1 || schema > 3) throw new Error('Unsupported schema');
    const modeCode = (flags1 >>> 2) & 0x03;
    const controlMode = modeCode === 0 ? 'pressure' : modeCode === 1 ? 'flow' : modeCode === 2 ? 'flow-raw' : null;
    if (!controlMode) throw new Error('Unsupported mode');
    const stageCount = ((flags1 >>> 4) & 0x03) + 1;
    const hasLimit = (flags1 & 0x40) !== 0;
    if ((flags1 & 0x80) !== 0) { need(16); offset += 16; }

    const temperatureC = u8();
    const targetHundredthsGram = u16();
    const totalWaterLimitMl = hasLimit ? u16() : null;
    let configuration = null;
    if (schema === 3) {
      const cfgFlags = u8();
      if ((cfgFlags & 0xf8) !== 0) throw new Error('Unknown config flags');
      configuration = {
        pressureLogic: (cfgFlags & 0x01) !== 0,
        variableFlowLogic: (cfgFlags & 0x02) !== 0,
        firstSegmentFlowMode: (cfgFlags & 0x04) !== 0,
        preinfusionSeconds: u8(),
        firstDurationSeconds: u8(),
        compensationHundredthsGram: i16(),
      };
    }

    const stageTotal = schema === 3 ? 4 : stageCount;
    const rawStages = [];
    for (let s = 0; s < stageTotal; s++) rawStages.push({ target: u8(), waterTenthsMl: u16() });
    const stages = rawStages.slice(0, stageCount);
    const nameLen = u16();
    if (nameLen < 1 || nameLen > MAX_NAME_BYTES) throw new Error('Invalid name length');
    need(nameLen);
    const name = decodeUtf8(bytes, offset, nameLen);
    offset += nameLen;
    if (offset !== end) throw new Error('Trailing bytes');

    return {
      kind: 'curve',
      version: VERSION_V1,
      schema,
      name,
      temperatureC,
      targetHundredthsGram,
      controlMode,
      stages,
      totalWaterLimitMl,
      configuration,
    };
  }

  function decodeV2Body(bytes, start, end) {
    if (end - start < 10) throw new Error('Sequence truncated');
    let offset = start;
    const need = (n) => { if (offset + n > end) throw new Error('Sequence truncated'); };
    const u8 = () => { need(1); return bytes[offset++]; };
    const u16 = () => { need(2); const v = (bytes[offset] << 8) | bytes[offset + 1]; offset += 2; return v; };

    if (u8() !== VERSION_V2) throw new Error('Invalid v2 version');
    const seqFlags = u8();
    if ((seqFlags & 0xfe) !== 0) throw new Error('Unknown sequence flags');
    const mode = (seqFlags & 0x01) === 0 ? 'auto-pour' : 'custom-group';
    const targetHundredthsGram = u16();
    const nameLen = u16();
    if (nameLen < 1 || nameLen > MAX_NAME_BYTES) throw new Error('Invalid sequence name');
    need(nameLen);
    const name = decodeUtf8(bytes, offset, nameLen);
    offset += nameLen;

    if (mode === 'auto-pour') {
      const apFlags = u8();
      const pours = u8();
      const waterPerPourMl = u8();
      const firstPourMl = (apFlags & 0x01) !== 0 ? u8() : null;
      const flowTenthsMlPerSecond = u8();
      const cycleEverySeconds = u8();
      const firstCycleSeconds = (apFlags & 0x02) !== 0 ? u8() : null;
      const startTemperatureC = u8();
      const laterTemperatureC = (apFlags & 0x04) !== 0 ? u8() : null;
      const changeAtPour = u8();
      const doseTenthsGram = u16();
      if (offset !== end) throw new Error('Trailing bytes');
      return {
        kind: 'sequence',
        version: VERSION_V2,
        mode: 'auto-pour',
        name,
        targetHundredthsGram,
        autoPour: {
          pours, waterPerPourMl, firstPourMl, flowTenthsMlPerSecond,
          cycleEverySeconds, firstCycleSeconds, startTemperatureC,
          laterTemperatureC, changeAtPour, doseTenthsGram,
        },
        customGroup: null,
      };
    }

    const groupRepeatCount = u8();
    const stepCount = u8();
    const steps = [];
    for (let i = 0; i < stepCount; i++) {
      const repeatCount = u8();
      const restAfterSeconds = u8();
      const stepNameLen = u16();
      need(stepNameLen);
      const stepName = decodeUtf8(bytes, offset, stepNameLen);
      offset += stepNameLen;
      const curveBodyLen = u16();
      need(curveBodyLen);
      const curve = decodeV1Body(bytes, offset, offset + curveBodyLen);
      offset += curveBodyLen;
      steps.push({ stepName, curve, repeatCount, restAfterSeconds });
    }
    if (offset !== end) throw new Error('Trailing bytes');
    return {
      kind: 'sequence',
      version: VERSION_V2,
      mode: 'custom-group',
      name,
      targetHundredthsGram,
      autoPour: null,
      customGroup: { groupRepeatCount, steps },
    };
  }

  function previousAdvancedWeightExit(stages, index) {
    for (let i = index - 1; i >= 0; i--) {
      if (stages[i].exitType === 'weight') return stages[i].exitValue;
    }
    return 0;
  }

  function effectiveAdvancedSafetyWaterMl(stages, index) {
    const st = stages[index];
    if (st.safetyWaterMl !== null) return st.safetyWaterMl;
    if (st.action === 'bloom') return 15;
    if (st.exitType === 'water') {
      return Math.max(20, Math.min(300, Math.floor(st.exitValue / 10) + 15));
    }
    if (st.exitType === 'time') {
      const estFlow = st.action === 'flow' ? st.targetTenths / 10 : 2.5;
      return Math.max(20, Math.min(140, Math.round(st.exitValue * estFlow + 15)));
    }
    if (st.exitType === 'weight' && st.exitValue <= 200) return 30;
    const prev = previousAdvancedWeightExit(stages, index);
    const deltaG = Math.max(100, st.exitValue - prev) / 100;
    const wetBonus = (index === 0 || prev === 0) ? 28 : 15;
    return Math.max(30, Math.min(150, Math.round(deltaG * 1.8 + wetBonus)));
  }

  function decodeV3Body(bytes, start, end) {
    if (end - start < 10) throw new Error('Advanced curve payload truncated');
    let offset = start;
    const need = (n) => { if (offset + n > end) throw new Error('Advanced curve payload truncated'); };
    const u8 = () => { need(1); return bytes[offset++]; };
    const u16 = () => { need(2); const v = (bytes[offset] << 8) | bytes[offset + 1]; offset += 2; return v; };
    const i16 = () => { const v = u16(); return v >= 0x8000 ? v - 0x10000 : v; };

    if (u8() !== VERSION_V3) throw new Error('Invalid v3 curve version');
    const flags = u8();
    if ((flags & 0xfc) !== 0) throw new Error('Unknown v3 curve flag bits');
    const hasUuid = (flags & 0x01) !== 0;
    const hasCategory = (flags & 0x02) !== 0;
    if (hasUuid) { need(16); offset += 16; }

    const temperatureC = u8();
    const targetHundredthsGram = u16();
    const compensationHundredthsGram = i16();
    let category = null;
    if (hasCategory) {
      const catIdx = u8();
      if (catIdx >= V3_CATEGORIES.length) throw new Error('Invalid v3 category index');
      category = V3_CATEGORIES[catIdx];
    }

    const stageCount = u8();
    if (stageCount < 1 || stageCount > 20) throw new Error('Advanced stage count out of range');

    const stages = [];
    let lastWeight = 0;
    for (let i = 0; i < stageCount; i++) {
      const packed = u8();
      const actionCode = packed & 0x07;
      const exitCode = (packed >>> 3) & 0x07;
      const hasTimeout = (packed & 0x40) !== 0;
      const hasWater = (packed & 0x80) !== 0;
      if (actionCode >= V3_ACTIONS.length) throw new Error('Unknown stage action code');
      if (exitCode >= V3_EXIT_TYPES.length) throw new Error('Unknown exit condition code');
      const action = V3_ACTIONS[actionCode];
      const exitType = V3_EXIT_TYPES[exitCode];
      const targetTenths = u8();
      const exitValue = u16();
      const safetyTimeoutSeconds = hasTimeout ? u8() : null;
      const safetyWaterMl = hasWater ? u16() : null;
      const stNameLen = u8();
      if (stNameLen > 120) throw new Error('Invalid stage name length');
      need(stNameLen);
      const stName = stNameLen === 0 ? '' : decodeUtf8(bytes, offset, stNameLen);
      offset += stNameLen;

      if (stName.length > 40) throw new Error('Stage name too long');
      if (action === 'pressure_constant' || action === 'pressure_follow') {
        if (targetTenths < 10 || targetTenths > 120) throw new Error('Pressure target out of range');
      } else if (action === 'flow') {
        if (targetTenths < 10 || targetTenths > 100) throw new Error('Flow target out of range');
      } else if (action === 'bloom') {
        if (targetTenths !== 0 || exitType !== 'time') throw new Error('Invalid bloom stage');
      }

      if (exitType === 'weight') {
        if (exitValue < 50 || exitValue > 20000 || exitValue % 10 !== 0) {
          throw new Error('Weight exit out of range');
        }
        if (exitValue <= lastWeight) throw new Error('Weight exits must be strictly increasing');
        lastWeight = exitValue;
      } else if (exitType === 'time') {
        if (exitValue < 1 || exitValue > 120) throw new Error('Time exit out of range');
      } else if (exitType === 'water') {
        if (exitValue < 50 || exitValue > 3000 || exitValue % 10 !== 0) {
          throw new Error('Water exit out of range');
        }
      }

      if (safetyTimeoutSeconds !== null && (safetyTimeoutSeconds < 5 || safetyTimeoutSeconds > 180)) {
        throw new Error('Safety timeout out of range');
      }
      if (safetyWaterMl !== null && (safetyWaterMl < 10 || safetyWaterMl > 300)) {
        throw new Error('Safety water out of range');
      }

      stages.push({
        name: stName,
        action,
        targetTenths,
        exitType,
        exitValue,
        safetyTimeoutSeconds,
        safetyWaterMl,
      });
    }

    const nameLen = u16();
    if (nameLen < 1 || nameLen > MAX_NAME_BYTES) throw new Error('Invalid curve name length');
    need(nameLen);
    const name = decodeUtf8(bytes, offset, nameLen);
    offset += nameLen;
    if (offset !== end) throw new Error('Unexpected trailing bytes in v3 curve payload');

    if (!name.trim() || name.length > 100) throw new Error('Invalid curve name');
    if (temperatureC < 75 || temperatureC > 105) throw new Error('Temperature out of range');
    if (targetHundredthsGram > 20000) throw new Error('Weight out of range');
    if (compensationHundredthsGram < -10000 || compensationHundredthsGram > 10000 || compensationHundredthsGram % 10 !== 0) {
      throw new Error('Compensation out of range');
    }

    const lastStage = stages[stages.length - 1];
    const finalTargetWeightHundredthsGram = lastStage && lastStage.exitType === 'weight' ? lastStage.exitValue : 0;
    if (finalTargetWeightHundredthsGram > 0 && compensationHundredthsGram >= finalTargetWeightHundredthsGram) {
      throw new Error('Compensation must be less than final weight');
    }

    const requiresScale = stages.some((st) => st.exitType === 'weight');
    let totalSafetyWater = 0;
    for (let idx = 0; idx < stages.length; idx++) {
      totalSafetyWater += effectiveAdvancedSafetyWaterMl(stages, idx);
    }
    const totalSafetyWaterBudgetMl = Math.max(30, Math.min(800, totalSafetyWater));

    return {
      kind: 'advanced_curve',
      version: VERSION_V3,
      schema: 4,
      name,
      category,
      temperatureC,
      targetHundredthsGram,
      compensationHundredthsGram,
      requiresScale,
      finalTargetWeightHundredthsGram,
      totalSafetyWaterBudgetMl,
      stages,
    };
  }

  function decodePayload(payload) {
    const bytes = decodeBase64Url(payload.trim());
    // Framing invariant: byte[0] is protocol version and trailing 2 bytes are CRC-16/CCITT-FALSE.
    if (bytes.length < 4) throw new Error('Too short');
    const limit = bytes.length - 2;
    const expectedCrc = ((bytes[limit] << 8) | bytes[limit + 1]) & 0xffff;
    if (expectedCrc !== crc16(bytes, limit)) throw new Error('CRC mismatch');
    const version = bytes[0];
    if (version > MAX_SUPPORTED_VERSION) {
      const err = new Error(`Unsupported version: v${version}`);
      err.code = 'UNSUPPORTED_VERSION';
      err.foundVersion = version;
      err.maxSupportedVersion = MAX_SUPPORTED_VERSION;
      throw err;
    }
    if (version === VERSION_V1) return decodeV1Body(bytes, 0, limit);
    if (version === VERSION_V2) return decodeV2Body(bytes, 0, limit);
    if (version === VERSION_V3) return decodeV3Body(bytes, 0, limit);
    throw new Error('Invalid version');
  }

  // Extract base64url payload from full upstream/local URL, openhoyi:// link, or bare token
  function extractPayloadFromInput(raw) {
    const cleaned = (raw || '').replace(/[\u200B-\u200F\u202A-\u202E\u2060\uFEFF\u00AD]/g, '').trim();
    if (!cleaned) return '';
    const hashMatch = cleaned.match(/#(?:(?:c|d)=)?([A-Za-z0-9_-]{8,})/);
    if (hashMatch) return hashMatch[1];
    const queryMatch = cleaned.match(/[?&](?:d|c)=([A-Za-z0-9_-]{8,})/);
    if (queryMatch) return queryMatch[1];
    if (/^[A-Za-z0-9_-]{8,}$/.test(cleaned)) return cleaned;
    return '';
  }

  function extractPayloadFromLocation() {
    const hash = (window.location.hash || '').replace(/^#/, '').trim();
    if (hash) return hash.replace(/^(c|d)=/, '');
    const params = new URLSearchParams(window.location.search || '');
    return (params.get('d') || params.get('c') || '').trim();
  }

  function stageUnit(doc, idx) {
    if (doc.controlMode === 'flow-raw') return 'raw';
    const isFlow = Boolean(doc.configuration && doc.configuration.variableFlowLogic && (idx > 0 || doc.configuration.firstSegmentFlowMode));
    return isFlow ? 'flow' : 'pressure';
  }

  function el(tag, cls, text) {
    const n = document.createElement(tag);
    if (cls) n.className = cls;
    if (text !== undefined && text !== null) n.textContent = text;
    return n;
  }

  function svgEl(tag, attrs) {
    const n = document.createElementNS(SVG_NS, tag);
    Object.keys(attrs).forEach((k) => n.setAttribute(k, String(attrs[k])));
    return n;
  }

  function bindCopyAction(button, getValue) {
    button.onclick = () => {
      const value = getValue();
      const done = () => {
        const orig = button.textContent;
        button.textContent = t('copied');
        setTimeout(() => { button.textContent = orig; }, 1500);
      };
      if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(value).then(done).catch(() => {});
      }
    };
  }

  function setupHero(payload) {
    const isInAppBrowser = /MicroMessenger|QQ\/|Weibo/i.test(navigator.userAgent || '');
    const hero = document.getElementById('import-hero');
    const eyebrow = document.getElementById('hero-eyebrow');
    const title = document.getElementById('hero-title');
    const wxSteps = document.getElementById('wx-steps');
    const openBtn = document.getElementById('open-app-btn');
    const copyLinkBtn = document.getElementById('copy-link-btn');
    const copyDeepBtn = document.getElementById('copy-deep-btn');

    const deepLink = `openhoyi://curve#${payload}`;
    hero.hidden = false;

    if (isInAppBrowser) {
      eyebrow.textContent = t('hero_eyebrow_wx');
      title.textContent = t('hero_title_wx');
      wxSteps.hidden = false;
      openBtn.hidden = true;
    } else {
      eyebrow.textContent = t('hero_eyebrow_std');
      title.textContent = t('hero_title_std');
      wxSteps.hidden = true;
      openBtn.hidden = false;
      openBtn.href = deepLink;
    }

    bindCopyAction(copyLinkBtn, () => window.location.href);
    bindCopyAction(copyDeepBtn, () => deepLink);
  }

  function renderKpis(items) {
    const host = document.getElementById('curve-kpis');
    host.textContent = '';
    items.forEach((item) => {
      const box = el('div', 'kpi-item');
      box.appendChild(el('dt', null, item.label));
      const dd = el('dd', null, item.val);
      if (item.unit) dd.appendChild(el('span', 'kpi-unit', item.unit));
      box.appendChild(dd);
      host.appendChild(box);
    });
  }

  function renderCurveChart(doc, host, legendEl) {
    const units = doc.stages.map((_, i) => stageUnit(doc, i));
    const hasP = units.includes('pressure');
    const hasF = units.includes('flow');
    if (!hasP && !hasF) return false;

    legendEl.textContent = '';
    if (hasP) {
      const item = el('span', 'legend-item');
      const sw = el('span', 'legend-swatch');
      sw.style.background = 'var(--c-pressure)';
      item.append(sw, document.createTextNode(t('pressure')));
      legendEl.appendChild(item);
    }
    if (hasF) {
      const item = el('span', 'legend-item');
      const sw = el('span', 'legend-swatch');
      sw.style.background = 'var(--c-flow)';
      item.append(sw, document.createTextNode(t('flow')));
      legendEl.appendChild(item);
    }

    const svg = svgEl('svg', { viewBox: '0 0 340 100', width: '100%', preserveAspectRatio: 'xMidYMid meet', role: 'img' });
    svg.style.width = '100%';
    svg.style.height = 'auto';
    svg.style.maxHeight = '165px';
    const left = 12, right = 328, top = 22, bottom = 80;
    const step = (right - left) / doc.stages.length;

    [28, 54].forEach((gy) => {
      svg.appendChild(svgEl('line', { x1: left, y1: gy, x2: right, y2: gy, stroke: 'var(--border)', 'stroke-width': 1, 'stroke-dasharray': '3 3' }));
    });
    svg.appendChild(svgEl('line', { x1: left, y1: bottom, x2: right, y2: bottom, stroke: 'var(--border-strong)', 'stroke-width': 1 }));

    let pMax = 12, fMax = 6;
    doc.stages.forEach((s, i) => {
      const v = s.target / 10;
      if (units[i] === 'pressure' && v > pMax) pMax = v;
      if (units[i] === 'flow' && v > fMax) fMax = v;
    });
    const stageY = (s, i) => {
      const lim = units[i] === 'pressure' ? pMax : fMax;
      const ratio = Math.max(0, Math.min(1, (s.target / 10) / lim));
      return bottom - (bottom - top) * (0.1 + ratio * 0.84);
    };

    const gap = 6;
    doc.stages.forEach((s, i) => {
      const rawX1 = left + step * i;
      const rawX2 = rawX1 + step;
      const x1 = i > 0 && units[i - 1] !== units[i] ? rawX1 + gap : rawX1;
      const x2 = i < doc.stages.length - 1 && units[i + 1] !== units[i] ? rawX2 - gap : rawX2;
      const y = stageY(s, i);
      const isP = units[i] === 'pressure';
      const color = isP ? 'var(--c-pressure)' : 'var(--c-flow)';

      svg.appendChild(svgEl('rect', { x: x1, y, width: x2 - x1, height: bottom - y, fill: color, opacity: 0.13 }));
      svg.appendChild(svgEl('line', { x1, y1: y, x2, y2: y, stroke: color, 'stroke-width': 2.6, 'stroke-linecap': 'round' }));
      if (i > 0 && units[i - 1] === units[i]) {
        svg.appendChild(svgEl('line', { x1: rawX1, y1: stageY(doc.stages[i - 1], i - 1), x2: rawX1, y2: y, stroke: color, 'stroke-width': 2.6 }));
      }
      const cx = (x1 + x2) / 2;
      svg.appendChild(svgEl('circle', { cx, cy: y, r: 3.4, fill: color }));
      const lbl = svgEl('text', { x: cx, y: Math.max(12, y - 8), 'text-anchor': 'middle', 'font-size': 9.5, 'font-weight': 700, fill: color });
      lbl.textContent = formatFixed(s.target, 1) + (isP ? ' bar' : ' mL/s');
      svg.appendChild(lbl);
      const xl = svgEl('text', { x: cx, y: 94, 'text-anchor': 'middle', 'font-size': 8.5, fill: 'var(--muted)' });
      xl.textContent = '0' + (i + 1);
      svg.appendChild(xl);
    });

    host.textContent = '';
    host.appendChild(svg);
    return true;
  }

  function renderRecipe(doc, payload) {
    document.getElementById('error-card').hidden = true;
    document.title = `${doc.name} · OpenHOYI`;
    setupHero(payload);

    document.getElementById('curve-name').textContent = doc.name;
    const hasP = doc.stages.some((_, i) => stageUnit(doc, i) === 'pressure');
    const hasF = doc.stages.some((_, i) => stageUnit(doc, i) === 'flow');
    const modePill = document.getElementById('curve-mode');
    modePill.classList.remove('mode-pill-advanced');
    modePill.textContent =
      doc.controlMode === 'flow-raw' ? 'Raw Flow' : (hasP && hasF ? (lang === 'en' ? 'Hybrid' : '混合') : (hasF ? t('flow') : t('pressure')));

    const meta = [lang === 'en' ? `${doc.stages.length} stages` : `${doc.stages.length} 段配方`];
    if (doc.configuration && doc.configuration.preinfusionSeconds > 0) {
      meta.push((lang === 'en' ? 'Pre-infusion ' : '预浸 ') + doc.configuration.preinfusionSeconds + 's');
    }
    document.getElementById('curve-meta').textContent = meta.join(' · ');

    const assigned = doc.stages.reduce((sum, s) => sum + s.waterTenthsMl, 0);
    renderKpis([
      { label: lang === 'en' ? 'Brew Temp' : '萃取水温', val: String(doc.temperatureC), unit: '°C' },
      { label: lang === 'en' ? 'Target Weight' : '目标液重', val: doc.targetHundredthsGram === 0 ? '—' : formatFixed(doc.targetHundredthsGram, 2), unit: doc.targetHundredthsGram === 0 ? '' : 'g' },
      { label: lang === 'en' ? 'Water Limit' : '总水量上限', val: doc.totalWaterLimitMl !== null ? String(doc.totalWaterLimitMl) : formatFixed(assigned, 1), unit: 'mL' },
    ]);

    const chartTitle = document.getElementById('chart-title');
    if (chartTitle) chartTitle.textContent = t('chart_title_std');
    const chartWrap = document.getElementById('chart-wrap');
    chartWrap.hidden = !renderCurveChart(doc, document.getElementById('chart-host'), document.getElementById('chart-legend'));

    const stagesHost = document.getElementById('stages-grid');
    stagesHost.textContent = '';
    stagesHost.classList.toggle('single-col', doc.stages.length === 1);
    doc.stages.forEach((s, idx) => {
      const u = stageUnit(doc, idx);
      const chip = el('div', 'stage-chip');
      const bar = el('span', 'stage-bar');
      bar.style.background = u === 'pressure' ? 'var(--c-pressure)' : 'var(--c-flow)';
      const info = el('div', 'stage-info');
      const targetStr = u === 'raw' ? String(s.target) : formatFixed(s.target, 1) + (u === 'pressure' ? ' bar' : ' mL/s');
      info.appendChild(el('div', 'stage-main', (lang === 'en' ? `Stage ${idx + 1}` : `阶段 ${idx + 1}`) + ` · ${targetStr}`));
      let sub = `${formatFixed(s.waterTenthsMl, 1)} mL`;
      if (idx === 0 && doc.configuration && doc.configuration.firstDurationSeconds > 0) {
        sub += ` · ${doc.configuration.firstDurationSeconds}s`;
      }
      info.appendChild(el('div', 'stage-sub', sub));
      chip.append(bar, info);
      stagesHost.appendChild(chip);
    });

    const noteEl = document.getElementById('config-note');
    noteEl.hidden = true;
    noteEl.classList.remove('config-note-caution');
    if (doc.configuration && doc.configuration.compensationHundredthsGram !== 0) {
      noteEl.textContent = (lang === 'en' ? 'Weight compensation: ' : '重量补偿：') + formatFixed(doc.configuration.compensationHundredthsGram, 2) + ' g';
      noteEl.hidden = false;
    }
    document.getElementById('recipe-card').hidden = false;
  }

  function renderSequence(doc, payload) {
    document.getElementById('error-card').hidden = true;
    document.title = `${doc.name} · OpenHOYI`;
    setupHero(payload);

    document.getElementById('curve-name').textContent = doc.name;
    const modePill = document.getElementById('curve-mode');
    modePill.classList.remove('mode-pill-advanced');
    modePill.textContent = doc.mode === 'auto-pour'
      ? (lang === 'en' ? 'Auto Pour-Over' : '自动手冲')
      : (lang === 'en' ? 'Sequence Group' : '多曲线编排');

    const stagesHost = document.getElementById('stages-grid');
    stagesHost.textContent = '';
    stagesHost.classList.remove('single-col');
    const noteEl = document.getElementById('config-note');
    noteEl.hidden = true;
    noteEl.classList.remove('config-note-caution');
    document.getElementById('chart-wrap').hidden = true;

    if (doc.mode === 'auto-pour') {
      const c = doc.autoPour;
      const firstMl = c.firstPourMl !== null ? c.firstPourMl : c.waterPerPourMl;
      const totalMl = firstMl + (c.pours - 1) * c.waterPerPourMl;
      const tempText = c.laterTemperatureC !== null && c.laterTemperatureC !== c.startTemperatureC
        ? `${c.startTemperatureC}→${c.laterTemperatureC}`
        : String(c.startTemperatureC);
      document.getElementById('curve-meta').textContent =
        `${c.pours} pours · ${formatFixed(c.doseTenthsGram, 1)}g · ${formatFixed(c.flowTenthsMlPerSecond, 1)} mL/s`;
      renderKpis([
        { label: lang === 'en' ? 'Temp' : '水温', val: tempText, unit: '°C' },
        { label: lang === 'en' ? 'Total Water' : '计划总水量', val: String(totalMl), unit: 'mL' },
        { label: lang === 'en' ? 'Pours' : '注水段数', val: String(c.pours), unit: '' },
      ]);
      for (let i = 0; i < c.pours; i++) {
        const ml = i === 0 ? firstMl : c.waterPerPourMl;
        const tempC = (c.laterTemperatureC !== null && i + 1 >= c.changeAtPour) ? c.laterTemperatureC : c.startTemperatureC;
        const chip = el('div', 'stage-chip');
        const bar = el('span', 'stage-bar');
        bar.style.background = 'var(--c-flow)';
        const info = el('div', 'stage-info');
        info.appendChild(el('div', 'stage-main', (lang === 'en' ? `Pour ${i + 1}` : `第 ${i + 1} 段`) + ` · ${ml} mL`));
        info.appendChild(el('div', 'stage-sub', `${tempC}°C · ${formatFixed(c.flowTenthsMlPerSecond, 1)} mL/s`));
        chip.append(bar, info);
        stagesHost.appendChild(chip);
      }
    } else {
      const g = doc.customGroup;
      let totalRuns = 0;
      let totalMl = 0;
      let maxP = 0;
      g.steps.forEach((st) => {
        totalRuns += st.repeatCount * g.groupRepeatCount;
        const stepMl = st.curve.totalWaterLimitMl !== null
          ? st.curve.totalWaterLimitMl
          : Math.max(1, Math.floor(st.curve.stages.reduce((a, b) => a + b.waterTenthsMl, 0) / 10));
        totalMl += stepMl * st.repeatCount * g.groupRepeatCount;
        st.curve.stages.forEach((s, si) => {
          if (stageUnit(st.curve, si) === 'pressure' && s.target > maxP) maxP = s.target;
        });
      });
      document.getElementById('curve-meta').textContent = `${g.steps.length} steps · ${totalRuns} runs`;
      renderKpis([
        { label: lang === 'en' ? 'Runs' : '执行轮次', val: String(totalRuns), unit: '' },
        { label: lang === 'en' ? 'Total Water' : '计划总水量', val: String(totalMl), unit: 'mL' },
        { label: lang === 'en' ? 'Est. Time' : '预计时长', val: formatDuration(totalRuns * 24), unit: '' },
      ]);
      g.steps.forEach((st, idx) => {
        const chip = el('div', 'stage-chip');
        const bar = el('span', 'stage-bar');
        bar.style.background = 'var(--c-pressure)';
        const info = el('div', 'stage-info');
        info.appendChild(el('div', 'stage-main', `${idx + 1}. ${st.stepName}${st.repeatCount > 1 ? ` ×${st.repeatCount}` : ''}`));
        info.appendChild(el('div', 'stage-sub', `${st.curve.temperatureC}°C · rest ${st.restAfterSeconds}s`));
        chip.append(bar, info);
        stagesHost.appendChild(chip);
      });
      if (maxP > HIGH_PRESSURE_WARNING_TENTHS_BAR) {
        noteEl.textContent = lang === 'en'
          ? `Channeling caution: contains ${formatFixed(maxP, 1)} bar high-pressure segment during sequence switching.`
          : `通道效应风险：编排含最高 ${formatFixed(maxP, 1)} bar 高压段，多曲线切换泄压易打散粉饼。`;
        noteEl.classList.add('config-note-caution');
        noteEl.hidden = false;
      }
    }
    document.getElementById('recipe-card').hidden = false;
  }

  function renderAdvancedChart(doc, host, legendEl) {
    const stages = doc.stages;
    if (!stages || stages.length === 0) return false;

    const hasPressure = stages.some((s) => s.action === 'pressure_constant' || s.action === 'pressure_follow');
    const hasFlow = stages.some((s) => s.action === 'flow');
    const hasBloom = stages.some((s) => s.action === 'bloom');

    legendEl.textContent = '';
    if (hasPressure) {
      const lp = el('span', 'legend-item');
      const sp = el('span', 'legend-swatch');
      sp.style.background = COLOR_ADV_PRESSURE;
      lp.append(sp, document.createTextNode(t('pressure')));
      legendEl.appendChild(lp);
    }
    if (hasFlow) {
      const lf = el('span', 'legend-item');
      const sf = el('span', 'legend-swatch');
      sf.style.background = COLOR_ADV_FLOW;
      lf.append(sf, document.createTextNode(t('flow')));
      legendEl.appendChild(lf);
    }
    if (hasBloom) {
      const lb = el('span', 'legend-item');
      lb.append(el('span', 'legend-swatch-dash'), document.createTextNode(t('bloom')));
      legendEl.appendChild(lb);
    }

    const svg = svgEl('svg', {
      viewBox: '0 0 320 100',
      width: '100%',
      preserveAspectRatio: 'xMidYMid meet',
      role: 'img',
      'aria-label': t('adv_chart_aria'),
    });
    svg.style.width = '100%';
    svg.style.height = 'auto';
    svg.style.maxHeight = '165px';

    const defs = svgEl('defs', {});
    const gBlue = svgEl('linearGradient', { id: 'advGradPressure', x1: '0', y1: '0', x2: '0', y2: '1' });
    gBlue.appendChild(svgEl('stop', { offset: '0%', 'stop-color': COLOR_ADV_PRESSURE, 'stop-opacity': '0.18' }));
    gBlue.appendChild(svgEl('stop', { offset: '100%', 'stop-color': COLOR_ADV_PRESSURE, 'stop-opacity': '0.01' }));
    defs.appendChild(gBlue);

    const gInk = svgEl('linearGradient', { id: 'advGradFlow', x1: '0', y1: '0', x2: '0', y2: '1' });
    gInk.appendChild(svgEl('stop', { offset: '0%', 'stop-color': COLOR_ADV_FLOW, 'stop-opacity': '0.15' }));
    gInk.appendChild(svgEl('stop', { offset: '100%', 'stop-color': COLOR_ADV_FLOW, 'stop-opacity': '0.01' }));
    defs.appendChild(gInk);
    svg.appendChild(defs);

    const left = 10, right = 310, top = 22, bottom = 80;
    const step = (right - left) / stages.length;

    [28, 54].forEach((gy) => {
      svg.appendChild(svgEl('line', { x1: left, y1: gy, x2: right, y2: gy, stroke: 'var(--border)', 'stroke-width': 1, 'stroke-dasharray': '3 3' }));
    });
    svg.appendChild(svgEl('line', { x1: left, y1: bottom, x2: right, y2: bottom, stroke: 'var(--border-strong)', 'stroke-width': 1 }));

    let pMax = 12, fMax = 6;
    stages.forEach((s) => {
      const val = s.targetTenths / 10;
      if ((s.action === 'pressure_constant' || s.action === 'pressure_follow') && val > pMax) pMax = val;
      if (s.action === 'flow' && val > fMax) fMax = val;
    });

    const stageGroup = (s) => (s.action === 'bloom' ? 'bloom' : (s.action === 'flow' ? 'flow' : 'pressure'));
    const stageY = (s) => {
      if (s.action === 'bloom') return bottom - 1;
      const lim = s.action === 'flow' ? fMax : pMax;
      const ratio = Math.max(0, Math.min(1, (s.targetTenths / 10) / lim));
      return bottom - (bottom - top) * (0.1 + ratio * 0.84);
    };

    const gap = stages.length > 8 ? 2 : 5;
    const showValueLabels = stages.length <= 6;
    const showIndexEvery = stages.length <= 10 ? 1 : 2;

    stages.forEach((s, i) => {
      const grp = stageGroup(s);
      const rawX1 = left + step * i;
      const rawX2 = rawX1 + step;
      let x1 = i > 0 && stageGroup(stages[i - 1]) !== grp ? rawX1 + gap : rawX1;
      let x2 = i < stages.length - 1 && stageGroup(stages[i + 1]) !== grp ? rawX2 - gap : rawX2;
      if (x2 <= x1 + 2) { x1 = rawX1 + 0.5; x2 = rawX2 - 0.5; }
      const y = stageY(s);
      const cx = (x1 + x2) / 2;

      if (grp === 'bloom') {
        svg.appendChild(svgEl('line', {
          x1,
          y1: bottom - 1,
          x2,
          y2: bottom - 1,
          stroke: COLOR_BLOOM,
          'stroke-width': 2.2,
          'stroke-dasharray': '3 3',
          'stroke-linecap': 'round',
        }));
        if (showValueLabels) {
          const bLbl = svgEl('text', { x: cx, y: bottom - 8, 'text-anchor': 'middle', 'font-size': 8.5, 'font-weight': 600, fill: 'var(--muted)' });
          bLbl.textContent = `${t('bloom')} ${s.exitValue}s`;
          svg.appendChild(bLbl);
        }
      } else {
        const isPressure = grp === 'pressure';
        const color = isPressure ? COLOR_ADV_PRESSURE : COLOR_ADV_FLOW;
        svg.appendChild(svgEl('rect', {
          x: x1,
          y,
          width: Math.max(1, x2 - x1),
          height: Math.max(0, bottom - y),
          fill: isPressure ? 'url(#advGradPressure)' : 'url(#advGradFlow)',
        }));
        const strokeAttrs = {
          x1,
          y1: y,
          x2,
          y2: y,
          stroke: color,
          'stroke-width': stages.length > 10 ? 2 : 2.6,
          'stroke-linecap': 'round',
        };
        if (s.action === 'pressure_follow') strokeAttrs['stroke-dasharray'] = '4 2.5';
        svg.appendChild(svgEl('line', strokeAttrs));

        if (i > 0 && stageGroup(stages[i - 1]) === grp) {
          svg.appendChild(svgEl('line', {
            x1: rawX1,
            y1: stageY(stages[i - 1]),
            x2: rawX1,
            y2: y,
            stroke: color,
            'stroke-width': stages.length > 10 ? 2 : 2.6,
            'stroke-linecap': 'round',
          }));
        }
        if (stages.length <= 12) {
          svg.appendChild(svgEl('circle', {
            cx,
            cy: y,
            r: stages.length > 6 ? 2.4 : 3.3,
            fill: color,
            stroke: 'var(--bg-surface)',
            'stroke-width': 1.3,
          }));
        }
        if (showValueLabels) {
          const vLbl = svgEl('text', { x: cx, y: Math.max(12, y - 7), 'text-anchor': 'middle', 'font-size': 9, 'font-weight': 700, fill: color });
          vLbl.textContent = formatFixed(s.targetTenths, 1) + (isPressure ? ' bar' : ' mL/s');
          svg.appendChild(vLbl);
        }
      }

      if (i % showIndexEvery === 0 || i === stages.length - 1) {
        const xLbl = svgEl('text', { x: cx, y: 95, 'text-anchor': 'middle', 'font-size': 8.5, fill: 'var(--muted)' });
        xLbl.textContent = String(i + 1).padStart(2, '0');
        svg.appendChild(xLbl);
      }
    });

    host.textContent = '';
    host.appendChild(svg);
    return true;
  }

  function formatAdvancedCategory(category) {
    if (!category) return '';
    return lang === 'en' ? (V3_CATEGORY_EN[category] || category) : category;
  }

  function formatAdvancedAction(stage) {
    if (stage.action === 'pressure_constant') {
      return (lang === 'en' ? 'Const ' : '恒压 ') + formatFixed(stage.targetTenths, 1) + ' bar';
    }
    if (stage.action === 'pressure_follow') {
      return (lang === 'en' ? 'Follow ' : '跟随压 ') + formatFixed(stage.targetTenths, 1) + ' bar';
    }
    if (stage.action === 'flow') {
      return (lang === 'en' ? 'Flow ' : '控流 ') + formatFixed(stage.targetTenths, 1) + ' mL/s';
    }
    return lang === 'en' ? 'Bloom (Pump Off)' : '停泵闷蒸';
  }

  function formatAdvancedExit(stage) {
    if (stage.exitType === 'weight') {
      if (stage.exitValue <= 200) {
        return (lang === 'en' ? 'First drop ' : '首滴 ') + formatFixed(stage.exitValue, 2) + ' g';
      }
      return (lang === 'en' ? 'At ' : '液重达 ') + formatFixed(stage.exitValue, 2) + ' g';
    }
    if (stage.exitType === 'time') {
      return (lang === 'en' ? 'Time ' : '时长 ') + stage.exitValue + ' s';
    }
    return (lang === 'en' ? 'Water ' : '水量 ') + formatFixed(stage.exitValue, 1) + ' mL';
  }

  function renderAdvancedRecipe(doc, payload) {
    document.getElementById('error-card').hidden = true;
    document.title = lang === 'en' ? `${doc.name} · OpenHOYI Advanced Profile` : `${doc.name} · OpenHOYI 高级曲线配方`;
    setupHero(payload);

    document.getElementById('curve-name').textContent = doc.name;
    const modePill = document.getElementById('curve-mode');
    modePill.textContent = t('adv_mode_pill');
    modePill.classList.add('mode-pill-advanced');

    const hasP = doc.stages.some((s) => s.action === 'pressure_constant' || s.action === 'pressure_follow');
    const hasF = doc.stages.some((s) => s.action === 'flow');
    const hasBloom = doc.stages.some((s) => s.action === 'bloom');
    const metaParts = [lang === 'en'
      ? `${doc.stages.length}-stage advanced profile`
      : `${doc.stages.length} 段高级配方`];
    if (doc.category) metaParts.push(formatAdvancedCategory(doc.category));
    if (hasP && hasF) metaParts.push(t('adv_mix_pf'));
    else if (hasF) metaParts.push(t('adv_mix_f'));
    else if (hasP) metaParts.push(t('adv_mix_p'));
    if (hasBloom) metaParts.push(t('adv_has_bloom'));
    if (doc.requiresScale) metaParts.push(t('adv_need_scale'));
    document.getElementById('curve-meta').textContent = metaParts.join(' · ');

    const targetWeight = doc.finalTargetWeightHundredthsGram > 0 ? doc.finalTargetWeightHundredthsGram : doc.targetHundredthsGram;
    renderKpis([
      { label: t('adv_kpi_temp'), val: String(doc.temperatureC), unit: '°C' },
      { label: t('adv_kpi_weight'), val: targetWeight === 0 ? t('adv_by_stage') : formatFixed(targetWeight, 2), unit: targetWeight === 0 ? '' : 'g' },
      { label: t('adv_kpi_water'), val: String(doc.totalSafetyWaterBudgetMl), unit: 'mL' },
    ]);

    const chartTitle = document.getElementById('chart-title');
    if (chartTitle) chartTitle.textContent = t('chart_title_adv');
    const chartWrap = document.getElementById('chart-wrap');
    chartWrap.hidden = !renderAdvancedChart(doc, document.getElementById('chart-host'), document.getElementById('chart-legend'));

    const stagesHost = document.getElementById('stages-grid');
    stagesHost.textContent = '';
    stagesHost.classList.toggle('single-col', doc.stages.length === 1);
    let flowOrdinal = 0;
    doc.stages.forEach((s, idx) => {
      const chip = el('div', 'stage-chip');
      const bar = el('span', 'stage-bar');
      if (s.action === 'bloom') {
        bar.style.background = COLOR_BLOOM;
      } else if (s.action === 'flow') {
        bar.style.background = ADV_FLOW_SHADES[flowOrdinal++ % ADV_FLOW_SHADES.length];
      } else {
        bar.style.background = COLOR_ADV_PRESSURE;
      }

      const info = el('div', 'stage-info');
      const stageTitle = String(idx + 1).padStart(2, '0') + (s.name ? ` · ${s.name}` : '');
      info.appendChild(el('div', 'stage-main', `${stageTitle} · ${formatAdvancedAction(s)}`));

      const subParts = [formatAdvancedExit(s)];
      if (s.safetyTimeoutSeconds !== null) {
        subParts.push((lang === 'en' ? 'Max ' : '超时 ') + `${s.safetyTimeoutSeconds}s`);
      }
      if (s.safetyWaterMl !== null) {
        subParts.push((lang === 'en' ? 'Limit ' : '限水 ') + `${s.safetyWaterMl} mL`);
      }
      info.appendChild(el('div', 'stage-sub', subParts.join(' · ')));
      chip.append(bar, info);
      stagesHost.appendChild(chip);
    });

    const notes = [];
    if (doc.compensationHundredthsGram !== 0) {
      const sign = doc.compensationHundredthsGram > 0 ? '+' : '';
      notes.push((lang === 'en' ? 'Weight compensation: ' : '重量补偿：') + `${sign}${formatFixed(doc.compensationHundredthsGram, 2)} g`);
    }
    if (doc.requiresScale) {
      notes.push(t('adv_note_scale'));
    }
    notes.push(t('adv_note_hotswitch'));

    const noteEl = document.getElementById('config-note');
    noteEl.textContent = '';
    noteEl.classList.remove('config-note-caution');
    notes.forEach((line) => {
      noteEl.appendChild(el('span', 'note-line', line));
    });
    noteEl.hidden = false;

    document.getElementById('recipe-card').hidden = false;
  }

  function showError(title, body) {
    document.getElementById('import-hero').hidden = true;
    document.getElementById('recipe-card').hidden = true;
    document.getElementById('error-title').textContent = title;
    document.getElementById('error-body').textContent = body;
    document.getElementById('error-card').hidden = false;
  }

  let activePayload = '';
  function loadPayload(payload) {
    activePayload = payload || '';
    if (!activePayload) {
      document.getElementById('import-hero').hidden = true;
      document.getElementById('recipe-card').hidden = true;
      document.getElementById('error-card').hidden = true;
      return;
    }
    try {
      const doc = decodePayload(activePayload);
      if (doc.kind === 'sequence') renderSequence(doc, activePayload);
      else if (doc.kind === 'advanced_curve') renderAdvancedRecipe(doc, activePayload);
      else renderRecipe(doc, activePayload);
    } catch (err) {
      if (err && err.code === 'UNSUPPORTED_VERSION') {
        const body = lang === 'en'
          ? `This recipe uses a newer share format (v${err.foundVersion}), while this page supports up to v${err.maxSupportedVersion}. Refresh this page or update OpenHOYI to import it.`
          : `这条配方使用了较新的分享格式（v${err.foundVersion}），当前页面最高支持 v${err.maxSupportedVersion}。请刷新页面或更新到最新版 OpenHOYI 后再导入。`;
        showError(t('err_ver_t'), body);
      } else {
        showError(t('err_invalid_t'), t('err_invalid_b'));
      }
    }
  }

  function boot() {
    applyLang(lang, false);
    const initial = extractPayloadFromLocation();
    if (initial) loadPayload(initial);

    if (langBtn) {
      langBtn.addEventListener('click', () => {
        applyLang(lang === 'zh' ? 'en' : 'zh', true);
        if (activePayload) loadPayload(activePayload);
      });
    }

    const pasteInput = document.getElementById('paste-input');
    const decodeBtn = document.getElementById('decode-btn');
    const sampleBtns = [document.getElementById('load-sample-btn'), document.getElementById('load-sample-err-btn')];

    if (decodeBtn && pasteInput) {
      decodeBtn.addEventListener('click', () => {
        const extracted = extractPayloadFromInput(pasteInput.value);
        if (!extracted) {
          showError(t('err_invalid_t'), t('err_invalid_b'));
          return;
        }
        window.history.replaceState(null, '', `#${extracted}`);
        loadPayload(extracted);
      });
    }

    sampleBtns.forEach((btn) => {
      if (!btn) return;
      btn.addEventListener('click', () => {
        if (pasteInput) pasteInput.value = `https://boolean93.github.io/openhoyi/curve/#${SAMPLE_V1_PAYLOAD}`;
        window.history.replaceState(null, '', `#${SAMPLE_V1_PAYLOAD}`);
        loadPayload(SAMPLE_V1_PAYLOAD);
      });
    });

    window.addEventListener('hashchange', () => {
      const next = extractPayloadFromLocation();
      if (next) loadPayload(next);
    });
  }

  if (typeof module !== 'undefined' && module.exports) {
    module.exports = {
      decodePayload,
      decodeBase64Url,
      crc16,
      effectiveAdvancedSafetyWaterMl,
      extractPayloadFromInput,
      formatAdvancedAction,
      formatAdvancedExit,
      formatAdvancedCategory,
      renderAdvancedChart,
      renderAdvancedRecipe,
      renderRecipe,
      renderSequence,
      setLang: (next) => { lang = next === 'en' ? 'en' : 'zh'; },
      getLang: () => lang,
      VERSION_V1,
      VERSION_V2,
      VERSION_V3,
      MAX_SUPPORTED_VERSION,
      V3_CATEGORIES,
      V3_ACTIONS,
      V3_EXIT_TYPES,
      SAMPLE_V1_PAYLOAD,
    };
  } else if (hasDom) {
    window.addEventListener('DOMContentLoaded', boot);
  }
})();
