#!/usr/bin/env node
/*
 * WhaTap → Microsoft Teams 서버 리소스 현황 보고
 * ------------------------------------------------------------
 * 버전   : 1.1.0  (2026-12-18)
 * 대상   : 사내 설치형 와탭 콘솔 (예: http://<콘솔 IP>:8080) — 리눅스 6대 에이전트 수치
 * 실행   : node WhaTap_TeamsReport_v1.1.0.js [옵션]
 * 옵션   :
 *   --check       설정 검사 + 콘솔 접속 확인만 (Teams 전송 안 함)
 *   --dry-run     Teams로 보내지 않고 카드 JSON만 출력
 *   --dump        와탭 API 원본 응답을 dump/ 폴더에 저장 (필드 확인용)
 *   --test-teams  와탭 조회 없이 Teams 테스트 카드만 전송
 *   --config 경로 설정 파일 지정 (기본: 같은 폴더 whatap_config.json)
 * 필요   : Node.js 18 이상 (외부 패키지 없음)
 *
 * 직접입력: whatap_config.json 의 "<<직접입력: ...>>" 값을 모두 바꿔야 실행된다.
 *          (콘솔 IP, API 토큰, Teams 워크플로 URL 등 — README "직접 입력할 값" 표 참고)
 *
 * 데이터 : GET {apiBase}{apiPaths.sm}  기본 /open/json/sm  (서버 모니터링 상세)
 *          - CPU  : snapshot.cpu.idle → 100 - idle (없으면 usr+sys)
 *          - 메모리: snapshot.memory.pused (없으면 used/total)
 *          - 디스크: snapshot.disk[마운트].usedPercent 중 최댓값
 *          보조   : GET {apiBase}{apiPaths.cpu} 기본 /open/json/infra_cpu (CPU 값이 없을 때)
 *          ※ 필드 이름은 와탭 문서 기준이며 실 응답으로 아직 검증 전.
 *            처음 한 번은 --dump 로 원본을 확인하세요.
 *
 * 변경 이력은 CHANGELOG.md 참고.
 */
'use strict';

const VERSION = '1.1.0';
const fs = require('fs');
const path = require('path');

// ---------------------------------------------------------------- 인자/설정
const args = process.argv.slice(2);
const has = (f) => args.includes(f);
const argVal = (f) => { const i = args.indexOf(f); return i >= 0 ? args[i + 1] : undefined; };

const DIR = __dirname;
const CONFIG_PATH = path.resolve(argVal('--config') || path.join(DIR, 'whatap_config.json'));
const LOG_DIR = path.join(DIR, 'logs');
const DUMP_DIR = path.join(DIR, 'dump');

const DEFAULTS = {
  apiBase: '',                  // 사내 콘솔 주소 (필수) 예: http://10.0.0.1:8080
  apiPaths: { sm: '/open/json/sm', cpu: '/open/json/infra_cpu' },
  projects: [],                 // [{ name, pcode, token }]
  teamsWebhookUrl: '',
  title: '서버 리소스 현황',
  sendMode: 'always',           // always | issues (주의/위험/중지가 있을 때만)
  servers: [],                  // 비우면 전부. 이름(oname) 목록을 주면 그것만
  thresholds: {
    cpu:  { warn: 70, crit: 90 },
    mem:  { warn: 80, crit: 90 },
    disk: { warn: 80, crit: 90 },
  },
  timezone: 'Asia/Seoul',
  timeoutMs: 15000,
  retries: 2,
};

