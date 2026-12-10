#!/usr/bin/env node
// Local dashboard: serves docs/ and proxies the three GitHub reads it needs,
// adding GITHUB_TOKEN on the server so the browser never holds it.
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
// The token may only be spent on these reads.
const ALLOWED = /^\/repos\/[\w.-]+\/[\w.-]+\/(issues|pulls|actions\/workflows\/factory\.yml\/runs)$/;
const ALLOWED_QUERY = ['state', 'per_page'];

function send(res, status, type, body, extra) {
  res.writeHead(status, {
    'Content-Type': type + '; charset=utf-8',
    'X-Content-Type-Options': 'nosniff',
    'Cache-Control': 'no-store',
    ...extra,
  });
  res.end(body);
}

async function proxy(req, res, url) {
  const ghPath = url.pathname.slice('/gh'.length);
  if (!ALLOWED.test(ghPath)) return send(res, 404, 'text/plain', 'Not an allowed GitHub path');
  const query = new URLSearchParams();
  for (const k of ALLOWED_QUERY) if (url.searchParams.has(k)) query.set(k, url.searchParams.get(k));
  const headers = { Accept: 'application/vnd.github+json', 'User-Agent': 'agent-factory-local' };
  if (TOKEN) headers.Authorization = 'Bearer ' + TOKEN;
  try {
    const gh = await fetch(GITHUB_API + ghPath + '?' + query, { headers });
    const left = gh.headers.get('x-ratelimit-remaining');
    send(res, gh.status, 'application/json', await gh.text(),
      left !== null ? { 'X-RateLimit-Remaining': left } : {});
  } catch (e) {
    send(res, 502, 'text/plain', 'Could not reach GitHub: ' + e.message);
  }
}

const server = http.createServer((req, res) => {
  if (req.method !== 'GET') return send(res, 405, 'text/plain', 'GET only');
  const url = new URL(req.url, 'http://local');
  if (url.pathname.startsWith('/gh/')) return proxy(req, res, url);
  if (url.pathname === '/config.js') return send(res, 200, 'text/javascript', "window.AF_API = '/gh';\n");
  const file = FILES[url.pathname];
  if (!file) return send(res, 404, 'text/plain', 'Not found');
  fs.readFile(path.join(DOCS, file[0]), (err, data) =>
    err ? send(res, 500, 'text/plain', 'Could not read ' + file[0]) : send(res, 200, file[1], data));
});

server.listen(PORT, HOST, () => {
  const { port } = server.address();
  console.log(`agent-factory dashboard on http://${HOST === '0.0.0.0' ? 'localhost' : HOST}:${port}/`);
  if (!TOKEN) console.log('No GITHUB_TOKEN set: GitHub allows 60 reads an hour (3 per refresh).');
});
