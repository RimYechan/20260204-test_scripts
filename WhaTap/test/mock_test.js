// [개발용] 가짜 와탭 콘솔 + 가짜 Teams 웹훅으로 PowerShell 스크립트 전체 흐름을 시험한다.
// 업무용 VDI에서는 필요 없음 (Node.js가 있는 개발 PC에서만 실행)
// 실행: node test/mock_test.js
'use strict';
const http = require('http');
const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');

const ROOT = path.join(__dirname, '..');
const SCRIPT = fs.readdirSync(ROOT).filter((f) => /^WhaTap_TeamsReport_v.*\.ps1$/.test(f)).sort().pop();
const OUT = path.join(__dirname, '_out');
fs.mkdirSync(OUT, { recursive: true });

const disk = (u) => ({ '/': { usedPercent: u, mountPoint: '/' }, '/data': { usedPercent: u / 2, mountPoint: '/data' } });
const SM = { pname: '웹키퍼', values: { servers: [
  { oid: 1, oname: 'wk-01', isActive: true, ip: '10.0.0.1', snapshot: { cpu: { idle: 85 }, memory: { pused: 40 }, disk: disk(50) } },
  { oid: 2, oname: 'wk-02', isActive: true, snapshot: { cpu: { usr: 60, sys: 15 }, memory: { total: 100, used: 50 }, disk: disk(60) } },
  { oid: 3, oname: 'wk-03', isActive: true, snapshot: { cpu: { idle: 5 }, memory: { pused: 70 }, disk: disk(40) } },
  { oid: 4, oname: 'wk-04', isActive: true, snapshot: { cpu: { idle: 70 }, memory: { pused: 85 }, disk: disk(93) } },
  { oid: 5, oname: 'wk-05', isActive: false, snapshot: {} },
  { oid: 6, oname: 'wk-06', isActive: true, snapshot: { memory: { pused: 20 }, disk: [{ mountPoint: 'C:', totalSpace: 200, usedSpace: 100 }] } },
] } };
const INFRA_CPU = { values: { 'wk-06': 33.3 } };

let received = [], seenHeaders = null;
const srv = http.createServer((req, res) => {
  let body = '';
  req.on('data', (c) => (body += c));
  req.on('end', () => {
    if (req.url === '/open/json/sm' || req.url === '/custom/sm') { seenHeaders = req.headers; return res.end(JSON.stringify(SM)); }
    if (req.url === '/open/json/infra_cpu') return res.end(JSON.stringify(INFRA_CPU));
    if (req.url === '/teams') { received.push(JSON.parse(body)); res.statusCode = 202; return res.end(); }
    res.statusCode = 404; res.end('nf');
  });
});