function loadConfig() {
  if (!fs.existsSync(CONFIG_PATH)) {
    fail(`설정 파일 없음: ${CONFIG_PATH}\n  whatap_config.example.json 을 복사해 whatap_config.json 으로 만드세요.`);
  }
  let raw;
  try { raw = JSON.parse(fs.readFileSync(CONFIG_PATH, 'utf8').replace(/^\uFEFF/, '')); }
  catch (e) { fail(`설정 파일 JSON 오류: ${e.message}`); }
  // "<<직접입력" 이 남아 있으면 어느 항목인지 모두 알려 주고 멈춘다
  const left = [];
  (function walk(o, p) {
    if (typeof o === 'string') { if (o.includes('<<직접입력')) left.push(`  - ${p}: ${o}`); return; }
    if (o && typeof o === 'object') for (const [k, v] of Object.entries(o)) {
      if (k.startsWith('_')) continue; // _설명 같은 주석용 항목은 건너뜀
      walk(v, p ? (Array.isArray(o) ? `${p}[${k}]` : `${p}.${k}`) : k);
    }
  })(raw, '');
  if (left.length) fail(`직접 입력하지 않은 값이 ${left.length}개 있습니다 (${CONFIG_PATH}):\n${left.join('\n')}`);

  const cfg = { ...DEFAULTS, ...raw,
    apiPaths: { ...DEFAULTS.apiPaths, ...(raw.apiPaths || {}) },
    thresholds: { ...DEFAULTS.thresholds, ...(raw.thresholds || {}) } };
  // 단일 프로젝트 축약형 지원: { pcode, token }
  if ((!cfg.projects || !cfg.projects.length) && raw.pcode && raw.token) {
    cfg.projects = [{ name: raw.projectName || String(raw.pcode), pcode: raw.pcode, token: raw.token }];
  }
  if (!has('--test-teams') && !cfg.projects.length) fail('설정에 projects(pcode, token)가 없습니다.');
  if (!has('--dry-run') && !has('--check') && !cfg.teamsWebhookUrl) fail('설정에 teamsWebhookUrl이 없습니다.');
  if (!has('--test-teams')) {
    if (!cfg.apiBase) fail('설정에 apiBase(와탭 콘솔 주소)가 없습니다. 예: http://10.0.0.1:8080');
    if (!/^https?:\/\//.test(cfg.apiBase)) fail(`apiBase는 http:// 또는 https:// 로 시작해야 합니다: ${cfg.apiBase}`);
  }
  cfg.apiBase = String(cfg.apiBase).replace(/\/+$/, '');
  return cfg;
}

// ---------------------------------------------------------------- 로그
function stamp(tz) {
  const d = new Date();
  const p = new Intl.DateTimeFormat('sv-SE', {
    timeZone: tz || 'Asia/Seoul', year: 'numeric', month: '2-digit', day: '2-digit',
    hour: '2-digit', minute: '2-digit', second: '2-digit', hour12: false,
  }).format(d);
  return p; // "2026-12-18 09:00:00"
}
function log(level, msg) {
  const line = `[${stamp()}] [${level}] ${msg}`;
  (level === 'ERROR' ? console.error : console.log)(line);
  try {
    fs.mkdirSync(LOG_DIR, { recursive: true });
    fs.appendFileSync(path.join(LOG_DIR, `${stamp().slice(0, 10)}.log`), line + '\n');
  } catch (_) { /* 로그 실패는 무시 */ }
}
function fail(msg) { log('ERROR', msg); process.exit(1); }
const mask = (s) => (s ? String(s).slice(0, 4) + '****' : '');

// ---------------------------------------------------------------- HTTP
async function request(url, opts, cfg) {
  let lastErr;
  for (let i = 0; i <= cfg.retries; i++) {
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), cfg.timeoutMs);
    try {
      const res = await fetch(url, { ...opts, signal: ctrl.signal });
      const text = await res.text();
      if (!res.ok) throw new Error(`HTTP ${res.status} ${text.slice(0, 200)}`);
      return text;
    } catch (e) {
      lastErr = e.name === 'AbortError' ? new Error(`시간 초과 ${cfg.timeoutMs}ms`) : e;
      if (i < cfg.retries) await new Promise((r) => setTimeout(r, 2000 * (i + 1)));
    } finally { clearTimeout(timer); }
  }
  throw lastErr;
}

async function whatapGet(cfg, project, apiPath) {
  const url = cfg.apiBase + apiPath;
  const text = await request(url, {
    method: 'GET',
    headers: { 'x-whatap-token': project.token, 'x-whatap-pcode': String(project.pcode), Accept: 'application/json' },
  }, cfg);
  let json;
  try { json = JSON.parse(text); } catch (e) { throw new Error(`${apiPath} 응답이 JSON이 아님: ${text.slice(0, 120)}`); }
  if (has('--dump')) {
    fs.mkdirSync(DUMP_DIR, { recursive: true });
    const f = path.join(DUMP_DIR, `${project.pcode}_${apiPath.replace(/[\/]/g, '_')}_${Date.now()}.json`);
    fs.writeFileSync(f, JSON.stringify(json, null, 2));
    log('INFO', `원본 저장: ${f}`);
  }
  return json;
}

// ---------------------------------------------------------------- 응답 해석 (방어적)
const num = (v) => { const n = typeof v === 'string' ? parseFloat(v) : v; return Number.isFinite(n) ? n : null; };
const pick = (o, ...keys) => { for (const k of keys) { if (o && o[k] !== undefined && o[k] !== null) return o[k]; } return undefined; };
const clamp = (v) => (v === null ? null : Math.max(0, Math.min(100, v)));

