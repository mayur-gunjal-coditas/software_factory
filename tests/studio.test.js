// Tests local/studio.js (`factory ui`) on a throwaway repo: the page, settings saved through
// init.sh without leaking keys, the write guards, and one run. Run: node tests/studio.test.js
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
    const data = typeof body === 'string' ? body : JSON.stringify(body);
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

(async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'studio-'));
  const repo = path.join(dir, 'repo');
  fs.mkdirSync(repo);
  const git = (...a) => execFileSync('git', a, { cwd: repo, stdio: 'ignore' });
  git('init', '-q', '-b', 'main');
  git('remote', 'add', 'origin', 'https://github.com/o/r.git');
  fs.writeFileSync(path.join(repo, 'pyproject.toml'), '');
  const creds = path.join(dir, 'home', 'credentials');

  const p = spawn(process.execPath, [path.join(root, 'local/studio.js')], {
    cwd: repo, env: { ...process.env, PORT: '0', FACTORY_NO_BROWSER: '1', FACTORY_CREDENTIALS: creds, ANTHROPIC_API_KEY: '' },
  });
  const port = await new Promise((resolve, reject) => {
    p.stdout.on('data', (d) => { const m = /localhost:(\d+)\//.exec(String(d)); if (m) resolve(Number(m[1])); });
    p.on('error', reject);
    p.on('exit', () => reject(new Error('studio.js exited')));
  });
  const get = (u) => fetch(`http://127.0.0.1:${port}${u}`).then((r) => r.json());
  const waitJob = async () => {
    for (let i = 0; i < 150; i++) {
      const { job } = await get('/api/job');
      if (job && !job.running) return job;
      await new Promise((r) => setTimeout(r, 200));
    }
    throw new Error('job did not finish');
  };

  console.log('local/studio.js');
  await test('page and state: repo, GitHub host, not set up yet', async () => {
    assert.match(await (await fetch(`http://127.0.0.1:${port}/`)).text(), /What should the factory do/);
    const s = await get('/api/state');
    assert.strictEqual(s.host, 'github');
    assert.strictEqual(s.repo, 'o/r');
    assert.strictEqual(s.configured, false);
  });

  await test('writes need the page header, our Host and our Origin', async () => {
    assert.strictEqual((await post(port, '/api/run', { work: '1' }, { 'X-Agent-Factory': '' })).status, 403);
    assert.strictEqual((await post(port, '/api/run', { work: '1' }, { Host: 'evil.example' })).status, 403);
    assert.strictEqual((await post(port, '/api/run', { work: '1' }, { Origin: 'http://evil.example' })).status, 403);
  });

  await test('setup: a multi-line value is refused', async () => {
    const r = await post(port, '/api/setup', { FACTORY_TEST_CMD: 'pytest\nrm -rf /' });
    assert.strictEqual(r.status, 400);
  });

  await test('setup: settings in the repo file, the key only in credentials, never sent back', async () => {
    const r = await post(port, '/api/setup', { FACTORY_AGENT: 'claude', FACTORY_TEST_CMD: 'pytest -q', FACTORY_TRACKER: 'none', ANTHROPIC_API_KEY: 'sk-secret-1' });
    assert.strictEqual(r.status, 200);
    const job = await waitJob();
    assert.strictEqual(job.exit, 0, job.log);
    const env = fs.readFileSync(path.join(repo, '.agent-factory.env'), 'utf8');
    assert.match(env, /^FACTORY_TEST_CMD=pytest -q$/m);
    assert.doesNotMatch(env, /sk-secret/);
    assert.match(fs.readFileSync(creds, 'utf8'), /^ANTHROPIC_API_KEY=sk-secret-1$/m);
    const s = await fetch(`http://127.0.0.1:${port}/api/state`).then((x) => x.text());
    assert.doesNotMatch(s, /sk-secret/);
    assert.strictEqual(JSON.parse(s).secretsSet.ANTHROPIC_API_KEY, true);
  });

  await test('run: starts run-local.sh and shows its output; nothing waits for approval', async () => {
    assert.strictEqual((await post(port, '/api/run', { work: '--help' })).status, 400);
    assert.strictEqual((await post(port, '/api/run', { work: 'nonsense' })).status, 200);
    const job = await waitJob();
    assert.notStrictEqual(job.exit, 0);
    assert.match(job.log, /factory: /);
    assert.strictEqual((await post(port, '/api/answer', { yes: true })).status, 409);
  });

  p.kill();
  fs.rmSync(dir, { recursive: true, force: true });
  console.log(fails ? `${fails} failed` : 'all passed');
  process.exit(fails ? 1 : 0);
})();
