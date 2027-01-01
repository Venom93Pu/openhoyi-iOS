#!/usr/bin/env node
/**
 * Unit & cross-codec verification tests for website/curve/ Share v1/v2/v3 landing page.
 * Run: node --check website/curve/curve.js && node scripts/test_web_curve_v3.mjs
 */

import assert from 'node:assert/strict';
import fs from 'node:fs';
import { createRequire } from 'node:module';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const REPO_ROOT = path.resolve(__dirname, '..');
const CURVE_DIR = path.join(REPO_ROOT, 'website', 'curve');

const require = createRequire(import.meta.url);
const curve = require(path.join(CURVE_DIR, 'curve.js'));

const ACTION_CODES = {
  pressure_constant: 0,
  pressure_follow: 1,
  flow: 2,
  bloom: 3,
};

const EXIT_CODES = {
  weight: 0,
  time: 1,
  water: 2,
};

function u16be(v) {
  return [(v >>> 8) & 0xff, v & 0xff];
}

function i16be(v) {
  const unsigned = v < 0 ? (0x10000 + v) & 0xffff : v & 0xffff;
  return u16be(unsigned);
}

function utf8(str) {
  return Array.from(Buffer.from(str, 'utf8'));
}

function frameAndEncode(bodyBytes) {
  const body = Uint8Array.from(bodyBytes);
  const crc = curve.crc16(body, body.length);
  const framed = new Uint8Array(body.length + 2);
  framed.set(body, 0);
  framed[body.length] = (crc >>> 8) & 0xff;
  framed[body.length + 1] = crc & 0xff;
  return Buffer.from(framed).toString('base64url');
}

function encodeV1Body({
  schema = 3,
  modeCode = 1,
  uuid = null,
  temperatureC = 93,
  targetHundredthsGram = 3600,
  totalWaterLimitMl = 90,
  configuration = {
    pressureLogic: false,
    variableFlowLogic: true,
    firstSegmentFlowMode: true,
    preinfusionSeconds: 6,
    firstDurationSeconds: 10,
    compensationHundredthsGram: -120,
  },
  stages = [
    { target: 25, waterTenthsMl: 200 },
    { target: 20, waterTenthsMl: 400 },
  ],
  name = 'V1 Schema3 Flow',
} = {}) {
  const bytes = [];
  const hasLimit = totalWaterLimitMl !== null;
  const hasUuid = uuid !== null;
  const flags1 =
    (schema & 0x03) |
    ((modeCode & 0x03) << 2) |
    (((stages.length - 1) & 0x03) << 4) |
    (hasLimit ? 0x40 : 0) |
    (hasUuid ? 0x80 : 0);
  bytes.push(1, flags1);
  if (hasUuid) bytes.push(...uuid);
  bytes.push(temperatureC, ...u16be(targetHundredthsGram));
  if (hasLimit) bytes.push(...u16be(totalWaterLimitMl));
  if (schema === 3) {
    const cfgFlags =
      (configuration.pressureLogic ? 0x01 : 0) |
      (configuration.variableFlowLogic ? 0x02 : 0) |
      (configuration.firstSegmentFlowMode ? 0x04 : 0);
    bytes.push(
      cfgFlags,
      configuration.preinfusionSeconds,
      configuration.firstDurationSeconds,
      ...i16be(configuration.compensationHundredthsGram),
    );
  }
  const paddedStages = schema === 3
    ? [...stages, ...Array.from({ length: 4 - stages.length }, () => ({ target: 0, waterTenthsMl: 0 }))]
    : stages;
  for (const st of paddedStages) {
    bytes.push(st.target, ...u16be(st.waterTenthsMl));
  }
  const nameBytes = utf8(name);
  bytes.push(...u16be(nameBytes.length), ...nameBytes);
  return bytes;
}

function encodeV3Body({
  uuid = null,
  categoryIndex = null,
  temperatureC = 93,
  targetHundredthsGram = 3600,
  compensationHundredthsGram = 0,
  stages,
  name,
  flagsOverride = null,
  trailingBytes = [],
}) {
  const bytes = [];
  const hasUuid = uuid !== null;
  const hasCategory = categoryIndex !== null;
  const flags = flagsOverride !== null
    ? flagsOverride
    : (hasUuid ? 0x01 : 0) | (hasCategory ? 0x02 : 0);
  bytes.push(3, flags);
  if (hasUuid) bytes.push(...uuid);
  bytes.push(temperatureC, ...u16be(targetHundredthsGram), ...i16be(compensationHundredthsGram));
  if (hasCategory) bytes.push(categoryIndex);
  bytes.push(stages.length);

  for (const st of stages) {
    const actionCode = typeof st.action === 'number' ? st.action : ACTION_CODES[st.action];
    const exitCode = typeof st.exitType === 'number' ? st.exitType : EXIT_CODES[st.exitType];
    const hasTimeout = st.safetyTimeoutSeconds !== undefined && st.safetyTimeoutSeconds !== null;
    const hasWater = st.safetyWaterMl !== undefined && st.safetyWaterMl !== null;
    const packed =
      (actionCode & 0x07) |
      ((exitCode & 0x07) << 3) |
      (hasTimeout ? 0x40 : 0) |
      (hasWater ? 0x80 : 0);
    bytes.push(packed, st.targetTenths, ...u16be(st.exitValue));
    if (hasTimeout) bytes.push(st.safetyTimeoutSeconds);
    if (hasWater) bytes.push(...u16be(st.safetyWaterMl));
    const stNameBytes = utf8(st.name || '');
    bytes.push(stNameBytes.length, ...stNameBytes);
  }

  const nameBytes = utf8(name);
  bytes.push(...u16be(nameBytes.length), ...nameBytes, ...trailingBytes);
  return bytes;
}