srv.listen(0, '127.0.0.1', async () => {
  const base = `http://127.0.0.1:${srv.address().port}`;
  const cfgPath = path.join(OUT, 'cfg.json');
  fs.writeFileSync(cfgPath, JSON.stringify({ apiBase: base, projects: [{ name: '웹키퍼', pcode: 999, token: 'TESTTOKEN' }],
    teamsWebhookUrl: base + '/teams', servers: [], retries: 0 }));
  const run = (...a) => new Promise((ok, ng) => {
    require('child_process').execFile('powershell.exe', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', path.join(ROOT, SCRIPT), '-Config', cfgPath, ...a],
      { cwd: OUT }, (e, so, se) => (e ? ng(Object.assign(e, { so, se })) : ok(so)));
  });
  const assert = (c, m) => { if (!c) { console.error('FAIL', m); process.exitCode = 1; } else console.log('ok  ', m); };
  try {
    await run();
    assert(seenHeaders['x-whatap-token'] === 'TESTTOKEN' && seenHeaders['x-whatap-pcode'] === '999', '와탭 헤더 전송');
    assert(received.length === 1, 'Teams 1건 수신');
    const card = received[0].attachments[0].content;
    fs.writeFileSync(path.join(OUT, 'card.json'), JSON.stringify(received[0], null, 2));
    const txt = JSON.stringify(card);
    assert(card.type === 'AdaptiveCard' && received[0].type === 'message', 'Adaptive Card 형식');
    assert(txt.includes('정상 **2**') && txt.includes('주의 **1**') && txt.includes('위험 **2**') && txt.includes('중지 **1**'), '집계 2/1/2/1');
    assert(txt.includes('"95%"'), 'wk-03 CPU 100-idle=95%');
    assert(txt.includes('"75%"'), 'wk-02 CPU usr+sys=75%');
    assert(txt.includes('"33%"'), 'wk-06 CPU infra_cpu 보조값');
    assert(txt.includes('"93%"'), 'wk-04 디스크 최댓값');
    assert(txt.includes('wk-05 (중지)'), '중지 서버 표시');
    const order = ['wk-05', 'wk-03', 'wk-04', 'wk-02'].map((n) => txt.indexOf(n));
    assert(order.every((v, i) => i === 0 || v > order[i - 1]), '심각한 순서 정렬');

    // sendMode=issues + 모두 정상 → 전송 안 함
    SM.values.servers = [SM.values.servers[0]]; received = [];
    const c2 = JSON.parse(fs.readFileSync(cfgPath)); c2.sendMode = 'issues'; fs.writeFileSync(cfgPath, JSON.stringify(c2));
    await run(); assert(received.length === 0, 'issues 모드: 정상이면 미전송');

    // servers 지정 + 응답에 없는 서버 → 중지로 보고
    c2.sendMode = 'always'; c2.servers = ['wk-01', 'wk-99']; fs.writeFileSync(cfgPath, JSON.stringify(c2));
    await run(); assert(JSON.stringify(received[0]).includes('wk-99 (중지)'), '빠진 서버를 중지로 보고');

    // dry-run 은 전송 안 함
    received = []; const so = await run('-DryRun');
    assert(received.length === 0 && so.includes('AdaptiveCard'), 'dry-run 미전송·카드 출력');

    // API 실패 → 카드에 실패 표시 후 종료코드 2
    c2.apiBase = base + '/nope'; fs.writeFileSync(cfgPath, JSON.stringify(c2)); received = [];
    try { await run(); assert(false, '실패 시 종료코드 2'); }
    catch (e) { assert(e.code === 2 && JSON.stringify(received[0]).includes('조회 실패'), 'API 실패: 카드 표시 + 종료코드 2'); }

    // --check: 콘솔 접속만 확인, Teams 전송 없음
    c2.apiBase = base; fs.writeFileSync(cfgPath, JSON.stringify(c2)); received = [];
    const ck = await run('-Check');
    assert(received.length === 0 && ck.includes('점검 통과'), '--check: 접속 확인·미전송');

    // apiPaths 변경 반영
    c2.apiPaths = { sm: '/custom/sm' }; fs.writeFileSync(cfgPath, JSON.stringify(c2));
    assert((await run('-Check')).includes('점검 통과'), 'apiPaths 사용자 경로 반영');

    // 예시 설정 그대로 → <<직접입력>> 3개를 짚고 멈춤
    const saved = fs.readFileSync(cfgPath);
    fs.copyFileSync(path.join(ROOT, 'whatap_config.example.json'), cfgPath);
    try { await run(); assert(false, '직접입력 미기재 시 중단'); }
    catch (e) {
      const m = (e.se || '') + (e.so || '');
      assert(e.code === 1 && m.includes('3개') && m.includes('apiBase') && m.includes('projects[0].token') && m.includes('teamsWebhookUrl'),
        '직접입력 미기재: 3개 항목 표시 후 중단');
    }
    fs.writeFileSync(cfgPath, saved);

    // apiBase 누락 → 중단
    delete c2.apiBase; fs.writeFileSync(cfgPath, JSON.stringify(c2));
    try { await run('-Check'); assert(false, 'apiBase 누락 시 중단'); }
    catch (e) { assert(e.code === 1 && (e.se + e.so).includes('apiBase'), 'apiBase 누락 시 중단'); }

    // 로그에 토큰 원문 없음
    const logs = fs.readdirSync(path.join(ROOT, 'logs')).map((f) => fs.readFileSync(path.join(ROOT, 'logs', f), 'utf8')).join('');
    assert(!logs.includes('TESTTOKEN'), '로그에 토큰 원문 없음');
  } catch (e) { console.error('실행 오류', e.message, e.so, e.se); process.exitCode = 1; }
  srv.close();
});
