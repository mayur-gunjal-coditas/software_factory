#!/usr/bin/env node
// Local dashboard: serves docs/, proxies the three GitHub reads the board needs, and
// lets you approve (merge) or reject a factory PR. GITHUB_TOKEN stays on this server.
//   GITHUB_TOKEN=... node local/server.js     then open http://localhost:8080/?repo=owner/name
// No dependencies. Node 18+ (global fetch).
'use strict';
const http = require('http');
const fs = require('fs');
const path = require('path');

const PORT = Number(process.env.PORT || 8080);
const HOST = process.env.HOST || '127.0.0.1'; // local only unless you say otherwise
const TOKEN = process.env.GITHUB_TOKEN || '';
const GITHUB_API = process.env.GITHUB_API || 'https://api.github.com'; // overridable for tests
const DOCS = path.join(__dirname, '..', 'docs');

// Fixed file list: nothing else under docs/ (or outside it) can be requested.
const FILES = {
  '/': ['index.html', 'text/html'],
  '/index.html': ['index.html', 'text/html'],
  '/board.js': ['board.js', 'text/javascript'],
  '/app.js': ['app.js', 'text/javascript'],
};
// The token may only be spent on these reads...
const ALLOWED = /^\/repos\/[\w.-]+\/[\w.-]+\/(issues|pulls|actions\/workflows\/factory\.yml\/runs)$/;
const ALLOWED_QUERY = ['state', 'per_page'];
// ...and on these two actions, only for a factory/issue-N pull request.
const REPO_RE = /^[\w.-]+\/[\w.-]+$/;
const SHA_RE = /^[0-9a-f]{40}$/;

function send(res, status, type, body, extra) {
  res.writeHead(status, {
    'Content-Type': type + '; charset=utf-8',
    'X-Content-Type-Options': 'nosniff',
    'Cache-Control': 'no-store',
    ...extra,
  });
  res.end(body);
}
const sendJson = (res, status, obj) => send(res, status, 'application/json', JSON.stringify(obj));

function gh(method, route, body) {
  const headers = { Accept: 'application/vnd.github+json', 'User-Agent': 'agent-factory-local' };
  if (TOKEN) headers.Authorization = 'Bearer ' + TOKEN;
  if (body) headers['Content-Type'] = 'application/json';
  return fetch(GITHUB_API + route, { method, headers, body: body ? JSON.stringify(body) : undefined });
}

async function proxy(res, url) {
  const ghPath = url.pathname.slice('/gh'.length);
  if (!ALLOWED.test(ghPath)) return send(res, 404, 'text/plain', 'Not an allowed GitHub path');
  const query = new URLSearchParams();
  for (const k of ALLOWED_QUERY) if (url.searchParams.has(k)) query.set(k, url.searchParams.get(k));
  try {
    const r = await gh('GET', ghPath + '?' + query);
    const left = r.headers.get('x-ratelimit-remaining');
    send(res, r.status, 'application/json', await r.text(), left !== null ? { 'X-RateLimit-Remaining': left } : {});
  } catch (e) {
    send(res, 502, 'text/plain', 'Could not reach GitHub: ' + e.message);
  }
}

// A write must come from this page: our own Host (blocks DNS rebinding), our own Origin
// (blocks other sites), and a custom header (forces a CORS preflight, which we never grant).
function fromThisPage(req) {
  const port = server.address().port;
  const own = [`127.0.0.1:${port}`, `localhost:${port}`];
  if (!own.includes(req.headers.host)) return false;
  if (req.headers.origin && !own.map((h) => 'http://' + h).includes(req.headers.origin)) return false;
  return req.headers['x-agent-factory'] === '1';
}

function readJson(req) {
  return new Promise((resolve, reject) => {
    let body = '';
    req.on('data', (d) => {
      body += d;
      if (body.length > 10000) reject(new Error('body too large'));
    });
    req.on('end', () => {
      try { resolve(JSON.parse(body)); } catch { reject(new Error('body is not JSON')); }
    });
  });
}