// Lightweight DOM mock for testing renderAdvancedChart / renderAdvancedRecipe in Node
function installMockDom() {
  class FakeClassList {
    constructor() { this.set = new Set(); }
    add(c) { this.set.add(c); }
    remove(c) { this.set.delete(c); }
    contains(c) { return this.set.has(c); }
    toggle(c, force) {
      if (force === undefined) {
        if (this.set.has(c)) this.set.delete(c);
        else this.set.add(c);
      } else if (force) {
        this.set.add(c);
      } else {
        this.set.delete(c);
      }
    }
  }

  class FakeNode {
    constructor(tag, text = '') {
      this.tagName = tag;
      this.attributes = {};
      this.children = [];
      this.style = {};
      this.classList = new FakeClassList();
      this.hidden = false;
      this._text = text;
      this.onclick = null;
      this.href = '';
    }
    set className(val) {
      this.classList = new FakeClassList();
      String(val || '').split(/\s+/).filter(Boolean).forEach((c) => this.classList.add(c));
    }
    get className() {
      return Array.from(this.classList.set).join(' ');
    }
    set textContent(val) {
      this._text = String(val ?? '');
      this.children = [];
    }
    get textContent() {
      if (this.children.length === 0) return this._text;
      return this.children.map((c) => c.textContent).join('');
    }
    setAttribute(k, v) { this.attributes[k] = String(v); }
    getAttribute(k) { return this.attributes[k]; }
    appendChild(child) { this.children.push(child); return child; }
    append(...nodes) { nodes.forEach((n) => this.appendChild(n)); }
    findAll(predicate, out = []) {
      if (predicate(this)) out.push(this);
      for (const c of this.children) c.findAll(predicate, out);
      return out;
    }
  }

  const byId = new Map();
  const ids = [
    'import-hero', 'hero-eyebrow', 'hero-title', 'wx-steps', 'open-app-btn',
    'copy-link-btn', 'copy-deep-btn', 'recipe-card', 'curve-name', 'curve-meta',
    'curve-mode', 'curve-kpis', 'chart-wrap', 'chart-title', 'chart-legend',
    'chart-host', 'stages-grid', 'config-note', 'error-card', 'error-title', 'error-body',
  ];
  for (const id of ids) byId.set(id, new FakeNode('div'));

  const fakeDoc = {
    title: '',
    documentElement: new FakeNode('html'),
    getElementById: (id) => byId.get(id) || null,
    createElement: (tag) => new FakeNode(tag),
    createElementNS: (_ns, tag) => new FakeNode(tag),
    createTextNode: (text) => new FakeNode('#text', text),
  };

  const prevDoc = globalThis.document;
  const prevWin = globalThis.window;
  let replacedNav = false;
  globalThis.document = fakeDoc;
  globalThis.window = { location: { href: 'https://example.invalid/curve/#test' } };
  if (typeof globalThis.navigator === 'undefined') {
    globalThis.navigator = { userAgent: 'Mozilla/5.0 Safari' };
    replacedNav = true;
  }

  return {
    doc: fakeDoc,
    byId,
    restore() {
      globalThis.document = prevDoc;
      globalThis.window = prevWin;
      if (replacedNav) delete globalThis.navigator;
    },
  };
}

let passed = 0;
function test(name, fn) {
  fn();
  passed += 1;
  console.log(`  PASS  ${name}`);
}

console.log('Running website/curve Share v1/v2/v3 verification suite...');

test('exports VERSION_V1..V3 and MAX_SUPPORTED_VERSION = 3', () => {
  assert.equal(curve.VERSION_V1, 1);
  assert.equal(curve.VERSION_V2, 2);
  assert.equal(curve.VERSION_V3, 3);
  assert.equal(curve.MAX_SUPPORTED_VERSION, 3);
  assert.deepEqual(curve.V3_CATEGORIES, ['深烘', '中烘', '浅烘', '超萃']);
  assert.deepEqual(curve.V3_ACTIONS, ['pressure_constant', 'pressure_follow', 'flow', 'bloom']);
  assert.deepEqual(curve.V3_EXIT_TYPES, ['weight', 'time', 'water']);
});

