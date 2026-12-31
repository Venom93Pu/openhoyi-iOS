(() => {
  'use strict';

  const VERSION_V1 = 1;
  const VERSION_V2 = 2;
  const MAX_SUPPORTED_VERSION = 2;
  const SVG_NS = 'http://www.w3.org/2000/svg';
  const MAX_PAYLOAD_CHARS = 2048;
  const MAX_NAME_BYTES = 300;
  const MIN_SETTLE_SECONDS = 4;
  const HIGH_PRESSURE_WARNING_TENTHS_BAR = 20;
  const SAMPLE_V1_PAYLOAD = 'AXddD6AAbgIEBgAAHgD6GgFeFAEsDgDIABzmtYXng5joirHpppkgwrcg5Y-Y5rWB5riQ6ZmNln0';

  // Theme sync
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
      dl_sub: 'v0.7.1 · 原生 iPad / iPhone 客户端 · 零追踪 · 免费 Apple ID 可安装',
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
      rest: '停顿',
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
      dl_sub: 'v0.7.1 · Native iPad & iPhone App · Zero Tracking · Free Apple ID Ready',
      dl_btn: 'Get IPA ↗',
      foot_privacy: 'Recipe data stays exclusively in the local URL fragment (#) and is decoded offline in-browser. <a href="https://github.com/Venom93Pu/openhoyi-iOS" rel="noopener">Venom93Pu/openhoyi-iOS</a> (GPL-2.0) is compatible with upstream <a href="https://github.com/boolean93/openhoyi" rel="noopener">boolean93/openhoyi</a>.',
      hero_eyebrow_std: 'OPENHOYI · iOS / iPadOS',
      hero_title_std: 'Launch OpenHOYI directly to preview & confirm import',
      hero_eyebrow_wx: 'In-App Browser Blocked App Launch',
      hero_title_wx: 'Tap "···" → Open in Safari to launch OpenHOYI',
      err_invalid_t: 'Invalid or Corrupted Recipe Link',
      err_invalid_b: 'Could not decode this recipe link or checksum failed. Check the full link or load the sample curve below.',
      err_ver_t: 'Newer Protocol Version',
      pressure: 'Pressure',
      flow: 'Flow',
      rest: 'Rest',
    },
  };

  let lang = 'zh';
  try { if (localStorage.getItem('openhoyi_site_lang') === 'en') lang = 'en'; } catch (_) {}
  if (new URLSearchParams(window.location.search).get('lang') === 'en') lang = 'en';

  const langBtn = document.getElementById('lang-toggle');
  function t(key) { return (STR[lang] && STR[lang][key]) || STR.zh[key] || key; }
  function applyLang(next, persist) {
    lang = next === 'en' ? 'en' : 'zh';
    document.documentElement.lang = lang === 'en' ? 'en' : 'zh-CN';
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
  // CRC-16/CCITT-FALSE & V1/V2 Binary Decoder (Byte-Compatible with Swift)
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
    if (!input || input.length > MAX_PAYLOAD_CHARS || !/^[A-Za-z0-9_-]+$/.test(input)) {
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

  function decodePayload(payload) {
    const bytes = decodeBase64Url(payload.trim());
    if (bytes.length < 4) throw new Error('Too short');
    const limit = bytes.length - 2;
    const expectedCrc = ((bytes[limit] << 8) | bytes[limit + 1]) & 0xffff;
    if (expectedCrc !== crc16(bytes, limit)) throw new Error('CRC mismatch');
    const version = bytes[0];
    if (version > MAX_SUPPORTED_VERSION) {
      const err = new Error('Unsupported version');
      err.code = 'UNSUPPORTED_VERSION';
      err.foundVersion = version;
      throw err;
    }
    if (version === VERSION_V1) return decodeV1Body(bytes, 0, limit);
    if (version === VERSION_V2) return decodeV2Body(bytes, 0, limit);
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
    document.getElementById('curve-mode').textContent =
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
      const info = el('div');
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
    document.getElementById('curve-mode').textContent = doc.mode === 'auto-pour'
      ? (lang === 'en' ? 'Auto Pour-Over' : '自动手冲')
      : (lang === 'en' ? 'Sequence Group' : '多曲线编排');

    const stagesHost = document.getElementById('stages-grid');
    stagesHost.textContent = '';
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
        const info = el('div');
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
        const info = el('div');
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
      else renderRecipe(doc, activePayload);
    } catch (err) {
      if (err && err.code === 'UNSUPPORTED_VERSION') {
        showError(t('err_ver_t'), `Protocol v${err.foundVersion} > supported v${MAX_SUPPORTED_VERSION}.`);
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

  window.addEventListener('DOMContentLoaded', boot);
})();
