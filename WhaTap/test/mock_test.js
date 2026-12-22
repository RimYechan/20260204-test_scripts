// [개발용] 가짜 와탭 콘솔 + 가짜 Teams 웹훅으로 PowerShell 스크립트 전체 흐름을 시험한다.
// 업무용 VDI에서는 필요 없음 (Node.js가 있는 개발 PC에서만 실행)
// 실행: node test/mock_test.js   (3묶음을 각자 폴더에서 동시에 실행. 묶음 하나만: node test/mock_test.js 1)
'use strict';
const http = require('http');
const fs = require('fs');
const path = require('path');
const { spawn } = require('child_process');

const SRC = path.join(__dirname, '..');
const PART = Number(process.argv[2] || 0);
if (!PART) {
  Promise.all([1, 2, 3].map((n) => new Promise((ok) => {
    const p = spawn(process.execPath, [__filename, String(n)]); let o = '';
    p.stdout.on('data', (d) => (o += d)); p.stderr.on('data', (d) => (o += d));
    p.on('close', (code) => { console.log(`[묶음 ${n}] 종료코드 ${code}\n${o}`); ok({ code, o }); });
  }))).then((r) => {
    const n = (re) => r.reduce((x, y) => x + (y.o.match(re) || []).length, 0);
    console.log(`통과 ${n(/^ok /gm)} / 실패 ${n(/^FAIL/gm)}`);
    process.exitCode = r.every((x) => x.code === 0) ? 0 : 1;
  });
  return;
}
// 묶음마다 스크립트 사본·설정·로그·TEMP 를 따로 써서 서로 섞이지 않게 한다
const OUT = path.join(__dirname, '_out', String(PART));
const ROOT = path.join(OUT, 'app');
fs.rmSync(OUT, { recursive: true, force: true });
fs.mkdirSync(path.join(OUT, 'tmp'), { recursive: true });
fs.mkdirSync(ROOT);
for (const x of fs.readdirSync(SRC)) if (/\.(ps1|cmd|json)$/.test(x) && x !== 'whatap_config.json') fs.copyFileSync(path.join(SRC, x), path.join(ROOT, x));
const ENV = { ...process.env, TEMP: path.join(OUT, 'tmp'), TMP: path.join(OUT, 'tmp') };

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
    // 실제 사용과 같게 run_report.cmd 실행기를 거친다
    require('child_process').execFile('cmd.exe', ['/c', path.join(ROOT, 'run_report.cmd'), '-Config', cfgPath, ...a],
      { cwd: OUT, env: ENV }, (e, so, se) => (e ? ng(Object.assign(e, { so, se })) : ok(so)));
  });
  const assert = (c, m) => { if (!c) { console.error('FAIL', m); process.exitCode = 1; } else console.log('ok  ', m); };
  try {
    if (PART === 1) {
    await run();
    assert(seenHeaders['x-whatap-token'] === 'TESTTOKEN' && seenHeaders['x-whatap-pcode'] === '999', '와탭 헤더 전송');
    assert(received.length === 1, 'Teams 1건 수신');
    const card = received[0].attachments[0].content;
    fs.writeFileSync(path.join(OUT, 'card.json'), JSON.stringify(received[0], null, 2));
    const txt = JSON.stringify(card);
    assert(card.type === 'AdaptiveCard' && received[0].type === 'message', 'Adaptive Card 형식');
    const cnt = card.body[1].columns.map((c) => c.items[1].text + c.items[0].text).join();
    assert(cnt === '정상2,주의1,위험2,중지1', '집계 2/1/2/1');
    const names = (c) => c.body.filter((b) => b.type === 'Container' && b.separator).map((b) => b.items[0].columns[0].items[0].text);
    const rows = (c) => c.body.filter((b) => b.type === 'Container' && b.separator).map((b) => b.items[0].columns.map((x) => x.items.filter((i) => i.type === 'TextBlock').map((i) => i.text).join('/')).join(' '));
    assert(txt.includes('"95%"'), 'wk-03 CPU 100-idle=95%');
    assert(txt.includes('"75%"'), 'wk-02 CPU usr+sys=75%');
    assert(txt.includes('"33%"'), 'wk-06 CPU infra_cpu 보조값');
    assert(txt.includes('"93%"'), 'wk-04 디스크 최댓값');
    assert(rows(card).join('|') === 'wk-01 15% 40% 50%|wk-02/주의 75% 50% 60%|wk-03/위험 95% 70% 40%|wk-04/위험 30% 85% 93%|wk-05/중지 - - -|wk-06 33% 20% 50%', '서버별 한 줄: 이름·상태(정상은 생략)·수치');
    for (const w of ['CPU', 'MEM', 'DISK']) assert((txt.match(new RegExp('"text":"' + w + '"', 'g')) || []).length === 1, w + ' 이름은 한 번만');
    assert(names(card).join() === 'wk-01,wk-02,wk-03,wk-04,wk-05,wk-06', 'servers 비움: 이름순');
    assert(!/[\u{1F000}-\u{1FFFF}\u2600-\u27BF]/u.test(txt), '이모지 없음');
    const imgs = txt.match(/data:image\/png;base64,[^"]+/g) || [];
    assert(imgs.length === 15 && imgs.every((u) => Buffer.from(u.split(',')[1], 'base64').toString('latin1', 1, 4) === 'PNG'), '막대 그림 15개 (중지 제외 5대 x 3)');
    assert(Buffer.byteLength(JSON.stringify(received[0])) < 28000, '카드 크기 28KB 미만: ' + Buffer.byteLength(JSON.stringify(received[0])));
    assert(/^\d{4}-\d\d-\d\d \([일월화수목금토]\) \d\d:\d\d$/.test(card.body[0].items[1].text), '날짜(요일) 시각');

    // 긴 이름 전체 표시 + 지정한 순서
    const keep = SM.values.servers, full = ['A', 'B', 'C', 'Log-1', 'Log-2', 'Log-3'].map((x) => 'TEST_Long-Server-Name-' + x);
    const want = [full[2], full[0], full[1], full[5], full[3], full[4]];
    SM.values.servers = keep.map((x, i) => ({ ...x, oname: full[i] }));
    const c0 = JSON.parse(fs.readFileSync(cfgPath)); fs.writeFileSync(cfgPath, JSON.stringify({ ...c0, servers: want.map((n, i) => (i === 1 ? n + ' ' : n)) })); received = [];
    await run(); const cf = received[0].attachments[0].content;
    assert(names(cf).join() === want.join(), '설정에 적은 순서 · 이름 전체');
    assert(cf.body.filter((b) => b.separator && b.items).every((b) => b.items[0].columns[0].items[0].wrap === true), '긴 이름은 줄바꿈(자르지 않음)');
    fs.writeFileSync(path.join(OUT, 'card_full.json'), JSON.stringify(cf));

    // bar 설정
    for (const [bar, re] of [['text', /\u2588/], ['none', /^(?!.*(\u2588|data:image))/]]) {
      fs.writeFileSync(cfgPath, JSON.stringify({ ...c0, bar })); received = []; await run();
      const x = JSON.stringify(received[0]); assert(re.test(x) && !x.includes('data:image'), 'bar=' + bar);
    }
    fs.writeFileSync(cfgPath, JSON.stringify({ ...c0, bar: 'zzz' }));
    try { await run('-Check'); assert(false, 'bar 잘못된 값'); } catch (e) { assert(e.code === 1 && (e.so + e.se).includes('bar'), 'bar 잘못된 값 안내'); }
    fs.writeFileSync(cfgPath, JSON.stringify(c0)); received = [];
    await run('-TestTeams'); assert(received.length === 1 && names(received[0].attachments[0].content).length === 4, '-TestTeams 견본 4대');
    fs.writeFileSync(path.join(OUT, 'card_test.json'), JSON.stringify(received[0].attachments[0].content));
    SM.values.servers = keep;

    }
    if (PART === 2) {
    // sendMode=issues + 모두 정상 → 전송 안 함
    SM.values.servers = [SM.values.servers[0]]; received = [];
    const c2 = JSON.parse(fs.readFileSync(cfgPath)); c2.sendMode = 'issues'; fs.writeFileSync(cfgPath, JSON.stringify(c2));
    await run(); assert(received.length === 0, 'issues 모드: 정상이면 미전송');

    // servers 지정 + 응답에 없는 서버 → 중지로 보고
    c2.sendMode = 'always'; c2.servers = ['wk-01', 'wk-99']; fs.writeFileSync(cfgPath, JSON.stringify(c2));
    await run(); assert(JSON.stringify(received[0]).includes('"중지"') && JSON.stringify(received[0]).includes('wk-99'), '빠진 서버를 중지로 보고');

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

    }
    if (PART === 3) {
    // -Dump: 로그 문구가 조회 결과에 섞이지 않음
    const good = { apiBase: base, projects: [{ name: 'wk', pcode: 999, token: 'TESTTOKEN' }], teamsWebhookUrl: base + '/teams', servers: [], retries: 0 };
    fs.writeFileSync(cfgPath, JSON.stringify(good));
    const dm = await run('-Check', '-Dump');
    assert(dm.includes('점검 통과') && dm.includes('원본 저장'), '-Dump 와 함께 조회');

    // 깨진 설정 → 고쳐 읽음
    const mk = (o = {}) => '{\n  "_설명": "메모",\n  "apiBase": "' + base + '",\n  "projects": [\n    { "name": "wk", "pcode": 4, "token": "TESTTOKEN" }\n  ],\n  "teamsWebhookUrl": ' + (o.url || '"' + base + '/teams"') + (o.c ?? ',') + '\n' + (o.memo || '') + '  "servers": ' + (o.sv || '[]') + (o.tail || '') + '\n}\n';
    const okCase = async (n, txt) => { fs.writeFileSync(cfgPath, txt); try { assert((await run('-Check')).includes('점검 통과'), '고쳐 읽기: ' + n); } catch (e) { assert(false, n + ' ' + e.so + e.se); } };
    await okCase('역슬래시 빠진 설명 줄', mk({ memo: '  "_servers_설명": "예: ["wk-01", "wk-02"]",\n' }));
    await okCase('둥근 따옴표', mk({ sv: '[“wk-01”]' }));
    await okCase('따옴표 없는 이름', mk({ sv: '[wk-01]' }));
    await okCase('예시의 ...', mk({ sv: '["wk-01", ...]' }));
    await okCase('빠진 쉼표', mk({ c: '' }));
    await okCase('남는 쉼표', mk({ sv: '["wk-01",]', tail: ',' }));
    await okCase('특수 공백·CRLF', mk().replace(/  /g, '\u00a0 ').replace(/\n/g, '\r\n'));
    await okCase('주소창 전체 복사', mk().replace(base + '"', base + '/v2/project/sms/4/dashboard"'));

    // 못 고치는 설정 → 위치만 알리고 값은 안 찍음
    const badCase = async (n, txt, want) => { fs.writeFileSync(cfgPath, txt); try { await run('-Check'); assert(false, n); } catch (e) {
      const all = e.so + e.se; assert(e.code === 1 && want.every((w) => all.includes(w)) && !all.includes('TESTTOKEN') && !all.includes('SECRETURL'), '위치 안내: ' + n); if (process.exitCode) console.log(all); } };
    await badCase('URL 따옴표 없음', mk({ url: 'https://SECRETURL' }), ['7번째 줄', 'teamsWebhookUrl']);
    await badCase('URL 줄바꿈', mk({ url: '"https://SECRETURL\n/abc"' }), ['7번째 줄', 'teamsWebhookUrl']);
    await badCase('닫는 괄호 없음', mk().replace(/\}\n$/, ''), ['닫는 괄호']);

    }
    // 로그에 토큰 원문 없음
    const logs = fs.readdirSync(path.join(ROOT, 'logs')).map((f) => fs.readFileSync(path.join(ROOT, 'logs', f), 'utf8')).join('');
    assert(!logs.includes('TESTTOKEN'), '로그에 토큰 원문 없음');
  } catch (e) { console.error('실행 오류', e.message, e.so, e.se); process.exitCode = 1; }
  srv.close();
});