test('v1 backward compatibility: SAMPLE_V1_PAYLOAD and schema 1 decodes cleanly', () => {
  const doc = curve.decodePayload(curve.SAMPLE_V1_PAYLOAD);
  assert.equal(doc.kind, 'curve');
  assert.equal(doc.version, 1);
  assert.equal(doc.schema, 3);
  assert.equal(doc.temperatureC, 93);
  assert.equal(doc.targetHundredthsGram, 4000);
  assert.equal(doc.totalWaterLimitMl, 110);
  assert.equal(doc.stages.length, 4);
  assert.equal(doc.name, '浅烘花香 · 变流渐降');
  assert.equal(doc.configuration.preinfusionSeconds, 4);
  assert.equal(doc.configuration.firstDurationSeconds, 6);

  const s1Payload = frameAndEncode(encodeV1Body({
    schema: 1,
    modeCode: 0,
    temperatureC: 92,
    targetHundredthsGram: 3600,
    totalWaterLimitMl: null,
    configuration: null,
    stages: [
      { target: 30, waterTenthsMl: 200 },
      { target: 90, waterTenthsMl: 500 },
    ],
    name: 'Classic S1',
  }));
  const s1Doc = curve.decodePayload(s1Payload);
  assert.equal(s1Doc.kind, 'curve');
  assert.equal(s1Doc.version, 1);
  assert.equal(s1Doc.schema, 1);
  assert.equal(s1Doc.controlMode, 'pressure');
  assert.equal(s1Doc.totalWaterLimitMl, null);
  assert.equal(s1Doc.configuration, null);
  assert.equal(s1Doc.stages.length, 2);
});

test('v1 backward compatibility: schema 3 with UUID, preinfusion, negative compensation', () => {
  const uuid = Array.from({ length: 16 }, (_, i) => i + 1);
  const payload = frameAndEncode(encodeV1Body({ uuid }));
  const doc = curve.decodePayload(payload);
  assert.equal(doc.kind, 'curve');
  assert.equal(doc.version, 1);
  assert.equal(doc.schema, 3);
  assert.equal(doc.controlMode, 'flow');
  assert.equal(doc.temperatureC, 93);
  assert.equal(doc.targetHundredthsGram, 3600);
  assert.equal(doc.totalWaterLimitMl, 90);
  assert.equal(doc.configuration.variableFlowLogic, true);
  assert.equal(doc.configuration.firstSegmentFlowMode, true);
  assert.equal(doc.configuration.preinfusionSeconds, 6);
  assert.equal(doc.configuration.firstDurationSeconds, 10);
  assert.equal(doc.configuration.compensationHundredthsGram, -120);
  assert.equal(doc.stages.length, 2);
  assert.equal(doc.name, 'V1 Schema3 Flow');
});

test('v2 backward compatibility: auto-pour and custom-group sequences decode cleanly', () => {
  const apName = utf8('三段自动手冲');
  const apBody = [
    2, 0x00, ...u16be(0), ...u16be(apName.length), ...apName,
    0x07, // has firstPourMl, firstCycleSeconds, laterTemperatureC
    4, 60, 45, 35, 30, 35, 93, 88, 3, ...u16be(150),
  ];
  const apDoc = curve.decodePayload(frameAndEncode(apBody));
  assert.equal(apDoc.kind, 'sequence');
  assert.equal(apDoc.version, 2);
  assert.equal(apDoc.mode, 'auto-pour');
  assert.equal(apDoc.name, '三段自动手冲');
  assert.equal(apDoc.autoPour.pours, 4);
  assert.equal(apDoc.autoPour.firstPourMl, 45);
  assert.equal(apDoc.autoPour.laterTemperatureC, 88);
  assert.equal(apDoc.autoPour.doseTenthsGram, 150);

  const grpName = utf8('混合多曲线编排');
  const st0Name = utf8('润湿');
  const st1Name = utf8('主体');
  const embeddedV1 = encodeV1Body({
    schema: 2,
    modeCode: 0,
    temperatureC: 92,
    targetHundredthsGram: 0,
    totalWaterLimitMl: 45,
    stages: [{ target: 20, waterTenthsMl: 450 }],
    name: '预润',
  });
  const grpBody = [
    2, 0x01, ...u16be(24000), ...u16be(grpName.length), ...grpName,
    2, 2,
    1, 15, ...u16be(st0Name.length), ...st0Name, ...u16be(embeddedV1.length), ...embeddedV1,
    2, 10, ...u16be(st1Name.length), ...st1Name, ...u16be(embeddedV1.length), ...embeddedV1,
  ];
  const grpDoc = curve.decodePayload(frameAndEncode(grpBody));
  assert.equal(grpDoc.kind, 'sequence');
  assert.equal(grpDoc.version, 2);
  assert.equal(grpDoc.mode, 'custom-group');
  assert.equal(grpDoc.name, '混合多曲线编排');
  assert.equal(grpDoc.customGroup.groupRepeatCount, 2);
  assert.equal(grpDoc.customGroup.steps.length, 2);
  assert.equal(grpDoc.customGroup.steps[0].stepName, '润湿');
  assert.equal(grpDoc.customGroup.steps[0].curve.name, '预润');
});

