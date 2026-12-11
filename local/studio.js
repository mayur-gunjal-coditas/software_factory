#!/usr/bin/env node
// `factory ui`: the factory in your browser, for the repo you start it in. Setup, run, approve.
// It drives the same scripts as the CLI (init.sh, run-local.sh), one job at a time.
// Local only: it listens on 127.0.0.1 and accepts changes only from its own page.
// No dependencies. Node 18+.
'use strict';
const http = require('http');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn, execFileSync, execFile } = require('child_process');

const KIT = path.join(__dirname, '..');
const BASH = process.env.FACTORY_BASH || 'bash';
const PORT = Number(process.env.PORT || 8090);
const CREDS = process.env.FACTORY_CREDENTIALS || path.join(os.homedir(), '.agent-factory', 'credentials');
const SETTINGS = ['FACTORY_AGENT', 'FACTORY_MODEL', 'FACTORY_TEST_CMD', 'FACTORY_INSTALL_CMD', 'FACTORY_TRACKER',
  'FACTORY_JIRA_URL', 'FACTORY_JIRA_PROJECT', 'FACTORY_ADO_ORG', 'FACTORY_ADO_PROJECT'];
const SECRETS = ['JIRA_EMAIL', 'JIRA_API_TOKEN', 'AZURE_DEVOPS_PAT', 'BITBUCKET_USER', 'BITBUCKET_TOKEN',
  'ANTHROPIC_API_KEY', 'OPENAI_API_KEY', 'OPENROUTER_API_KEY', 'GEMINI_API_KEY'];
const LOG_MAX = 200000;
const slash = (p) => p.replace(/\\/g, '/'); // Git Bash on Windows reads C:/x paths, not C:\x

