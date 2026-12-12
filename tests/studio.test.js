// Tests local/studio.js (`factory ui`) on throwaway repos: the page, projects, settings saved
// through init.sh without leaking keys, the write guards, runs kept across a restart, answers
// and stop. Run: node tests/studio.test.js
'use strict';
const assert = require('assert');
const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');
const { spawn, execFileSync } = require('child_process');

const root = path.join(__dirname, '..');
let fails = 0;
async function test(name, fn) {
  try { await fn(); console.log('  ok   ' + name); } catch (e) { fails += 1; console.log('  FAIL ' + name + '\n       ' + e.message); }
}

// Raw POST so a test can set Host, Origin and the page header.
function post(port, route, body, headers) {
  return new Promise((resolve, reject) => {
    const data = JSON.stringify(body);
    const req = http.request({ host: '127.0.0.1', port, path: route, method: 'POST', headers: {
      'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(data),
      Host: `127.0.0.1:${port}`, 'X-Agent-Factory': '1', ...headers,
    } }, (res) => {
      let out = '';
      res.on('data', (d) => (out += d)).on('end', () => resolve({ status: res.statusCode, body: JSON.parse(out || '{}') }));
    });
    req.on('error', reject);
    req.end(data);
  });
}

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'studio-'));
const home = path.join(dir, 'home');
function repo(name, remote) {
  const r = path.join(dir, name);
  fs.mkdirSync(r);
  const git = (...a) => execFileSync('git', a, { cwd: r, stdio: 'ignore' });
  git('init', '-q', '-b', 'main');
  if (remote) git('remote', 'add', 'origin', remote);
  fs.writeFileSync(path.join(r, 'pyproject.toml'), '');
  return r;
}
function startConsole(cwd, env) {
  const p = spawn(process.execPath, [path.join(root, 'local/studio.js')], {
    cwd, env: { ...process.env, PORT: '0', FACTORY_NO_BROWSER: '1', FACTORY_HOME: home, ANTHROPIC_API_KEY: '', ...env },
  });
  return new Promise((resolve, reject) => {
    p.stdout.on('data', (d) => { const m = /localhost:(\d+)\//.exec(String(d)); if (m) resolve({ p, port: Number(m[1]) }); });
    p.on('error', reject);
    p.on('exit', () => reject(new Error('studio.js exited')));
  });
}

(async () => {
  const a = repo('otp', 'https://github.com/o/r.git');
  const b = repo('other', 'https://dev.azure.com/org/proj/_git/other');
  let { p, port } = await startConsole(a);
  const get = (u) => fetch(`http://127.0.0.1:${port}${u}`).then((r) => r.json());
  const waitRun = async (id) => {
    for (let i = 0; i < 150; i++) {
      const r = await get('/api/runs/' + id);
      if (!r.running) return r;
      await new Promise((res) => setTimeout(res, 200));
    }
    throw new Error('run did not finish');
  };

  console.log('local/studio.js');
  await test('page, and the repo it started in is a project', async () => {
    assert.match(await (await fetch(`http://127.0.0.1:${port}/`)).text(), /<title>Kiln<\/title>/);
    const s = await get('/api/state');
    assert.strictEqual(s.projects.length, 1);
    assert.strictEqual(s.projects[0].host, 'github');
    assert.strictEqual(s.projects[0].repo, 'o/r');
    assert.strictEqual(s.projects[0].configured, false);
  });

  await test('add a project by folder; a non-repo folder is refused', async () => {
    assert.strictEqual((await post(port, '/api/projects', { path: path.join(b, '.git', '..') })).status, 200);
    assert.strictEqual((await post(port, '/api/projects', { path: os.tmpdir() })).status, 400);
    const s = await get('/api/state');
    assert.deepStrictEqual(s.projects.map((x) => x.host), ['github', 'azure']);
  });

  await test('writes need the page header, our Host and our Origin', async () => {
    assert.strictEqual((await post(port, '/api/run', { project: 0, work: '1' }, { 'X-Agent-Factory': '' })).status, 403);
    assert.strictEqual((await post(port, '/api/run', { project: 0, work: '1' }, { Host: 'evil.example' })).status, 403);
    assert.strictEqual((await post(port, '/api/run', { project: 0, work: '1' }, { Origin: 'http://evil.example' })).status, 403);
    assert.strictEqual((await post(port, '/api/projects', { path: b }, { Origin: 'http://evil.example' })).status, 403);
  });

  await test('setup: a multi-line value or an unknown project is refused', async () => {
    assert.strictEqual((await post(port, '/api/setup', { project: 0, FACTORY_TEST_CMD: 'pytest\nrm -rf /' })).status, 400);
    assert.strictEqual((await post(port, '/api/setup', { project: 9, FACTORY_TEST_CMD: 'pytest' })).status, 400);
  });

  await test('setup: settings and models in the repo file, the key only in credentials, never sent back', async () => {
    const r = await post(port, '/api/setup', { project: 0, FACTORY_AGENT: 'claude', FACTORY_TEST_CMD: 'pytest -q', FACTORY_TRACKER: 'none',
      FACTORY_MODEL_REVIEW: 'opus', FACTORY_MAX_FIX_ROUNDS: '3', ANTHROPIC_API_KEY: 'sk-secret-1' });
    assert.strictEqual(r.status, 200);
    const run = await waitRun(r.body.run);
    assert.strictEqual(run.exit, 0, run.log);
    const env = fs.readFileSync(path.join(a, '.agent-factory.env'), 'utf8');
    assert.match(env, /^FACTORY_TEST_CMD=pytest -q$/m);
    assert.match(env, /^FACTORY_MODEL_REVIEW=opus$/m);
    assert.match(env, /^FACTORY_MAX_FIX_ROUNDS=3$/m);
    assert.doesNotMatch(env, /sk-secret/);
    assert.match(fs.readFileSync(path.join(home, 'credentials'), 'utf8'), /^ANTHROPIC_API_KEY=sk-secret-1$/m);
    const s = await fetch(`http://127.0.0.1:${port}/api/state`).then((x) => x.text());
    assert.doesNotMatch(s, /sk-secret/);
    assert.strictEqual(JSON.parse(s).projects[0].secretsSet.ANTHROPIC_API_KEY, true);
    assert.strictEqual(JSON.parse(s).projects[0].settings.FACTORY_MODEL_REVIEW, 'opus');
    assert.strictEqual(JSON.parse(s).projects[0].secretsFrom.ANTHROPIC_API_KEY, 'saved');
  });

  await test('UI kit folder: must hold agents/rules.md; saved on this computer only, not in the repo file; empty removes it', async () => {
    const kitDir = path.join(dir, 'ui-kit');
    fs.mkdirSync(path.join(kitDir, 'agents'), { recursive: true });
    fs.writeFileSync(path.join(kitDir, 'agents', 'rules.md'), 'rules');
    assert.strictEqual((await post(port, '/api/setup', { project: 0, FACTORY_UI_KIT: path.join(dir, 'nowhere') })).status, 400);
    const r = await post(port, '/api/setup', { project: 0, FACTORY_UI_KIT: kitDir });
    assert.strictEqual(r.status, 200);
    assert.strictEqual((await waitRun(r.body.run)).exit, 0);
    assert.match(fs.readFileSync(path.join(home, 'credentials'), 'utf8'), new RegExp('^FACTORY_UI_KIT=' + kitDir.replace(/[\\^$.*+?()[\]{}|]/g, '\\$&') + '$', 'm'));
    assert.doesNotMatch(fs.readFileSync(path.join(a, '.agent-factory.env'), 'utf8'), /UI_KIT/);
    const s = await fetch(`http://127.0.0.1:${port}/api/state`).then((x) => x.json());
    assert.strictEqual(s.projects[0].settings.FACTORY_UI_KIT, kitDir);
    const c = await post(port, '/api/setup', { project: 0, FACTORY_UI_KIT: '' });
    assert.strictEqual((await waitRun(c.body.run)).exit, 0);
    assert.doesNotMatch(fs.readFileSync(path.join(home, 'credentials'), 'utf8'), /FACTORY_UI_KIT/);
  });

  await test('remove saved key: only known keys; the key is gone from credentials and shown as not set', async () => {
    assert.strictEqual((await post(port, '/api/forget-key', { key: 'PATH' })).status, 400);
    assert.strictEqual((await post(port, '/api/forget-key', { key: 'ANTHROPIC_API_KEY' })).status, 200);
    assert.doesNotMatch(fs.readFileSync(path.join(home, 'credentials'), 'utf8'), /ANTHROPIC_API_KEY/);
    assert.strictEqual((await get('/api/state')).projects[0].secretsSet.ANTHROPIC_API_KEY, false);
  });

  let runId;
  await test('run: starts run-local.sh in that project, shows its output; nothing to approve or stop after', async () => {
    assert.strictEqual((await post(port, '/api/run', { project: 0, work: '--help' })).status, 400);
    const r = await post(port, '/api/run', { project: 0, work: 'nonsense' });
    assert.strictEqual(r.status, 200);
    runId = r.body.run;
    const run = await waitRun(runId);
    assert.notStrictEqual(run.exit, 0);
    assert.match(run.log, /factory: /);
    assert.strictEqual(path.resolve(run.project).toLowerCase(), path.resolve(a).toLowerCase());
    assert.strictEqual((await post(port, '/api/answer', { run: runId, action: 'approve' })).status, 409);
    assert.strictEqual((await post(port, '/api/stop', { run: runId })).status, 409);
    assert.strictEqual((await post(port, '/api/change', { run: runId, text: '' })).status, 400);
    assert.strictEqual((await post(port, '/api/change', { run: runId, text: 'also cap at 5' })).status, 409);
  });

  await test('retry: starts the same work from a step; a retry with an uploaded plan is refused', async () => {
    const data = Buffer.from('plan').toString('base64');
    assert.strictEqual((await post(port, '/api/run', { project: 0, work: 'x y', from: 'tests', plan: { name: 'p.md', data } })).status, 400);
    const r = await post(port, '/api/run', { project: 0, work: 'add a limit', from: 'tests' });
    assert.strictEqual(r.status, 200);
    const run = await waitRun(r.body.run);
    assert.strictEqual(run.title, 'add a limit (retry from tests)');
    assert.strictEqual(run.work, 'add a limit');
  });

  await test('a pasted multi-line ticket over 2,000 characters runs from a saved file titled by its first line', async () => {
    const text = '# OTP: Fall back to a second SMS provider\nBackground\n' + 'x '.repeat(1500);
    const r = await post(port, '/api/run', { project: 0, work: text });
    assert.strictEqual(r.status, 200);
    const run = await waitRun(r.body.run);
    assert.strictEqual(run.title, 'OTP: Fall back to a second SMS provider');
    assert.ok(run.work.endsWith('/tickets/otp-fall-back-to-a-second-sms-provider.md'), run.work);
    assert.strictEqual(fs.readFileSync(run.work, 'utf8'), text.trim() + '\n');
    assert.strictEqual((await post(port, '/api/run', { project: 0, work: 'y'.repeat(200001) })).status, 400);
  });

  await test('merge: needs the page header, and a run with a GitHub pull request', async () => {
    assert.strictEqual((await post(port, '/api/merge', { run: 'x' }, { 'X-Agent-Factory': '' })).status, 403);
    assert.strictEqual((await post(port, '/api/merge', { run: 'no-such-run' })).status, 400);
    const r = await post(port, '/api/run', { project: 0, work: 'a run with no pull request' });
    await waitRun(r.body.run);
    const m = await post(port, '/api/merge', { run: r.body.run });
    assert.strictEqual(m.status, 400);
    assert.match(m.body.message, /no GitHub pull request/);
  });

  await test('run with an uploaded plan: refuses other file types; the plan is the ticket; temp copy removed after', async () => {
    const data = Buffer.from('### Steps\n1. change it\n').toString('base64');
    assert.strictEqual((await post(port, '/api/run', { project: 0, work: '', plan: { name: 'x.exe', data } })).status, 400);
    assert.strictEqual((await post(port, '/api/run', { project: 0, work: '', plan: { name: 'p.md', data: '' } })).status, 400);
    const r = await post(port, '/api/run', { project: 0, work: '', plan: { name: 'my plan.md', data } });
    assert.strictEqual(r.status, 200);
    const run = await waitRun(r.body.run);
    assert.strictEqual(run.title, 'Plan: my-plan.md');
    assert.match(run.work, /factory-plan-[^/]+\/my-plan\.md$/);
    await new Promise((res) => setTimeout(res, 300));
    assert.ok(!fs.existsSync(run.work), 'temp plan removed');
  });

  await test('runs are kept: listed after the console restarts', async () => {
    await new Promise((res) => { p.on('exit', res); p.kill(); });
    ({ p, port } = await startConsole(dir));
    const s = await get('/api/state');
    assert.ok(s.runs.some((r) => r.id === runId && r.title === 'nonsense'), 'run kept');
    assert.strictEqual(s.projects.length, 2, 'projects kept');
    assert.match((await get('/api/runs/' + runId)).log, /factory: /);
  });

  await test('remove finished runs: needs the page header; gone from the list and from disk', async () => {
    assert.strictEqual((await fetch(`http://127.0.0.1:${port}/api/clear-runs`, { method: 'POST' })).status, 403);
    const r = await post(port, '/api/clear-runs', {});
    assert.strictEqual(r.status, 200);
    assert.ok(r.body.removed >= 4, 'removed ' + r.body.removed);
    assert.strictEqual((await get('/api/state')).runs.length, 0);
    assert.deepStrictEqual(fs.readdirSync(path.join(home, 'runs')), []);
  });

  // The page's log readers are plain functions: run them without a browser.
  const html = fs.readFileSync(path.join(root, 'local/studio.html'), 'utf8');
  const page = require('vm').runInNewContext(html.slice(html.indexOf("'use strict';"), html.indexOf('// ---------- state ----------')) +
    '; ({ analyze, timeline, chunks, confidence })', { Date });
  const plain = (x) => JSON.parse(JSON.stringify(x)); // arrays from the sandbox have another prototype
  const log = [
    'factory: fix-defect 12: fix (plan -> code -> review -> docs) with claude; code on github',
    'factory: plan phase on opus', 'Plan written', 'factory: usage plan: 1,000 in, 20 out, $0.0100, 3 turns, 40s',
    'factory: plan approved',
    'factory: code phase on sonnet', 'a', 'b', 'c', 'd', 'factory: usage code: 2,000 in, 30 out, $0.0200, 5 turns, 90s',
    'factory: review phase on opus', 'factory: usage review: 500 in, 10 out, $0.0050',
    'factory: review: 1 blocking', '  | Blocking: 1', '  | ', '  | - [HIGH] [code] Off by one: a.js:3. Failure: x. Fix: y.',
    '  | Merge confidence: Medium', '  | Correctness: High. Matches the ticket.', '  | Test evidence: Med. One case untested.',
    'factory: fixing review findings (round 1 of 2)',
    'factory: code phase on sonnet', 'factory: usage code: 100 in, 5 out, $0.0010, 1 turn, 10s',
    "factory: rerunning 'npm test' on a clean worktree", 'ok', 'factory: tests: pass',
    'agent-factory: pull request https://x/pull/1',
    'factory: usage total: 3,600 in, 65 out, $0.0360, 9 turns, 140s',
  ].join('\n');

  await test('page: cost, tokens and turns per step from the usage lines; older lines without turns still read', () => {
    const a = page.analyze({ log, exit: 0 });
    assert.strictEqual(a.tokens, 3665);
    assert.strictEqual(a.stages.find((s) => s.key === 'plan').foot, '3 turns · $0.010 · 40s');
    assert.strictEqual(a.stages.find((s) => s.key === 'code').foot, '6 turns · $0.021 · 1m 40s');
    assert.strictEqual(a.stages.find((s) => s.key === 'review').foot, '$0.005');
  });

  await test('page: merge confidence read from the review, Med as Medium; none when the review has no block', () => {
    const c = page.analyze({ log, exit: 0 }).conf;
    assert.strictEqual(c.overall, 'Medium');
    assert.deepStrictEqual(plain(c.checks.map((x) => [x.name, x.rating, x.why])),[['Correctness', 'High', 'Matches the ticket.'], ['Test evidence', 'Medium', 'One case untested.']]);
    assert.strictEqual(page.confidence('Blocking: 0\n\nNo findings.'), null);
    assert.strictEqual(page.confidence('Security: Low. x').overall, 'Low', 'overall falls back to the worst check');
  });

  await test('page: timeline groups the log by stage, counts agent runs, folds long agent output', () => {
    const g = plain(page.timeline(log));
    assert.deepStrictEqual(g.map((x) => x.key), ['setup', 'plan', 'code', 'review', 'tests', 'finish']);
    const code = g.find((x) => x.key === 'code');
    assert.deepStrictEqual([code.runs, code.turns, code.secs], [2, 6, 100]);
    assert.ok(!g.some((x) => x.lines.some((l) => /factory: usage/.test(l))), 'usage lines become the summary, not log rows');
    const c = plain(page.chunks(code.lines));
    assert.deepStrictEqual(c[1].fold, ['a', 'b', 'c', 'd']);
    assert.deepStrictEqual(plain(page.chunks(['factory: x', 'one', 'two']).map((x) => x.text)),['factory: x', 'one', 'two'], 'three lines or fewer stay open');
  });

  await new Promise((res) => { p.on('exit', res); p.kill(); });
  fs.rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
  console.log(fails ? `${fails} failed` : 'all passed');
  process.exit(fails ? 1 : 0);
})();