test('v2 custom-group rejects embedded v3 advanced curve body', () => {
  const grpName = utf8('非法嵌套');
  const stName = utf8('步1');
  const embeddedV3 = encodeV3Body({
    stages: [{ name: '主萃', action: 'pressure_constant', targetTenths: 90, exitType: 'time', exitValue: 25 }],
    name: '单段',
  });
  const badGrpBody = [
    2, 0x01, ...u16be(0), ...u16be(grpName.length), ...grpName,
    1, 1,
    1, 5, ...u16be(stName.length), ...stName, ...u16be(embeddedV3.length), ...embeddedV3,
  ];
  assert.throws(() => curve.decodePayload(frameAndEncode(badGrpBody)), /Invalid v1 version/);
});

test('v3 decoding: 1-stage minimal (no UUID, no category, time exit)', () => {
  const payload = frameAndEncode(encodeV3Body({
    temperatureC: 92,
    targetHundredthsGram: 0,
    compensationHundredthsGram: 0,
    stages: [
      { name: 'Steady 9 bar', action: 'pressure_constant', targetTenths: 90, exitType: 'time', exitValue: 28 },
    ],
    name: 'Single Stage Flat 9',
  }));
  const doc = curve.decodePayload(payload);
  assert.equal(doc.kind, 'advanced_curve');
  assert.equal(doc.version, 3);
  assert.equal(doc.schema, 4);
  assert.equal(doc.name, 'Single Stage Flat 9');
  assert.equal(doc.category, null);
  assert.equal(doc.temperatureC, 92);
  assert.equal(doc.targetHundredthsGram, 0);
  assert.equal(doc.compensationHundredthsGram, 0);
  assert.equal(doc.requiresScale, false);
  assert.equal(doc.finalTargetWeightHundredthsGram, 0);
  // time exit: round(28 * 2.5 + 15) = 85 mL
  assert.equal(doc.totalSafetyWaterBudgetMl, 85);
  assert.equal(doc.stages.length, 1);
  assert.deepEqual(doc.stages[0], {
    name: 'Steady 9 bar',
    action: 'pressure_constant',
    targetTenths: 90,
    exitType: 'time',
    exitValue: 28,
    safetyTimeoutSeconds: null,
    safetyWaterMl: null,
  });
});

test('v3 decoding: upstream PR #386 3-stage golden wire vector matches byte-for-byte', () => {
  const advName = utf8('五段液重优先');
  const st0Name = utf8('润粉');
  const st1Name = utf8('闷蒸');
  const st2Name = utf8('主萃');
  const advBody = [
    3, 0x02, 94, 0x0f, 0xa0, 0x00, 0x78, 2, 3,
    (2 | (2 << 3) | 0x40 | 0x80), 30, 0x00, 0xc8, 20, 0x00, 0x1e, st0Name.length, ...st0Name,
    (3 | (1 << 3)), 0, 0x00, 0x12, st1Name.length, ...st1Name,
    (1 | (0 << 3)), 85, 0x0f, 0xa0, st2Name.length, ...st2Name,
    ...u16be(advName.length), ...advName,
  ];
  const doc = curve.decodePayload(frameAndEncode(advBody));
  assert.equal(doc.kind, 'advanced_curve');
  assert.equal(doc.version, 3);
  assert.equal(doc.schema, 4);
  assert.equal(doc.name, '五段液重优先');
  assert.equal(doc.category, '浅烘');
  assert.equal(doc.temperatureC, 94);
  assert.equal(doc.compensationHundredthsGram, 120);
  assert.equal(doc.requiresScale, true);
  assert.equal(doc.finalTargetWeightHundredthsGram, 4000);
  assert.equal(doc.stages.length, 3);
  assert.equal(doc.stages[0].action, 'flow');
  assert.equal(doc.stages[0].safetyTimeoutSeconds, 20);
  assert.equal(doc.stages[0].safetyWaterMl, 30);
  assert.equal(doc.stages[1].action, 'bloom');
  assert.equal(doc.stages[1].exitValue, 18);
  assert.equal(doc.stages[2].action, 'pressure_follow');
  // safety water: st0 override 30 + bloom 15 + weight(4000, prev=0 -> round(40*1.8+28)=100) = 145
  assert.equal(doc.totalSafetyWaterBudgetMl, 145);
});

