// Tests local/server.js and local/superplane/import.js against fake GitHub and SuperPlane servers.
// Run: node tests/local.test.js
'use strict';
const assert = require('assert');
const http = require('http');
const path = require('path');
const { spawn } = require('child_process');

const root = path.join(__dirname, '..');
let fails = 0;
async function test(name, fn) {
  try {
    await fn();
    console.log('  ok   ' + name);
  } catch (e) {
    fails += 1;
    console.log('  FAIL ' + name + '\n       ' + e.message);
  }
}

// A fake HTTP server that records requests and answers from a handler.
function fake(handler) {
  const seen = [];
  const server = http.createServer((req, res) => {
    let body = '';
    req.on('data', (d) => (body += d)).on('end', () => {
      seen.push({ method: req.method, url: req.url, auth: req.headers.authorization, body });
      const [status, json, headers] = handler(req.method, req.url, body);
      res.writeHead(status, { 'Content-Type': 'application/json', ...headers });
      res.end(JSON.stringify(json));
    });
  });
  return new Promise((r) => server.listen(0, '127.0.0.1', () =>
    r({ seen, server, url: 'http://127.0.0.1:' + server.address().port })));
}

function run(script, env) {
  return new Promise((resolve) => {
    const p = spawn(process.execPath, [path.join(root, script)], { env: { ...process.env, ...env } });
    let out = '';
    let err = '';
    p.stdout.on('data', (d) => (out += d));
    p.stderr.on('data', (d) => (err += d));
    p.on('close', (code) => resolve({ code, out, err }));
  });
}

function startServer(env) {
  return new Promise((resolve, reject) => {
    const p = spawn(process.execPath, [path.join(root, 'local/server.js')], { env: { ...process.env, PORT: '0', ...env } });
    p.stdout.on('data', (d) => {
      const m = /http:\/\/[\d.]+:(\d+)\//.exec(String(d));
      if (m) resolve({ p, url: 'http://127.0.0.1:' + m[1] });
    });
    p.on('error', reject);
  });
}

(async () => {
  console.log('local/server.js');
  const gh = await fake((method, url) => [200, url.includes('/issues') ? [{ number: 1 }] : [], { 'X-RateLimit-Remaining': '4999' }]);
  const srv = await startServer({ GITHUB_TOKEN: 't0k', GITHUB_API: gh.url });
  const get = (p, opts) => fetch(srv.url + p, opts);

  await test('serves the page and the fixed script list', async () => {
    assert.match(await (await get('/')).text(), /agent-factory board/);
    assert.strictEqual((await get('/board.js')).status, 200);
    assert.match(await (await get('/config.js')).text(), /AF_API = '\/gh'/);
  });

  await test('nothing outside the file list is served', async () => {
    for (const p of ['/../package.json', '/%2e%2e/README.md', '/README.md', '/local/server.js']) {
      assert.strictEqual((await get(p)).status, 404, p);
    }
  });

  await test('proxies an allowed read with the server token and filtered query', async () => {
    const res = await get('/gh/repos/o/r/issues?state=all&per_page=100&evil=1');
    assert.strictEqual(res.status, 200);
    assert.deepStrictEqual(await res.json(), [{ number: 1 }]);
    assert.strictEqual(res.headers.get('x-ratelimit-remaining'), '4999');
    const last = gh.seen[gh.seen.length - 1];
    assert.strictEqual(last.auth, 'Bearer t0k');
    assert.strictEqual(last.url, '/repos/o/r/issues?state=all&per_page=100');
  });

  await test('the token cannot be spent on other GitHub paths or methods', async () => {
    const before = gh.seen.length;
    for (const p of ['/gh/user', '/gh/repos/o/r/collaborators', '/gh/repos/o/r/actions/workflows/other.yml/runs', '/gh/repos/o/r/issues/1']) {
      assert.strictEqual((await get(p)).status, 404, p);
    }
    assert.strictEqual((await get('/gh/repos/o/r/issues', { method: 'POST' })).status, 405);
    assert.strictEqual(gh.seen.length, before, 'no request reached GitHub');
  });
  srv.p.kill();
  gh.server.close();

  console.log('local/superplane/import.js');
  const sp = await fake((method, url) => {
    if (url === '/api/v1/me') return [200, { user: { organizationId: 'org1' } }];
    if (url === '/api/v1/organizations/org1/integrations') {
      return [200, { integrations: [
        { metadata: { id: 'int-1', name: 'my "gh"', integrationName: 'github' } },
        { metadata: { id: 'int-2', name: 'chat', integrationName: 'slack' } },
      ] }];
    }
    if (method === 'POST' && url === '/api/v1/canvases') return [200, { canvas: { metadata: { id: 'c1' } } }];
    return [200, {}];
  });

  await test('creates, stages and commits the canvas with values filled in', async () => {
    const r = await run('local/superplane/import.js', { SUPERPLANE_URL: sp.url, SUPERPLANE_TOKEN: 'sp-tok', FACTORY_REPO: 'o/r' });
    assert.strictEqual(r.code, 0, r.err);
    assert.deepStrictEqual(sp.seen.map((s) => s.method + ' ' + s.url), [
      'GET /api/v1/me',
      'GET /api/v1/organizations/org1/integrations',
      'POST /api/v1/canvases',
      'PUT /api/v1/canvases/c1/staging',
      'POST /api/v1/canvases/c1/staging/commit',
    ]);
    assert.ok(sp.seen.every((s) => s.auth === 'Bearer sp-tok'));
    const op = JSON.parse(sp.seen[3].body).operations[0];
    assert.strictEqual(op.path, 'canvas.yaml');
    const yaml = Buffer.from(op.content, 'base64').toString();
    assert.ok(!/__[A-Z_]+__/.test(yaml), 'no placeholders left');
    assert.match(yaml, /repository: "o\/r"/);
    assert.match(yaml, /id: "int-1"/);
    assert.match(yaml, /name: "my \\"gh\\""/, 'names are quoted safely');
  });

  await test('refuses a bad repo before calling SuperPlane', async () => {
    const before = sp.seen.length;
    const r = await run('local/superplane/import.js', { SUPERPLANE_URL: sp.url, SUPERPLANE_TOKEN: 'x', FACTORY_REPO: 'o/r\nx: 1' });
    assert.strictEqual(r.code, 1);
    assert.match(r.err, /FACTORY_REPO/);
    assert.strictEqual(sp.seen.length, before);
  });

  await test('stops when the named GitHub connection does not exist', async () => {
    const r = await run('local/superplane/import.js', { SUPERPLANE_URL: sp.url, SUPERPLANE_TOKEN: 'x', FACTORY_REPO: 'o/r', SUPERPLANE_INTEGRATION: 'nope' });
    assert.strictEqual(r.code, 1);
    assert.match(r.err, /no GitHub connection/);
  });
  sp.server.close();

  if (fails) {
    console.log(fails + ' failed');
    process.exit(1);
  }
  console.log('all passed');
})();
