// Tests Settings > LLM configuration: scripts/lib/llm.js (test, list models, resolve) against a fake
// provider, and the console's routes for adding a provider, a model, testing, and deleting.
// Never calls a real model. Run: node tests/llm.test.js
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

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'llm-'));
const home = path.join(dir, 'home');
process.env.FACTORY_HOME = home; // before the library reads it
process.env.ANTHROPIC_API_KEY = '';
const LLM = require('../scripts/lib/llm.js');

// A fake provider: both the OpenAI-style and the Anthropic-style endpoints; it needs the key "good-key".
const seen = [];
const fake = http.createServer((req, res) => {
  let body = '';
  req.on('data', (d) => (body += d)).on('end', () => {
    seen.push({ method: req.method, url: req.url, auth: req.headers.authorization || req.headers['x-api-key'] || '', body });
    const send = (code, obj) => { res.writeHead(code, { 'content-type': 'application/json' }); res.end(JSON.stringify(obj)); };
    const key = (req.headers.authorization || '').replace('Bearer ', '') || req.headers['x-api-key'] || '';
    if (req.url.startsWith('/slow')) return; // never answers
    if (key !== 'good-key' && !req.url.startsWith('/open/')) return send(401, { error: { message: 'Invalid API key good-wrong' } });
    const u = req.url.replace(/^\/open/, '');
    if (u === '/v1/models') return send(200, { data: [{ id: 'm-b' }, { id: 'm-a' }] });
    if (u === '/v1/chat/completions') return send(JSON.parse(body).model === 'missing' ? 404 : 200, JSON.parse(body).model === 'missing' ? { error: { message: 'model not found' } } : { choices: [{ message: { content: 'ok' } }] });
    if (u === '/v1/messages') return send(200, { content: [{ text: 'ok' }] });
    send(404, { error: { message: 'no route' } });
  });
});

function post(port, route, body, headers) {
  return new Promise((resolve, reject) => {
    const data = JSON.stringify(body);
    const req = http.request({ host: '127.0.0.1', port, path: route, method: 'POST', headers: {
      'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(data), Host: `127.0.0.1:${port}`, 'X-Agent-Factory': '1', ...headers,
    } }, (res) => { let out = ''; res.on('data', (d) => (out += d)).on('end', () => resolve({ status: res.statusCode, body: JSON.parse(out || '{}') })); });
    req.on('error', reject);
    req.end(data);
  });
}