test('v3 decoding: 6-stage mixed + bloom + UUID + category + negative compensation + overrides', () => {
  const uuid = [0x12, 0x34, 0x56, 0x78, 0x9a, 0xbc, 0x4d, 0xef, 0x80, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77];
  const stages = [
    { name: '首滴预浸', action: 'pressure_constant', targetTenths: 20, exitType: 'weight', exitValue: 150 },
    { name: '快速润粉', action: 'flow', targetTenths: 30, exitType: 'water', exitValue: 200, safetyTimeoutSeconds: 25, safetyWaterMl: 35 },
    { name: '停泵闷蒸', action: 'bloom', targetTenths: 0, exitType: 'time', exitValue: 18 },
    { name: '跟随主萃', action: 'pressure_follow', targetTenths: 85, exitType: 'weight', exitValue: 2400 },
    { name: '中段降压', action: 'pressure_constant', targetTenths: 60, exitType: 'weight', exitValue: 3400 },
    { name: '轻柔收尾', action: 'flow', targetTenths: 15, exitType: 'weight', exitValue: 4200, safetyTimeoutSeconds: 60, safetyWaterMl: 80 },
  ];
  const payload = frameAndEncode(encodeV3Body({
    uuid,
    categoryIndex: 1, // 中烘
    temperatureC: 93,
    targetHundredthsGram: 4200,
    compensationHundredthsGram: -150,
    stages,
    name: '六段混搭含闷蒸',
  }));
  assert.ok(payload.length <= 2048);

  const doc = curve.decodePayload(payload);
  assert.equal(doc.kind, 'advanced_curve');
  assert.equal(doc.version, 3);
  assert.equal(doc.schema, 4);
  assert.equal(doc.name, '六段混搭含闷蒸');
  assert.equal(doc.category, '中烘');
  assert.equal(doc.temperatureC, 93);
  assert.equal(doc.targetHundredthsGram, 4200);
  assert.equal(doc.compensationHundredthsGram, -150);
  assert.equal(doc.requiresScale, true);
  assert.equal(doc.finalTargetWeightHundredthsGram, 4200);
  assert.equal(doc.stages.length, 6);
  assert.equal(doc.stages[0].action, 'pressure_constant');
  assert.equal(doc.stages[0].exitValue, 150);
  assert.equal(doc.stages[1].safetyTimeoutSeconds, 25);
  assert.equal(doc.stages[1].safetyWaterMl, 35);
  assert.equal(doc.stages[2].action, 'bloom');
  assert.equal(doc.stages[2].targetTenths, 0);
  assert.equal(doc.stages[3].action, 'pressure_follow');
  assert.equal(doc.stages[5].safetyTimeoutSeconds, 60);
  assert.equal(doc.stages[5].safetyWaterMl, 80);

  // Expected safety water:
  // s0 first-drop <=200 -> 30
  // s1 override -> 35
  // s2 bloom -> 15
  // s3 weight 2400, prev 150 -> delta=22.5g, 22.5*1.8+15 = 55.5 -> 56
  // s4 weight 3400, prev 2400 -> delta=10.0g, 10*1.8+15 = 33
  // s5 override -> 80
  // Total = 30 + 35 + 15 + 56 + 33 + 80 = 249
  assert.equal(doc.totalSafetyWaterBudgetMl, 249);
});