/** 응답 어디에 있든 서버 객체 배열을 찾는다 (values.servers / values / data / 배열 자체) */
function findServerArray(json) {
  const cands = [
    json?.values?.servers, json?.data?.servers, json?.servers,
    json?.values, json?.data, json,
  ];
  for (const c of cands) {
    if (Array.isArray(c) && c.some((x) => x && typeof x === 'object' && ('oid' in x || 'oname' in x))) return c;
  }
  // 객체 맵 형태 { oid: {...} }
  for (const c of cands) {
    if (c && typeof c === 'object' && !Array.isArray(c)) {
      const vals = Object.values(c);
      if (vals.length && vals.every((x) => x && typeof x === 'object' && ('oname' in x || 'snapshot' in x))) return vals;
    }
  }
  return [];
}

function cpuPercent(cpu) {
  if (!cpu || typeof cpu !== 'object') return null;
  const idle = num(pick(cpu, 'idle'));
  if (idle !== null) return clamp(100 - idle);
  const usr = num(pick(cpu, 'usr', 'user')), sys = num(pick(cpu, 'sys', 'system'));
  if (usr !== null || sys !== null) return clamp((usr || 0) + (sys || 0));
  return clamp(num(pick(cpu, 'cpu', 'usage', 'pused')));
}

function memPercent(mem) {
  if (!mem || typeof mem !== 'object') return null;
  const p = num(pick(mem, 'pused', 'usedPercent', 'memory_pused'));
  if (p !== null) return clamp(p);
  const total = num(mem.total), used = num(mem.used);
  if (total && used !== null) return clamp((used / total) * 100);
  return null;
}

/** 디스크: 마운트별 usedPercent 중 최댓값과 그 마운트 */
function diskMax(disk) {
  if (!disk || typeof disk !== 'object') return { pct: null, mount: '' };
  const entries = Array.isArray(disk)
    ? disk.map((d) => [d.mountPoint || d.mount || d.fileSystem || '?', d])
    : Object.entries(disk);
  let best = { pct: null, mount: '' };
  for (const [mount, d] of entries) {
    if (!d || typeof d !== 'object') continue;
    let p = num(pick(d, 'usedPercent', 'pused'));
    if (p === null) {
      const t = num(d.totalSpace), u = num(d.usedSpace);
      if (t && u !== null) p = (u / t) * 100;
    }
    if (p !== null && (best.pct === null || p > best.pct)) best = { pct: clamp(p), mount: d.mountPoint || mount };
  }
  return best;
}

function parseServers(smJson, cpuJson) {
  const arr = findServerArray(smJson);
  const cpuMap = (cpuJson && typeof cpuJson.values === 'object' && !Array.isArray(cpuJson.values)) ? cpuJson.values : {};
  return arr.map((s) => {
    const snap = s.snapshot || s;
    const name = String(pick(s, 'oname', 'alias', 'host', 'ip', 'oid') ?? '?');
    const activeRaw = pick(s, 'isActive', 'active');
    const active = activeRaw === undefined ? true : (activeRaw === true || activeRaw === 'true' || activeRaw === 1);
    let cpu = cpuPercent(snap.cpu);
    if (cpu === null && cpuMap[name] !== undefined) cpu = clamp(num(cpuMap[name]));
    const disk = diskMax(snap.disk);
    return { oid: s.oid, name, ip: s.ip || s.host_ip || '', active, cpu, mem: memPercent(snap.memory), disk: disk.pct, diskMount: disk.mount };
  });
}

// ---------------------------------------------------------------- 판정
const LEVEL = { ok: 0, warn: 1, crit: 2, down: 3 };
function levelOf(v, t) { if (v === null) return 'ok'; if (v >= t.crit) return 'crit'; if (v >= t.warn) return 'warn'; return 'ok'; }
function judge(s, th) {
  if (!s.active) return { ...s, level: 'down', lv: { cpu: 'ok', mem: 'ok', disk: 'ok' } };
  const lv = { cpu: levelOf(s.cpu, th.cpu), mem: levelOf(s.mem, th.mem), disk: levelOf(s.disk, th.disk) };
  const level = Object.values(lv).reduce((a, b) => (LEVEL[b] > LEVEL[a] ? b : a), 'ok');
  return { ...s, level, lv };
}