let ROOT;
try {
  ROOT = execFileSync('git', ['rev-parse', '--show-toplevel'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
} catch {
  console.error('factory ui: run this inside the git repository the factory should work on');
  process.exit(1);
}

function readKv(file) {
  const out = {};
  if (!fs.existsSync(file)) return out;
  for (const line of fs.readFileSync(file, 'utf8').split(/\r?\n/)) {
    const m = /^([A-Z][A-Z0-9_]*)=(.*)$/.exec(line);
    if (m) out[m[1]] = m[2];
  }
  return out;
}

function hostInfo() {
  let remote = '';
  try { remote = execFileSync('git', ['-C', ROOT, 'remote', 'get-url', 'origin'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim(); } catch { /* no origin */ }
  const [host, a, b] = execFileSync(process.execPath, [path.join(KIT, 'scripts/lib/host.js'), 'parse', remote], { encoding: 'utf8' }).trim().split('\t');
  return { host, repo: host === 'github' ? a : a ? `${a}/${b}` : '' };
}

// --- The one job: a run of init.sh or run-local.sh ---
let job = null;
function startJob(title, script, args, env) {
  if (job && job.running) return false;
  const approveFile = path.join(os.tmpdir(), `factory-approve-${process.pid}-${Date.now()}`);
  const j = { title, log: '', running: true, exit: null, approveFile };
  const child = spawn(BASH, [slash(path.join(KIT, 'scripts', script)), ...args], {
    cwd: ROOT,
    env: { ...process.env, ...env, FACTORY_APPROVE_FILE: slash(approveFile) },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  const add = (d) => { j.log = (j.log + d).slice(-LOG_MAX); };
  child.stdout.on('data', add);
  child.stderr.on('data', add);
  child.on('error', (e) => { add(`\nfactory ui: could not start bash (${e.message}). Start the UI from Git Bash.\n`); });
  child.on('close', (code) => {
    j.running = false; j.exit = code;
    fs.rm(approveFile, { force: true }, () => {});
  });
  job = j;
  return true;
}
const jobView = () => job && {
  title: job.title, log: job.log, running: job.running, exit: job.exit,
  waiting: job.running && /factory: waiting for approval: [^\n]*$/.test(job.log.trimEnd()) && !fs.existsSync(job.approveFile),
};

// --- HTTP ---
function send(res, status, type, body) {
  res.writeHead(status, { 'Content-Type': type + '; charset=utf-8', 'X-Content-Type-Options': 'nosniff', 'Cache-Control': 'no-store' });
  res.end(body);
}
const json = (res, status, obj) => send(res, status, 'application/json', JSON.stringify(obj));

// A change must come from this page: our Host (blocks DNS rebinding), our Origin (blocks other
// sites), and a custom header (forces a CORS preflight, which we never grant).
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
    req.on('data', (d) => { body += d; if (body.length > 20000) { reject(new Error('Too much text.')); req.destroy(); } });
    req.on('end', () => { try { resolve(JSON.parse(body)); } catch { reject(new Error('Bad request.')); } });
  });
}
const oneLine = (v) => (typeof v === 'string' && v.length <= 2000 && !/[\r\n\0]/.test(v) ? v.trim() : null);

async function post(req, res, route) {
  if (!fromThisPage(req)) return json(res, 403, { message: 'Only the factory page can do this.' });
  let b;
  try { b = await readJson(req); } catch (e) { return json(res, 400, { message: e.message }); }
  if (route === 'answer') {
    if (!job || !jobView().waiting) return json(res, 409, { message: 'Nothing is waiting for approval.' });
    fs.writeFileSync(job.approveFile, b.yes === true ? 'y' : 'n');
    return json(res, 200, { message: 'Sent.' });
  }
  let started;
  if (route === 'setup') {
    const env = { FACTORY_YES: '1' };
    for (const k of [...SETTINGS, ...SECRETS]) {
      if (b[k] === undefined || b[k] === '') continue; // empty keeps the saved value, as in `factory init`
      const v = oneLine(b[k]);
      if (v === null) return json(res, 400, { message: `${k} must be one line.` });
      env[k] = v;
    }
    started = startJob('Saving settings', 'init.sh', [], env);
  } else {
    const work = typeof b.work === 'string' ? b.work.replace(/\s+/g, ' ').trim() : '';
    if (!work || work.length > 2000 || work.startsWith('-')) return json(res, 400, { message: 'Say what to work on.' });
    started = route === 'approve-plan'
      ? startJob(`Approve the plan for ${work}`, 'run-local.sh', [work], { FACTORY_APPROVE_PLAN: '1' })
      : startJob(work, 'run-local.sh', [work], {});
  }
  if (!started) return json(res, 409, { message: 'The factory is still busy with the last job.' });
  return json(res, 200, { message: 'Started.' });
}

function state(res) {
  const saved = readKv(path.join(ROOT, '.agent-factory.env'));
  const creds = readKv(CREDS);
  const settings = {};
  for (const k of SETTINGS) if (saved[k] !== undefined) settings[k] = saved[k];
  const secretsSet = {}; // only whether each is set: secrets never leave this process
  for (const k of SECRETS) secretsSet[k] = Boolean(creds[k] || process.env[k]);
  let info = { host: 'unknown', repo: '' };
  try { info = hostInfo(); } catch { /* shown as unknown */ }
  json(res, 200, { root: ROOT, ...info, configured: fs.existsSync(path.join(ROOT, '.agent-factory.env')), settings, secretsSet, job: jobView() });
}

function tickets(res) {
  let info = {};
  try { info = hostInfo(); } catch { /* none */ }
  const tracker = readKv(path.join(ROOT, '.agent-factory.env')).FACTORY_TRACKER || (info.host === 'github' ? 'github' : '');
  if (tracker !== 'github' || info.host !== 'github') return json(res, 200, { tickets: [] });
  execFile('gh', ['issue', 'list', '-R', info.repo, '--state', 'open', '--limit', '30', '--json', 'number,title,labels'],
    { encoding: 'utf8', timeout: 20000 }, (err, out) => {
      if (err) return json(res, 200, { tickets: [], message: 'Could not list GitHub issues. Is `gh auth login` done?' });
      try {
        json(res, 200, { tickets: JSON.parse(out).map((i) => ({ ref: String(i.number), title: i.title, labels: i.labels.map((l) => l.name) })) });
      } catch { json(res, 200, { tickets: [] }); }
    });
}

const server = http.createServer((req, res) => {
  const url = new URL(req.url, 'http://local');
  const m = /^\/api\/(setup|run|approve-plan|answer)$/.exec(url.pathname);
  if (req.method === 'POST' && m) return post(req, res, m[1]);
  if (req.method !== 'GET') return send(res, 405, 'text/plain', 'Not allowed');
  if (url.pathname === '/api/state') return state(res);
  if (url.pathname === '/api/job') return json(res, 200, { job: jobView() });
  if (url.pathname === '/api/tickets') return tickets(res);
  if (url.pathname === '/' || url.pathname === '/index.html') {
    return fs.readFile(path.join(__dirname, 'studio.html'), (err, data) =>
      err ? send(res, 500, 'text/plain', 'Could not read studio.html') : send(res, 200, 'text/html', data));
  }
  send(res, 404, 'text/plain', 'Not found');
});

server.listen(PORT, '127.0.0.1', () => {
  const url = `http://localhost:${server.address().port}/`;
  console.log(`agent-factory for ${ROOT}\nOpen ${url}   (Ctrl+C to stop)`);
  if (process.env.FACTORY_NO_BROWSER) return;
  const [cmd, args] = process.platform === 'win32' ? ['cmd', ['/c', 'start', '', url]]
    : [process.platform === 'darwin' ? 'open' : 'xdg-open', [url]];
  spawn(cmd, args, { stdio: 'ignore', detached: true }).on('error', () => {}).unref();
});