test('v3 decoding: 20-stage maximum fits QR budget and decodes 1:1', () => {
  const stages = [];
  for (let i = 0; i < 20; i++) {
    if (i === 1) {
      stages.push({ name: `Bloom ${i + 1}`, action: 'bloom', targetTenths: 0, exitType: 'time', exitValue: 12 });
    } else if (i % 4 === 0) {
      stages.push({ name: `Step ${i + 1}`, action: 'pressure_constant', targetTenths: 80, exitType: 'weight', exitValue: (i + 1) * 200 });
    } else if (i % 4 === 1) {
      stages.push({ name: `Step ${i + 1}`, action: 'pressure_follow', targetTenths: 70, exitType: 'time', exitValue: 5 });
    } else if (i % 4 === 2) {
      stages.push({ name: `Step ${i + 1}`, action: 'flow', targetTenths: 22, exitType: 'water', exitValue: 120 });
    } else {
      stages.push({ name: `Step ${i + 1}`, action: 'flow', targetTenths: 18, exitType: 'weight', exitValue: (i + 1) * 200 });
    }
  }
  const payload = frameAndEncode(encodeV3Body({
    categoryIndex: 3, // 超萃
    temperatureC: 94,
    targetHundredthsGram: 4000,
    compensationHundredthsGram: 50,
    stages,
    name: 'Max 20-Stage Profile',
  }));
  assert.ok(payload.length <= 2048, `20-stage payload ${payload.length} exceeded 2048 QR limit`);

  const doc = curve.decodePayload(payload);
  assert.equal(doc.kind, 'advanced_curve');
  assert.equal(doc.version, 3);
  assert.equal(doc.category, '超萃');
  assert.equal(doc.stages.length, 20);
  assert.equal(doc.finalTargetWeightHundredthsGram, 4000);
  assert.equal(doc.requiresScale, true);
  assert.ok(doc.totalSafetyWaterBudgetMl >= 30 && doc.totalSafetyWaterBudgetMl <= 800);
  for (let i = 0; i < 20; i++) {
    assert.equal(doc.stages[i].name, stages[i].name);
    assert.equal(doc.stages[i].action, stages[i].action);
    assert.equal(doc.stages[i].targetTenths, stages[i].targetTenths);
    assert.equal(doc.stages[i].exitType, stages[i].exitType);
    assert.equal(doc.stages[i].exitValue, stages[i].exitValue);
  }
});

test('framing invariant: valid-CRC v4 throws UNSUPPORTED_VERSION(4, 3)', () => {
  const payload = frameAndEncode([4, 0x00, 0x01, 0x02]);
  let caught = null;
  try {
    curve.decodePayload(payload);
  } catch (err) {
    caught = err;
  }
  assert.ok(caught, 'Expected v4 payload to throw');
  assert.equal(caught.code, 'UNSUPPORTED_VERSION');
  assert.equal(caught.foundVersion, 4);
  assert.equal(caught.maxSupportedVersion, 3);
});

test('framing invariant: corrupted-CRC v4 rejects CRC BEFORE version check', () => {
  const body = Uint8Array.from([4, 0x00, 0x01, 0x02]);
  const crc = curve.crc16(body, body.length) ^ 0x00ff;
  const corrupted = Buffer.from([...body, (crc >>> 8) & 0xff, crc & 0xff]).toString('base64url');
  let caught = null;
  try {
    curve.decodePayload(corrupted);
  } catch (err) {
    caught = err;
  }
  assert.ok(caught, 'Expected corrupted v4 payload to throw');
  assert.notEqual(caught.code, 'UNSUPPORTED_VERSION');
  assert.match(caught.message, /CRC/i);
});

test('framing invariant: valid-CRC v0 rejects without UNSUPPORTED_VERSION', () => {
  const payload = frameAndEncode([0, 0x01, 0x02, 0x03]);
  let caught = null;
  try {
    curve.decodePayload(payload);
  } catch (err) {
    caught = err;
  }
  assert.ok(caught);
  assert.notEqual(caught.code, 'UNSUPPORTED_VERSION');
});

test('corrupted-CRC v3 and trailing-byte v3 payloads are rejected', () => {
  const body = encodeV3Body({
    stages: [{ name: 'A', action: 'pressure_constant', targetTenths: 90, exitType: 'time', exitValue: 20 }],
    name: 'Valid Base',
  });
  const crc = curve.crc16(Uint8Array.from(body), body.length);
  const badCrc = Buffer.from([...body, ((crc >>> 8) ^ 0x01) & 0xff, crc & 0xff]).toString('base64url');
  assert.throws(() => curve.decodePayload(badCrc), /CRC/i);

  const withTrailing = frameAndEncode(encodeV3Body({
    stages: [{ name: 'A', action: 'pressure_constant', targetTenths: 90, exitType: 'time', exitValue: 20 }],
    name: 'With Trailing',
    trailingBytes: [0x00],
  }));
  assert.throws(() => curve.decodePayload(withTrailing), /trailing bytes/i);
});