// ---------------------------------------------------------------- Teams 카드 (Adaptive Card 1.4)
const COLOR = { ok: 'Good', warn: 'Warning', crit: 'Attention', down: 'Attention' };
const ICON = { ok: '🟢', warn: '🟡', crit: '🔴', down: '⚫' };
const fmt = (v) => (v === null ? '-' : `${Math.round(v)}%`);

function cell(text, opts = {}) {
  return { type: 'Column', width: opts.width || 'stretch', verticalContentAlignment: 'Center',
    items: [{ type: 'TextBlock', text, wrap: false, size: 'Small', weight: opts.bold ? 'Bolder' : 'Default',
      color: opts.color || 'Default', horizontalAlignment: opts.align || 'Left', isSubtle: !!opts.subtle }] };
}
function row(cols, opts = {}) {
  return { type: 'ColumnSet', spacing: opts.spacing || 'Small', separator: !!opts.separator,
    style: opts.style, columns: cols };
}

function buildCard(cfg, projects, sentAt) {
  const all = projects.flatMap((p) => p.servers);
  const cnt = { ok: 0, warn: 0, crit: 0, down: 0 };
  all.forEach((s) => cnt[s.level]++);
  const worst = all.reduce((a, s) => (LEVEL[s.level] > LEVEL[a] ? s.level : a), 'ok');

  const body = [
    { type: 'Container', style: worst === 'ok' ? 'good' : worst === 'warn' ? 'warning' : 'attention', bleed: true,
      items: [
        { type: 'TextBlock', text: `${ICON[worst]} ${cfg.title}`, weight: 'Bolder', size: 'Large', wrap: true },
        { type: 'TextBlock', text: sentAt, isSubtle: true, spacing: 'None', size: 'Small' },
      ] },
    row([
      cell(`🟢 정상 **${cnt.ok}**`), cell(`🟡 주의 **${cnt.warn}**`),
      cell(`🔴 위험 **${cnt.crit}**`), cell(`⚫ 중지 **${cnt.down}**`),
    ], { spacing: 'Medium' }),
  ];

  for (const p of projects) {
    if (projects.length > 1 || p.error) {
      body.push({ type: 'TextBlock', text: p.name, weight: 'Bolder', spacing: 'Medium', size: 'Medium' });
    }
    if (p.error) {
      body.push({ type: 'TextBlock', text: `⚠️ 조회 실패: ${p.error}`, color: 'Attention', wrap: true, size: 'Small' });
      continue;
    }
    body.push(row([
      cell('', { width: '24px' }), cell('서버', { bold: true, width: 'stretch' }),
      cell('CPU', { bold: true, width: '52px', align: 'Right' }),
      cell('MEM', { bold: true, width: '52px', align: 'Right' }),
      cell('DISK', { bold: true, width: '52px', align: 'Right' }),
    ], { spacing: 'Medium', separator: true }));
    for (const s of p.servers) {
      const down = s.level === 'down';
      body.push(row([
        cell(ICON[s.level], { width: '24px' }),
        cell(down ? `${s.name} (중지)` : s.name, { width: 'stretch', color: down ? 'Attention' : 'Default' }),
        cell(down ? '-' : fmt(s.cpu), { width: '52px', align: 'Right', color: COLOR[s.lv.cpu], bold: s.lv.cpu !== 'ok' }),
        cell(down ? '-' : fmt(s.mem), { width: '52px', align: 'Right', color: COLOR[s.lv.mem], bold: s.lv.mem !== 'ok' }),
        cell(down ? '-' : fmt(s.disk), { width: '52px', align: 'Right', color: COLOR[s.lv.disk], bold: s.lv.disk !== 'ok' }),
      ], { separator: true }));
    }
  }

  const t = cfg.thresholds;
  body.push({ type: 'TextBlock', spacing: 'Medium', isSubtle: true, size: 'Small', wrap: true,
    text: `기준 주의/위험 · CPU ${t.cpu.warn}/${t.cpu.crit} · MEM ${t.mem.warn}/${t.mem.crit} · DISK ${t.disk.warn}/${t.disk.crit} · v${VERSION}` });

  return {
    type: 'message',
    attachments: [{
      contentType: 'application/vnd.microsoft.card.adaptive',
      contentUrl: null,
      content: { $schema: 'http://adaptivecards.io/schemas/adaptive-card.json', type: 'AdaptiveCard', version: '1.4',
        msteams: { width: 'Full' }, body },
    }],
  };
}

