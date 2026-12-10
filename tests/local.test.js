// Tests local/server.js against a fake GitHub: static files, the read proxy, and the
// approve/reject actions with their guards. Run: node tests/local.test.js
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

// A fake GitHub that records requests and answers from a handler.
function fakeGitHub(handler) {
  const seen = [];
  const server = http.createServer((req, res) => {
    let body = '';
    req.on('data', (d) => (body += d)).on('end', () => {
      seen.push({ method: req.method, url: req.url, auth: req.headers.authorization, body: body ? JSON.parse(body) : null });
      const [status, json, headers] = handler(req.method, req.url, body);
      res.writeHead(status, { 'Content-Type': 'application/json', ...headers });
      res.end(JSON.stringify(json));
    });
  });
  return new Promise((r) => server.listen(0, '127.0.0.1', () =>
    r({ seen, server, url: 'http://127.0.0.1:' + server.address().port })));
}

function startServer(env) {
  return new Promise((resolve, reject) => {
    const p = spawn(process.execPath, [path.join(root, 'local/server.js')], { env: { ...process.env, PORT: '0', ...env } });
    p.stdout.on('data', (d) => {
      const m = /http:\/\/[\d.]+:(\d+)\//.exec(String(d));
      if (m) resolve({ p, port: Number(m[1]), url: 'http://127.0.0.1:' + m[1] });
    });
    p.on('error', reject);
  });
}

// Raw POST so a test can set Host and Origin, which fetch does not allow.
function post(port, route, body, headers) {
  return new Promise((resolve, reject) => {
    const data = JSON.stringify(body);
    const req = http.request({ host: '127.0.0.1', port, path: route, method: 'POST', headers: {
      'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(data),
      Host: `127.0.0.1:${port}`, Origin: `http://127.0.0.1:${port}`, 'X-Agent-Factory': '1', ...headers,
    } }, (res) => {
      let out = '';
      res.on('data', (d) => (out += d)).on('end', () => resolve({ status: res.statusCode, body: JSON.parse(out || '{}') }));
    });
    req.on('error', reject);
    req.end(data);
  });
}

const SHA = 'a'.repeat(40);
const pr = { number: 101, state: 'open', merged_at: null, head: { ref: 'factory/issue-1', sha: SHA } };

(async () => {
  const gh = await fakeGitHub((method, url) => {
    if (method === 'GET' && url === '/repos/o/r/pulls/101') return [200, pr];
    if (method === 'GET' && url === '/repos/o/r/pulls/7') return [200, { ...pr, number: 7, head: { ref: 'feature/x', sha: SHA } }];
    if (method === 'PUT' && url === '/repos/o/r/pulls/101/merge') return [200, { merged: true }];
    if (method === 'GET') return [200, url.includes('/issues') ? [{ number: 1 }] : [], { 'X-RateLimit-Remaining': '4999' }];
    return [200, {}];
  });
  const srv = await startServer({ GITHUB_TOKEN: 't0k', GITHUB_API: gh.url });
  const get = (p, opts) => fetch(srv.url + p, opts);
  const since = () => { const n = gh.seen.length; return () => gh.seen.slice(n); };
  const ok = { repo: 'o/r', issue: 1, pr: 101, sha: SHA };

  console.log('local/server.js: pages and reads');

  await test('serves the page and the fixed script list', async () => {
    assert.match(await (await get('/')).text(), /agent-factory board/);
    assert.strictEqual((await get('/board.js')).status, 200);
    const cfg = await (await get('/config.js')).text();
    assert.match(cfg, /AF_API = '\/gh'/);
    assert.match(cfg, /AF_ACTIONS = true/);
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

  await test('the token cannot be spent on other GitHub reads or methods', async () => {
    const calls = since();
    for (const p of ['/gh/user', '/gh/repos/o/r/collaborators', '/gh/repos/o/r/actions/workflows/other.yml/runs', '/gh/repos/o/r/issues/1']) {
      assert.strictEqual((await get(p)).status, 404, p);
    }
    assert.strictEqual((await get('/gh/repos/o/r/issues', { method: 'POST' })).status, 405);
    assert.deepStrictEqual(calls(), [], 'nothing reached GitHub');
  });

  console.log('local/server.js: approve and reject');

  await test('approve squash-merges the factory PR, pinned to the reviewed commit', async () => {
    const calls = since();
    const r = await post(srv.port, '/act/approve', ok);
    assert.strictEqual(r.status, 200, JSON.stringify(r.body));
    const merge = calls().find((c) => c.method === 'PUT');
    assert.strictEqual(merge.url, '/repos/o/r/pulls/101/merge');
    assert.deepStrictEqual(merge.body, { merge_method: 'squash', sha: SHA });
    assert.strictEqual(merge.auth, 'Bearer t0k');
  });

  await test('approve refuses when the PR moved after it was reviewed', async () => {
    const calls = since();
    const r = await post(srv.port, '/act/approve', { ...ok, sha: 'b'.repeat(40) });
    assert.strictEqual(r.status, 409);
    assert.ok(!calls().some((c) => c.method === 'PUT'), 'no merge');
  });

  await test('actions only touch the factory PR for that issue', async () => {
    const calls = since();
    const r = await post(srv.port, '/act/approve', { ...ok, pr: 7 });
    assert.strictEqual(r.status, 400);
    assert.ok(!calls().some((c) => c.method !== 'GET'), 'no write');
  });

  await test('other websites cannot trigger an action', async () => {
    const calls = since();
    const attempts = [
      { Origin: 'https://evil.example' },                 // cross-site form or fetch
      { Host: 'evil.example:80' },                        // DNS rebinding
      { 'X-Agent-Factory': '' },                          // simple request without the custom header
    ];
    for (const h of attempts) {
      assert.strictEqual((await post(srv.port, '/act/approve', ok, h)).status, 403, JSON.stringify(h));
    }
    assert.deepStrictEqual(calls(), [], 'nothing reached GitHub');
  });

  await test('bad input is refused before GitHub is called', async () => {
    const calls = since();
    for (const b of [{ ...ok, repo: 'o/r/../x' }, { ...ok, issue: '1' }, { ...ok, pr: -1 }, { ...ok, sha: 'abc' }]) {
      assert.strictEqual((await post(srv.port, '/act/approve', b)).status, 400, JSON.stringify(b));
    }
    assert.ok(!calls().some((c) => c.method !== 'GET'), 'no write');
  });

  await test('reject comments on the PR and moves the issue to Needs human', async () => {
    const calls = since();
    const r = await post(srv.port, '/act/reject', { repo: 'o/r', issue: 1, pr: 101 });
    assert.strictEqual(r.status, 200, JSON.stringify(r.body));
    const writes = calls().filter((c) => c.method !== 'GET').map((c) => c.method + ' ' + c.url);
    assert.deepStrictEqual(writes, [
      'POST /repos/o/r/issues/101/comments',
      'DELETE /repos/o/r/issues/1/labels/factory%3Averify',
      'POST /repos/o/r/issues/1/labels',
    ]);
    assert.deepStrictEqual(calls().pop().body, { labels: ['factory:needs-human'] });
  });
  srv.p.kill();

  await test('without a token the page is read-only', async () => {
    const ro = await startServer({ GITHUB_TOKEN: '', GITHUB_API: gh.url });
    assert.match(await (await fetch(ro.url + '/config.js')).text(), /AF_ACTIONS = false/);
    assert.strictEqual((await post(ro.port, '/act/approve', ok)).status, 400);
    ro.p.kill();
  });
  gh.server.close();

  if (fails) {
    console.log(fails + ' failed');
    process.exit(1);
  }
  console.log('all passed');
})();