test('v3 semantic validation rejects invalid flags, ranges, bloom, and non-monotonic weights', () => {
  const validStage = { name: 'Main', action: 'pressure_constant', targetTenths: 90, exitType: 'time', exitValue: 20 };

  // Unknown flag bits
  assert.throws(() => curve.decodePayload(frameAndEncode(encodeV3Body({
    flagsOverride: 0x04, stages: [validStage], name: 'Bad Flags',
  }))), /flag/i);

  // Invalid category index
  assert.throws(() => curve.decodePayload(frameAndEncode(encodeV3Body({
    categoryIndex: 4, stages: [validStage], name: 'Bad Cat',
  }))), /category/i);

  // 0 stages
  assert.throws(() => curve.decodePayload(frameAndEncode(encodeV3Body({
    stages: [], name: 'Zero Stages',
  }))), /stage count/i);

  // 21 stages
  const tooMany = Array.from({ length: 21 }, (_, i) => ({
    name: `S${i}`, action: 'pressure_constant', targetTenths: 90, exitType: 'time', exitValue: 5,
  }));
  assert.throws(() => curve.decodePayload(frameAndEncode(encodeV3Body({
    stages: tooMany, name: '21 Stages',
  }))), /stage count/i);

  // Bloom with non-zero target
  assert.throws(() => curve.decodePayload(frameAndEncode(encodeV3Body({
    stages: [{ name: 'Bloom', action: 'bloom', targetTenths: 10, exitType: 'time', exitValue: 15 }],
    name: 'Bad Bloom Target',
  }))), /bloom/i);

  // Bloom with weight exit
  assert.throws(() => curve.decodePayload(frameAndEncode(encodeV3Body({
    stages: [{ name: 'Bloom', action: 'bloom', targetTenths: 0, exitType: 'weight', exitValue: 200 }],
    name: 'Bad Bloom Exit',
  }))), /bloom/i);

  // Non-increasing weights
  assert.throws(() => curve.decodePayload(frameAndEncode(encodeV3Body({
    stages: [
      { name: 'S1', action: 'pressure_constant', targetTenths: 90, exitType: 'weight', exitValue: 2000 },
      { name: 'S2', action: 'flow', targetTenths: 20, exitType: 'weight', exitValue: 2000 },
    ],
    name: 'Equal Weights',
  }))), /strictly increasing/i);

  // Compensation >= final weight
  assert.throws(() => curve.decodePayload(frameAndEncode(encodeV3Body({
    targetHundredthsGram: 3600,
    compensationHundredthsGram: 3600,
    stages: [{ name: 'S1', action: 'pressure_constant', targetTenths: 90, exitType: 'weight', exitValue: 3600 }],
    name: 'Bad Comp',
  }))), /Compensation/i);

  // Temperature out of range
  assert.throws(() => curve.decodePayload(frameAndEncode(encodeV3Body({
    temperatureC: 74, stages: [validStage], name: 'Cold',
  }))), /Temperature/i);
});

test('extractPayloadFromInput handles upstream URL, openhoyi:// deep link, and bare token', () => {
  const token = frameAndEncode(encodeV3Body({
    stages: [{ name: 'Main', action: 'pressure_constant', targetTenths: 90, exitType: 'time', exitValue: 25 }],
    name: 'Link Test',
  }));
  assert.equal(curve.extractPayloadFromInput(`https://boolean93.github.io/openhoyi/curve/#${token}`), token);
  assert.equal(curve.extractPayloadFromInput(`openhoyi://curve#${token}`), token);
  assert.equal(curve.extractPayloadFromInput(`https://example.invalid/curve/?d=${token}`), token);
  assert.equal(curve.extractPayloadFromInput(`\u200B ${token} \uFEFF`), token);
});