async function sendTeams(cfg, payload) {
  await request(cfg.teamsWebhookUrl, {
    method: 'POST', headers: { 'Content-Type': 'application/json; charset=utf-8' }, body: JSON.stringify(payload),
  }, cfg);
}

// ---------------------------------------------------------------- 메인
async function collect(cfg, project) {
  const sm = await whatapGet(cfg, project, cfg.apiPaths.sm);
  let servers = parseServers(sm, null);
  if (!servers.length) throw new Error(`${cfg.apiPaths.sm} 응답에서 서버를 찾지 못함 (--dump 로 원본 확인)`);
  if (servers.some((s) => s.active && s.cpu === null)) {
    try { servers = parseServers(sm, await whatapGet(cfg, project, cfg.apiPaths.cpu)); }
    catch (e) { log('WARN', `${project.name} infra_cpu 보조 조회 실패: ${e.message}`); }
  }
  if (cfg.servers.length) {
    const want = new Set(cfg.servers.map(String));
    const missing = cfg.servers.filter((n) => !servers.some((s) => s.name === n));
    servers = servers.filter((s) => want.has(s.name));
    // 설정에는 있는데 응답에 없는 서버 = 에이전트 끊김으로 보고
    missing.forEach((n) => servers.push({ name: n, active: false, cpu: null, mem: null, disk: null }));
  }
  servers = servers.map((s) => judge(s, cfg.thresholds));
  servers.sort((a, b) => LEVEL[b.level] - LEVEL[a.level] || a.name.localeCompare(b.name));
  return servers;
}

async function main() {
  const cfg = loadConfig();
  const mode = has('--check') ? 'check' : has('--dry-run') ? 'dry-run' : 'send';
  log('INFO', `v${VERSION} 시작 (${mode}) console=${cfg.apiBase} config=${CONFIG_PATH}`);
  const sentAt = `${stamp(cfg.timezone)} (${cfg.timezone === 'Asia/Seoul' ? 'KST' : cfg.timezone})`;

  if (has('--test-teams')) {
    const test = buildCard({ ...cfg, title: `${cfg.title} · 테스트` }, [{ name: '테스트', servers: [
      judge({ name: 'test-server', active: true, cpu: 12, mem: 34, disk: 56 }, cfg.thresholds),
    ] }], sentAt);
    if (has('--dry-run')) { console.log(JSON.stringify(test, null, 2)); return; }
    await sendTeams(cfg, test);
    log('INFO', 'Teams 테스트 카드 전송 완료');
    return;
  }

  const projects = [];
  for (const p of cfg.projects) {
    const name = p.name || String(p.pcode);
    try {
      const servers = await collect(cfg, { ...p, name });
      projects.push({ name, servers });
      log('INFO', `${name}(pcode ${p.pcode}, token ${mask(p.token)}): 서버 ${servers.length}대 ` +
        servers.map((s) => `${s.name}=${s.level}[${fmt(s.cpu)}/${fmt(s.mem)}/${fmt(s.disk)}]`).join(' '));
    } catch (e) {
      projects.push({ name, servers: [], error: e.message });
      log('ERROR', `${name} 조회 실패: ${e.message}`);
    }
  }

  if (has('--check')) {
    const bad = projects.filter((p) => p.error);
    if (bad.length) fail(`점검 실패: ${bad.map((p) => `${p.name} → ${p.error}`).join(' / ')}`);
    log('INFO', `점검 통과: 콘솔 접속 OK, 서버 ${projects.flatMap((p) => p.servers).length}대 확인 (Teams 전송 안 함)`);
    return;
  }

  const all = projects.flatMap((p) => p.servers);
  const hasIssue = projects.some((p) => p.error) || all.some((s) => s.level !== 'ok');
  if (cfg.sendMode === 'issues' && !hasIssue) { log('INFO', '이상 없음 → sendMode=issues 이므로 전송 생략'); return; }

  const card = buildCard(cfg, projects, sentAt);
  if (has('--dry-run')) { console.log(JSON.stringify(card, null, 2)); log('INFO', 'dry-run: 전송 안 함'); return; }
  await sendTeams(cfg, card);
  log('INFO', `Teams 전송 완료 (정상 ${all.filter((s) => s.level === 'ok').length}/${all.length})`);
  if (projects.every((p) => p.error)) process.exit(2);
}

if (require.main === module) {
  main().catch((e) => fail(`실패: ${e.message}`));
}
module.exports = { parseServers, judge, buildCard, VERSION };