// Loads the PR and checks it is the open factory PR for this issue.
async function factoryPr(repo, issue, pr) {
  const r = await gh('GET', `/repos/${repo}/pulls/${pr}`);
  if (!r.ok) return { error: [r.status, `Could not read PR #${pr} (GitHub said ${r.status}).`] };
  const p = await r.json();
  if (p.head.ref !== `factory/issue-${issue}`) return { error: [400, `PR #${pr} is not the factory PR for issue #${issue}.`] };
  if (p.state !== 'open') return { error: [409, `PR #${pr} is already ${p.merged_at ? 'merged' : 'closed'}.`] };
  return { p };
}

async function act(req, res, action) {
  if (!fromThisPage(req)) return sendJson(res, 403, { message: 'Only the dashboard page can do this.' });
  if (!TOKEN) return sendJson(res, 400, { message: 'Start the server with a GITHUB_TOKEN that can write to the repo.' });
  let b;
  try { b = await readJson(req); } catch (e) { return sendJson(res, 400, { message: e.message }); }
  const { repo, issue, pr, sha } = b;
  if (!REPO_RE.test(repo || '') || !Number.isInteger(issue) || !Number.isInteger(pr) || issue < 1 || pr < 1) {
    return sendJson(res, 400, { message: 'Bad request.' });
  }
  try {
    const { p, error } = await factoryPr(repo, issue, pr);
    if (error) return sendJson(res, error[0], { message: error[1] });

    if (action === 'approve') {
      if (!SHA_RE.test(sha || '')) return sendJson(res, 400, { message: 'Bad request.' });
      if (p.head.sha !== sha) return sendJson(res, 409, { message: `PR #${pr} changed after you loaded it. Refresh and review again.` });
      // GitHub also refuses the merge if the head moves between this check and the merge.
      const m = await gh('PUT', `/repos/${repo}/pulls/${pr}/merge`, { merge_method: 'squash', sha });
      const body = await m.json().catch(() => ({}));
      if (!m.ok) return sendJson(res, m.status, { message: `GitHub refused the merge: ${body.message || m.status}` });
      return sendJson(res, 200, { message: `Merged PR #${pr}. Issue #${issue} closes with it.` });
    }

    // reject: say so on the PR, and hand the issue to a person.
    const c = await gh('POST', `/repos/${repo}/issues/${pr}/comments`, {
      body: 'Rejected from the agent-factory dashboard. The pull request stays open for a person to change or close.',
    });
    if (!c.ok) return sendJson(res, c.status, { message: `Could not comment on PR #${pr} (GitHub said ${c.status}).` });
    await gh('DELETE', `/repos/${repo}/issues/${issue}/labels/${encodeURIComponent('factory:verify')}`);
    const l = await gh('POST', `/repos/${repo}/issues/${issue}/labels`, { labels: ['factory:needs-human'] });
    if (!l.ok) return sendJson(res, l.status, { message: `Commented, but could not relabel issue #${issue}.` });
    return sendJson(res, 200, { message: `Rejected PR #${pr}. Issue #${issue} moved to Needs human.` });
  } catch (e) {
    return sendJson(res, 502, { message: 'Could not reach GitHub: ' + e.message });
  }
}

const server = http.createServer((req, res) => {
  const url = new URL(req.url, 'http://local');
  if (req.method === 'POST' && (url.pathname === '/act/approve' || url.pathname === '/act/reject')) {
    return act(req, res, url.pathname.slice('/act/'.length));
  }
  if (req.method !== 'GET') return send(res, 405, 'text/plain', 'Not allowed');
  if (url.pathname.startsWith('/gh/')) return proxy(res, url);
  if (url.pathname === '/config.js') {
    return send(res, 200, 'text/javascript', `window.AF_API = '/gh';\nwindow.AF_ACTIONS = ${Boolean(TOKEN)};\n`);
  }
  const file = FILES[url.pathname];
  if (!file) return send(res, 404, 'text/plain', 'Not found');
  fs.readFile(path.join(DOCS, file[0]), (err, data) =>
    err ? send(res, 500, 'text/plain', 'Could not read ' + file[0]) : send(res, 200, file[1], data));
});

server.listen(PORT, HOST, () => {
  const { port } = server.address();
  console.log(`agent-factory dashboard on http://${HOST === '0.0.0.0' ? 'localhost' : HOST}:${port}/`);
  if (!TOKEN) console.log('No GITHUB_TOKEN: read-only, and GitHub allows 60 reads an hour (3 per refresh).');
});