test('DOM rendering: renderAdvancedChart + renderAdvancedRecipe (zh & en, 1/6/20 stages) & v1 reset', () => {
  const env = installMockDom();
  try {
    const sixStagePayload = frameAndEncode(encodeV3Body({
      categoryIndex: 2, // 浅烘 -> Light Roast
      temperatureC: 94,
      targetHundredthsGram: 4200,
      compensationHundredthsGram: -100,
      stages: [
        { name: 'Prewet', action: 'pressure_constant', targetTenths: 20, exitType: 'weight', exitValue: 150 },
        { name: 'Fill', action: 'flow', targetTenths: 30, exitType: 'water', exitValue: 200, safetyTimeoutSeconds: 20, safetyWaterMl: 35 },
        { name: 'Bloom', action: 'bloom', targetTenths: 0, exitType: 'time', exitValue: 18 },
        { name: 'Follow', action: 'pressure_follow', targetTenths: 85, exitType: 'weight', exitValue: 2500 },
        { name: 'Taper', action: 'pressure_constant', targetTenths: 60, exitType: 'weight', exitValue: 3400 },
        { name: 'Finish', action: 'flow', targetTenths: 15, exitType: 'weight', exitValue: 4200 },
      ],
      name: 'Six Stage Mixed',
    }));
    const sixDoc = curve.decodePayload(sixStagePayload);

    // Render in zh
    curve.setLang('zh');
    curve.renderAdvancedRecipe(sixDoc, sixStagePayload);
    assert.equal(env.byId.get('recipe-card').hidden, false);
    assert.equal(env.byId.get('curve-mode').classList.contains('mode-pill-advanced'), true);
    assert.equal(env.byId.get('curve-mode').textContent, '高级 · 液重优先');
    assert.equal(env.byId.get('curve-kpis').children.length, 3);
    assert.equal(env.byId.get('stages-grid').children.length, 6);
    assert.equal(env.byId.get('stages-grid').classList.contains('single-col'), false);

    const svgZh = env.byId.get('chart-host').children[0];
    assert.equal(svgZh.tagName, 'svg');
    assert.equal(svgZh.getAttribute('viewBox'), '0 0 320 100');
    const linesZh = svgZh.findAll((n) => n.tagName === 'line');
    assert.ok(linesZh.some((l) => l.getAttribute('stroke-dasharray') === '4 2.5'), 'Expected pressure_follow dashed line');
    assert.ok(linesZh.some((l) => l.getAttribute('stroke-dasharray') === '3 3'), 'Expected bloom dashed baseline');
    const circlesZh = svgZh.findAll((n) => n.tagName === 'circle');
    assert.equal(circlesZh.length, 5, '5 non-bloom stages should have dots when stages <= 12');

    // Render in en and verify zero Chinese leakage
    curve.setLang('en');
    curve.renderAdvancedRecipe(sixDoc, sixStagePayload);
    assert.equal(env.byId.get('curve-mode').textContent, 'Advanced · Weight-First');
    const renderedEnText = [
      env.byId.get('curve-meta').textContent,
      env.byId.get('curve-kpis').textContent,
      env.byId.get('chart-title').textContent,
      env.byId.get('chart-legend').textContent,
      env.byId.get('chart-host').textContent,
      env.byId.get('stages-grid').textContent,
      env.byId.get('config-note').textContent,
    ].join('\n');
    assert.ok(!/[\u4e00-\u9fff]/.test(renderedEnText), `Unexpected CJK character in English rendering:\n${renderedEnText}`);
    assert.match(env.byId.get('curve-meta').textContent, /Light Roast/);
    assert.match(env.byId.get('config-note').textContent, /-1 g/);

    // Render 20-stage profile: verify 20 chips, no dots (>12), thinned indices
    const twentyStages = Array.from({ length: 20 }, (_, i) => ({
      name: `S${i + 1}`,
      action: i % 2 === 0 ? 'pressure_constant' : 'flow',
      targetTenths: i % 2 === 0 ? 80 : 20,
      exitType: 'time',
      exitValue: 4,
    }));
    const twentyPayload = frameAndEncode(encodeV3Body({
      targetHundredthsGram: 0,
      stages: twentyStages,
      name: 'Twenty Stages',
    }));
    const twentyDoc = curve.decodePayload(twentyPayload);
    curve.renderAdvancedRecipe(twentyDoc, twentyPayload);
    assert.equal(env.byId.get('stages-grid').children.length, 20);
    assert.match(env.byId.get('curve-kpis').textContent, /By Stage/);
    const svg20 = env.byId.get('chart-host').children[0];
    assert.equal(svg20.findAll((n) => n.tagName === 'circle').length, 0, 'No circles when > 12 stages');
    const texts20 = svg20.findAll((n) => n.tagName === 'text').map((n) => n.textContent);
    assert.ok(texts20.includes('01') && texts20.includes('20'));
    assert.ok(!texts20.includes('02'), 'Even indices before 20 should be thinned when > 10 stages');

    // Render 1-stage profile -> single-col class set, then switch to v1 -> mode-pill-advanced cleared
    const oneStagePayload = frameAndEncode(encodeV3Body({
      stages: [{ name: 'Only', action: 'pressure_constant', targetTenths: 90, exitType: 'time', exitValue: 25 }],
      name: 'One Stage',
    }));
    curve.renderAdvancedRecipe(curve.decodePayload(oneStagePayload), oneStagePayload);
    assert.equal(env.byId.get('stages-grid').classList.contains('single-col'), true);

    const v1Doc = curve.decodePayload(curve.SAMPLE_V1_PAYLOAD);
    curve.renderRecipe(v1Doc, curve.SAMPLE_V1_PAYLOAD);
    assert.equal(env.byId.get('curve-mode').classList.contains('mode-pill-advanced'), false);
    assert.equal(env.byId.get('stages-grid').classList.contains('single-col'), false);
  } finally {
    env.restore();
  }
});

test('static hygiene: zero RUM/analytics/tracking and zero debug tokens in website/curve/*', () => {
  const files = ['curve.js', 'curve.css', 'index.html'];
  const forbidden = [
    /\bOpenHoyiAnalytics\b/i,
    /\btrackRecipeImported\b/i,
    /\bsendBeacon\b/i,
    /\bgoogle-analytics\b/i,
    /\bgtag\s*\(/i,
    /\btdem\b/i,
    /\bOBSERVE\b/,
    /待验证/,
  ];
  for (const name of files) {
    const content = fs.readFileSync(path.join(CURVE_DIR, name), 'utf8');
    for (const pattern of forbidden) {
      assert.ok(!pattern.test(content), `Forbidden token ${pattern} found in website/curve/${name}`);
    }
  }
});

console.log(`\nAll ${passed} tests passed.`);