(async () => {
  await new Promise((r) => fake.listen(0, '127.0.0.1', r));
  const base = `http://127.0.0.1:${fake.address().port}`;

  console.log('scripts/lib/llm.js');
  await test('test: a good key and model answer; the result says so', async () => {
    const r = await LLM.test({ kind: 'openai_compatible', base_url: base, api_key: 'good-key' }, 'm-a');
    assert.strictEqual(r.ok, true, r.detail);
    assert.match(r.detail, /m-a answered/);
    assert.strictEqual(seen.at(-1).url, '/v1/chat/completions'); // /v1 added to the base URL
  });
  await test('test: a wrong key fails with the provider\'s reason, and the key is never in the message', async () => {
    const r = await LLM.test({ kind: 'openai_compatible', base_url: base + '/v1', api_key: 'good-wrong' }, 'm-a');
    assert.strictEqual(r.ok, false);
    assert.match(r.detail, /HTTP 401/);
    assert.ok(!r.detail.includes('good-wrong'), r.detail);
  });
  await test('test: an unknown model, an Anthropic provider, a dead address', async () => {
    assert.match((await LLM.test({ kind: 'openai_compatible', base_url: base, api_key: 'good-key' }, 'missing')).detail, /model not found/);
    const a = await LLM.test({ kind: 'anthropic', base_url: base, api_key: 'good-key' }, 'claude-x');
    assert.strictEqual(a.ok, true, a.detail);
    assert.strictEqual(seen.at(-1).url, '/v1/messages');
    const none = await LLM.test({ kind: 'anthropic', base_url: '' }, 'claude-x');
    assert.match(none.detail, /No API key/);
    const dead = await LLM.test({ kind: 'openai_compatible', base_url: 'http://127.0.0.1:1', api_key: '' }, 'x');
    assert.strictEqual(dead.ok, false);
    assert.match(dead.detail, /Could not reach/);
  });
  await test('list models: sorted ids from the provider; an error is explained', async () => {
    assert.deepStrictEqual(await LLM.remoteModels({ kind: 'openai_compatible', base_url: base, api_key: 'good-key' }), ['m-a', 'm-b']);
    await assert.rejects(LLM.remoteModels({ kind: 'openai_compatible', base_url: base, api_key: 'nope' }), /HTTP 401/);
  });

  console.log('local/studio.js: Settings > LLM configuration');
  const repo = path.join(dir, 'repo');
  fs.mkdirSync(repo);
  execFileSync('git', ['init', '-q', '-b', 'main'], { cwd: repo });
  const child = spawn(process.execPath, [path.join(root, 'local/studio.js')], {
    cwd: repo, env: { ...process.env, PORT: '0', FACTORY_NO_BROWSER: '1', FACTORY_HOME: home, FACTORY_LLM_CONFIG: '', ANTHROPIC_API_KEY: '' },
  });
  const port = await new Promise((resolve, reject) => {
    child.stdout.on('data', (d) => { const m = /localhost:(\d+)\//.exec(String(d)); if (m) resolve(Number(m[1])); });
    child.on('exit', () => reject(new Error('studio.js exited')));
  });
  const state = () => fetch(`http://127.0.0.1:${port}/api/state`).then((r) => r.text());
  let pid;

  try {
    await test('add a provider: the key is stored, never sent back to the page, and the file is not world-readable', async () => {
      const r = await post(port, '/api/llm-provider', { op: 'add', name: 'My Local', kind: 'openai_compatible', base_url: base, api_key: 'good-key' });
      assert.strictEqual(r.status, 200, JSON.stringify(r.body));
      pid = r.body.id;
      assert.strictEqual(pid, 'my-local');
      const s = await state();
      assert.ok(!s.includes('good-key'), 'key leaked to the page');
      const p = JSON.parse(s).llm.providers[0];
      assert.strictEqual(p.key_set, true);
      assert.strictEqual(p.configured, true);
      assert.deepStrictEqual(p.agents, ['opencode', 'codex']);
      assert.match(fs.readFileSync(path.join(home, 'llm.json'), 'utf8'), /good-key/);
      if (process.platform !== 'win32') assert.strictEqual(fs.statSync(path.join(home, 'llm.json')).mode & 0o077, 0);
      assert.ok(JSON.parse(s).llm.presets.some((x) => x.id === 'ollama'));
    });
    await test('validation: needs a name, a known kind, a base URL for OpenAI-compatible, one-line values', async () => {
      for (const b of [{ name: '', kind: 'anthropic' }, { name: 'x', kind: 'bogus' }, { name: 'x', kind: 'openai_compatible' },
        { name: 'x', kind: 'openai_compatible', base_url: 'ftp://nope' }, { name: 'x', kind: 'anthropic', api_key: 'a\nb' }]) {
        assert.strictEqual((await post(port, '/api/llm-provider', { op: 'add', ...b })).status, 400, JSON.stringify(b));
      }
      const again = await post(port, '/api/llm-provider', { op: 'add', name: 'My Local', kind: 'anthropic' });
      assert.strictEqual(again.body.id, 'my-local-2'); // same name: a new id
      assert.strictEqual((await post(port, '/api/llm-provider', { op: 'delete', id: 'my-local-2' })).status, 200);
    });
    await test('writes need the page header, our Host and our Origin', async () => {
      assert.strictEqual((await post(port, '/api/llm-provider', { op: 'add', name: 'x', kind: 'anthropic' }, { 'X-Agent-Factory': '' })).status, 403);
      assert.strictEqual((await post(port, '/api/llm-test', { provider: pid }, { Origin: 'http://evil.example' })).status, 403);
      assert.strictEqual((await post(port, '/api/llm-remote', { provider: pid }, { Host: 'evil.example' })).status, 403);
    });
    await test('fetch the provider\'s model list, add a model, no duplicates', async () => {
      assert.deepStrictEqual((await post(port, '/api/llm-remote', { provider: pid })).body.items, ['m-a', 'm-b']);
      const r = await post(port, '/api/llm-model', { op: 'add', provider: pid, model_name: 'm-a', display_name: 'Model A' });
      assert.strictEqual(r.status, 200, JSON.stringify(r.body));
      assert.strictEqual(r.body.ref, 'llm:my-local/m-a');
      assert.strictEqual((await post(port, '/api/llm-model', { op: 'add', provider: pid, model_name: 'm-a' })).status, 409);
      assert.strictEqual((await post(port, '/api/llm-model', { op: 'add', provider: 'nope', model_name: 'x' })).status, 404);
    });
    await test('test a model: the result is kept and shown, with a failure explained', async () => {
      const ok = await post(port, '/api/llm-test', { provider: pid, model_name: 'm-a' });
      assert.strictEqual(ok.body.ok, true, JSON.stringify(ok.body));
      assert.strictEqual(JSON.parse(await state()).llm.models[0].last_test.ok, true);
      await post(port, '/api/llm-provider', { op: 'update', id: pid, api_key: 'wrong' });
      const bad = await post(port, '/api/llm-test', { provider: pid });
      assert.strictEqual(bad.body.ok, false);
      assert.match(bad.body.detail, /HTTP 401/);
      assert.ok(!(await state()).includes('wrong'));
      assert.strictEqual(JSON.parse(await state()).llm.models[0].last_test.ok, false);
      await post(port, '/api/llm-provider', { op: 'update', id: pid, api_key: 'good-key' });
      assert.strictEqual((await post(port, '/api/llm-test', { provider: pid })).body.ok, true);
    });
    await test('testing a provider with no models asks for one first', async () => {
      const r = await post(port, '/api/llm-provider', { op: 'add', name: 'Empty', kind: 'openai_compatible', base_url: base });
      const t = await post(port, '/api/llm-test', { provider: r.body.id });
      assert.strictEqual(t.status, 400);
      assert.match(t.body.message, /Add a model/);
      await post(port, '/api/llm-provider', { op: 'delete', id: r.body.id });
    });
    await test('resolve: a reference becomes the agent\'s model and environment; a plain model passes through', async () => {
      const key = (agent, ref) => { const r = LLM.resolve(agent, ref); return r; };
      assert.deepStrictEqual(key('claude', 'opus'), { model: 'opus', env: {} });
      const oc = key('opencode', 'llm:my-local/m-a');
      assert.strictEqual(oc.model, 'my-local/m-a');
      assert.strictEqual(oc.env.FACTORY_LLM_API_KEY, 'good-key');
      assert.strictEqual(JSON.parse(oc.env.OPENCODE_CONFIG_CONTENT).provider['my-local'].options.baseURL, base + '/v1');
      const cx = key('codex', 'llm:my-local/m-a');
      assert.deepStrictEqual(cx, { model: 'm-a', env: { OPENAI_API_KEY: 'good-key', OPENAI_BASE_URL: base + '/v1' } });
      assert.throws(() => key('claude', 'llm:my-local/m-a'), /cannot use/);
      assert.throws(() => key('opencode', 'llm:my-local/other'), /not set up on this computer/);
      assert.strictEqual(LLM.label('llm:my-local/m-a'), 'Model A (My Local)');
    });
    await test('the command line used by run-local.sh gives the same answers; errors exit 2', async () => {
      const run = (...a) => execFileSync(process.execPath, [path.join(root, 'scripts/lib/llm.js'), ...a], { env: process.env, encoding: 'utf8' });
      assert.strictEqual(run('model', 'codex', 'llm:my-local/m-a'), 'm-a');
      assert.deepStrictEqual(run('env', 'codex', 'llm:my-local/m-a').split('\0').filter(Boolean), ['OPENAI_API_KEY=good-key', `OPENAI_BASE_URL=${base}/v1`]);
      assert.throws(() => execFileSync(process.execPath, [path.join(root, 'scripts/lib/llm.js'), 'model', 'claude', 'llm:my-local/m-a'], { env: process.env, stdio: 'pipe' }), (e) => e.status === 2);
    });
    await test('a model or provider a project uses is not deleted; a disabled one cannot run', async () => {
      fs.writeFileSync(path.join(repo, '.agent-factory.env'), 'FACTORY_AGENT=opencode\nFACTORY_MODEL=llm:my-local/m-a\n');
      const m = await post(port, '/api/llm-model', { op: 'delete', provider: pid, model_name: 'm-a' });
      assert.strictEqual(m.status, 409);
      assert.match(m.body.message, /repo/);
      assert.strictEqual((await post(port, '/api/llm-provider', { op: 'delete', id: pid })).status, 409);
      await post(port, '/api/llm-model', { op: 'update', provider: pid, model_name: 'm-a', enabled: false });
      assert.throws(() => LLM.resolve('opencode', 'llm:my-local/m-a'), /turned off/);
      fs.rmSync(path.join(repo, '.agent-factory.env'));
      await post(port, '/api/llm-model', { op: 'update', provider: pid, model_name: 'm-a', enabled: true });
    });
    await test('edit and remove the key; delete the model, then the provider', async () => {
      await post(port, '/api/llm-provider', { op: 'update', id: pid, name: 'Renamed', clear_key: true });
      const p = JSON.parse(await state()).llm.providers[0];
      assert.strictEqual(p.name, 'Renamed');
      assert.strictEqual(p.key_set, false);
      assert.strictEqual((await post(port, '/api/llm-model', { op: 'delete', provider: pid, model_name: 'm-a' })).status, 200);
      assert.strictEqual((await post(port, '/api/llm-provider', { op: 'delete', id: pid })).status, 200);
      assert.deepStrictEqual(JSON.parse(await state()).llm.providers, []);
    });
    await test('Settings page carries the LLM configuration section', async () => {
      const html = await (await fetch(`http://127.0.0.1:${port}/`)).text();
      assert.match(html, /LLM configuration/);
      assert.match(html, /\/api\/llm-test/);
    });
  } finally {
    child.kill();
    fake.closeAllConnections();
    fake.close();
  }
  console.log(fails ? `${fails} failed` : 'all passed');
  process.exit(fails ? 1 : 0);
})();
