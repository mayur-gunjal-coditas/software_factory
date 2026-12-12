#!/usr/bin/env node
// `factory ui`: the factory console in your browser. Projects, setup, runs with live stages,
// approvals, answers to the agent's questions, review findings, and token cost.
// It drives the same scripts as the CLI (init.sh, run-local.sh): one run at a time per project.
// Runs are kept in ~/.agent-factory/runs, projects in ~/.agent-factory/projects.json.
// Local only: it listens on 127.0.0.1 and accepts changes only from its own page. Node 18+.
'use strict';
const http = require('http');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn, execFileSync, execFile } = require('child_process');
const LLM = require('../scripts/lib/llm.js'); // providers and models; the same file run-local.sh reads

const KIT = path.join(__dirname, '..');
const BASH = process.env.FACTORY_BASH || 'bash';
const PORT = Number(process.env.PORT || 8090);
const HOME = process.env.FACTORY_HOME || path.join(os.homedir(), '.agent-factory');
const CREDS = process.env.FACTORY_CREDENTIALS || path.join(HOME, 'credentials');
const RUNS = path.join(HOME, 'runs');
const PROJECTS = path.join(HOME, 'projects.json');
const SETTINGS = ['FACTORY_AGENT', 'FACTORY_MODEL', 'FACTORY_TEST_CMD', 'FACTORY_INSTALL_CMD', 'FACTORY_DB', 'FACTORY_DB_IMAGE', 'FACTORY_SETUP_CMD', 'FACTORY_CHECK_CMD', 'FACTORY_E2E_CMD', 'FACTORY_TRACKER',
  'FACTORY_JIRA_URL', 'FACTORY_JIRA_PROJECT', 'FACTORY_ADO_ORG', 'FACTORY_ADO_PROJECT',
  'FACTORY_MODEL_BIG', 'FACTORY_MODEL_CODE', 'FACTORY_MODEL_REVIEW', 'FACTORY_MODEL_SMALL', 'FACTORY_MAX_FIX_ROUNDS',
  'FACTORY_HEARTBEAT_URL'];
const SECRETS = ['JIRA_EMAIL', 'JIRA_API_TOKEN', 'AZURE_DEVOPS_PAT', 'BITBUCKET_USER', 'BITBUCKET_TOKEN',
  'ANTHROPIC_API_KEY', 'OPENAI_API_KEY', 'OPENROUTER_API_KEY', 'GEMINI_API_KEY', 'HEARTBEAT_TOKEN'];
const MODEL_KEYS = ['FACTORY_MODEL', 'FACTORY_MODEL_BIG', 'FACTORY_MODEL_CODE', 'FACTORY_MODEL_REVIEW', 'FACTORY_MODEL_SMALL'];
const LOG_MAX = 400000;
const slash = (p) => p.replace(/\\/g, '/'); // Git Bash on Windows reads C:/x paths, not C:\x
fs.mkdirSync(RUNS, { recursive: true });

const gitRoot = (dir) => {
  try {
    return path.resolve(execFileSync('git', ['-C', dir, 'rev-parse', '--show-toplevel'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim());
  } catch { return null; }
};
function readKv(file) {
  const out = {};
  if (!fs.existsSync(file)) return out;
  for (const line of fs.readFileSync(file, 'utf8').split(/\r?\n/)) {
    const m = /^([A-Z][A-Z0-9_]*)=(.*)$/.exec(line);
    if (m) out[m[1]] = m[2];
  }
  return out;
}

// --- Projects: repo folders this console works on ---
let projects = [];
try { projects = JSON.parse(fs.readFileSync(PROJECTS, 'utf8')).filter((p) => typeof p === 'string'); } catch { /* none yet */ }
const saveProjects = () => fs.writeFileSync(PROJECTS, JSON.stringify(projects, null, 2));
function addProject(dir) {
  const root = gitRoot(dir);
  if (!root) return null;
  if (!projects.includes(root)) { projects.push(root); saveProjects(); }
  return root;
}
const here = gitRoot(process.cwd());
if (here) addProject(here);

function projectInfo(root) {
  let remote = '';
  try { remote = execFileSync('git', ['-C', root, 'remote', 'get-url', 'origin'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim(); } catch { /* none */ }
  let host = 'unknown', repo = '';
  try {
    const [h, a, b] = execFileSync(process.execPath, [path.join(KIT, 'scripts/lib/host.js'), 'parse', remote], { encoding: 'utf8' }).trim().split('\t');
    host = h; repo = h === 'github' ? a : a ? `${a}/${b}` : '';
  } catch { /* unknown */ }
  const saved = readKv(path.join(root, '.agent-factory.env'));
  const settings = {};
  for (const k of SETTINGS) if (saved[k] !== undefined) settings[k] = saved[k];
  const creds = readKv(CREDS);
  if (creds.FACTORY_UI_KIT) settings.FACTORY_UI_KIT = creds.FACTORY_UI_KIT; // a path on this computer: kept with the keys, not in the repo file
  const secretsSet = {}; // only whether each is set: secret values never leave this process
  const secretsFrom = {}; // 'env' wins over 'saved' in a run, as in run-local.sh
  for (const k of SECRETS) { secretsSet[k] = Boolean(creds[k] || process.env[k]); if (secretsSet[k]) secretsFrom[k] = process.env[k] ? 'env' : 'saved'; }
  return { path: root, name: path.basename(root), host, repo, configured: fs.existsSync(path.join(root, '.agent-factory.env')), settings, secretsSet, secretsFrom };
}

// --- Runs ---
const runs = new Map();
const live = new Map(); // id -> { child, approveFile, changeFile }
for (const f of fs.readdirSync(RUNS).filter((x) => x.endsWith('.json'))) {
  try {
    const r = JSON.parse(fs.readFileSync(path.join(RUNS, f), 'utf8'));
    if (!r.ended) { r.ended = r.started; r.exit = null; r.log += '\n(the console stopped while this run was going)\n'; }
    runs.set(r.id, r);
  } catch { /* skip a damaged file */ }
}
const saveRun = (r) => fs.writeFile(path.join(RUNS, r.id + '.json'), JSON.stringify(r), () => {});
setInterval(() => { for (const id of live.keys()) saveRun(runs.get(id)); }, 3000).unref();

const busy = (project) => [...live.keys()].some((id) => runs.get(id).project === project);
function startRun(project, type, title, script, args, env) {
  if (busy(project)) return null;
  const id = new Date().toISOString().replace(/[-:.TZ]/g, '').slice(0, 14) + '-' + Math.random().toString(36).slice(2, 6);
  const approveFile = path.join(os.tmpdir(), `factory-approve-${id}`);
  const changeFile = path.join(os.tmpdir(), `factory-change-${id}`);
  const r = { id, project, type, title, work: args[0] || '', started: new Date().toISOString(), ended: null, exit: null, log: '' };
  const child = spawn(BASH, [slash(path.join(KIT, 'scripts', script)), ...args], {
    cwd: project,
    env: { ...process.env, ...env, FACTORY_CREDENTIALS: slash(CREDS), FACTORY_APPROVE_FILE: slash(approveFile), FACTORY_CHANGE_FILE: slash(changeFile), FACTORY_RUN_ID: id },
    stdio: ['ignore', 'pipe', 'pipe'],
    detached: process.platform !== 'win32', // its own process group, so Stop ends the agent too
  });
  const add = (d) => { r.log = (r.log + d).slice(-LOG_MAX); };
  child.stdout.on('data', add);
  child.stderr.on('data', add);
  child.on('error', (e) => add(`\nfactory ui: could not start bash (${e.message}). Start the console from Git Bash.\n`));
  child.on('close', (code) => {
    r.ended = new Date().toISOString(); r.exit = code;
    live.delete(id); saveRun(r);
    fs.rm(approveFile, { force: true }, () => {});
    fs.rm(changeFile, { force: true }, () => {});
    if (env.FACTORY_PLAN_FILE) fs.rm(path.dirname(env.FACTORY_PLAN_FILE), { recursive: true, force: true }, () => {});
  });
  runs.set(id, r); live.set(id, { child, approveFile, changeFile }); saveRun(r);
  return r;
}
function stopRun(id) {
  const l = live.get(id);
  if (!l) return false;
  runs.get(id).log += '\nfactory ui: stopped by you\n';
  if (process.platform === 'win32') execFile('taskkill', ['/pid', String(l.child.pid), '/T', '/F'], () => {});
  else { try { process.kill(-l.child.pid, 'SIGTERM'); } catch { l.child.kill(); } }
  return true;
}
const waiting = (r) => live.has(r.id) && /factory: waiting for approval: [^\n]*$/.test(r.log.trimEnd()) && !fs.existsSync(live.get(r.id).approveFile);
const view = (r, withLog) => {
  const { log, ...rest } = r;
  // The summary keeps the log's first lines (what the run is) and its last (where it is).
  const tail = log.length > 8000 ? log.slice(0, 1500) + '\n…\n' + log.slice(-6000) : log;
  return { ...rest, running: live.has(r.id), waiting: waiting(r), ...(withLog ? { log } : { tail }) };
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
    req.on('data', (d) => { body += d; if (body.length > 3e6) { reject(new Error('Too much text.')); req.destroy(); } });
    req.on('end', () => { try { resolve(JSON.parse(body)); } catch { reject(new Error('Bad request.')); } });
  });
}
const oneLine = (v) => (typeof v === 'string' && v.length <= 2000 && !/[\r\n\0]/.test(v) ? v.trim() : null);

// --- LLM configuration: providers and their models (Settings), kept in llm.json ---
// Which projects' settings point at a model, so one in use is not deleted from under them.
const modelUsers = (match) => projects.flatMap((root) => {
  const saved = readKv(path.join(root, '.agent-factory.env'));
  return MODEL_KEYS.filter((k) => match(saved[k] || '')).map(() => path.basename(root));
});
const uniq = (a) => [...new Set(a)].join(', ');
const text = (v, max) => (typeof v === 'string' && v.length <= (max || 500) && !/[\r\n\0]/.test(v) ? v.trim() : null);

async function llmRoute(res, route, b) {
  const cfg = LLM.load();
  const bad = (m, code) => json(res, code || 400, { message: m });
  const done = (message, extra) => { LLM.save(cfg); return json(res, 200, { message, ...extra }); };
  const provider = cfg.providers.find((x) => x.id === b.provider || x.id === b.id);

  if (route === 'llm-provider') {
    if (b.op === 'add') {
      const name = text(b.name, 100), kind = b.kind, base = text(b.base_url || '', 500), key = text(b.api_key || '', 2000);
      if (!name) return bad('Give the provider a name.');
      if (!LLM.KINDS.includes(kind)) return bad('Kind must be anthropic or openai_compatible.');
      if (base === null || key === null) return bad('The address and key must be one line.');
      if (base && !/^https?:\/\/\S+$/i.test(base)) return bad('The base URL must start with http:// or https://');
      if (kind === 'openai_compatible' && !base) return bad('An OpenAI-compatible provider needs a base URL.');
      let id = LLM.slug(name) || 'provider', n = 2;
      while (cfg.providers.some((x) => x.id === id)) id = `${LLM.slug(name) || 'provider'}-${n++}`;
      cfg.providers.push({ id, name, kind, base_url: base, api_key: key, enabled: true });
      return done('Provider added. Now add a model.', { id });
    }
    if (!provider) return bad('No such provider.', 404);
    if (b.op === 'delete') {
      const used = modelUsers((v) => LLM.parseRef(v) && LLM.parseRef(v).provider === provider.id);
      if (used.length) return bad(`Projects still use this provider's models: ${uniq(used)}. Pick another model for them first.`, 409);
      cfg.providers = cfg.providers.filter((x) => x !== provider);
      cfg.models = cfg.models.filter((m) => m.provider !== provider.id);
      return done('Provider deleted.');
    }
    if (b.op === 'update') {
      if (b.name !== undefined) { const v = text(b.name, 100); if (!v) return bad('Give the provider a name.'); provider.name = v; }
      if (b.base_url !== undefined) {
        const v = text(b.base_url, 500);
        if (v === null || (v && !/^https?:\/\/\S+$/i.test(v))) return bad('The base URL must start with http:// or https://');
        if (!v && provider.kind === 'openai_compatible') return bad('An OpenAI-compatible provider needs a base URL.');
        provider.base_url = v;
      }
      if (b.clear_key) provider.api_key = '';
      else if (b.api_key) { const v = text(b.api_key, 2000); if (!v) return bad('The key must be one line.'); provider.api_key = v; }
      if (typeof b.enabled === 'boolean') provider.enabled = b.enabled;
      return done('Provider updated.');
    }
    return bad('Unknown action.');
  }

  if (route === 'llm-model') {
    if (!provider) return bad('No such provider.', 404);
    const name = text(b.model_name, 200);
    if (!name) return bad('Write the model id exactly as the provider expects it.');
    const model = cfg.models.find((m) => m.provider === provider.id && m.model_name === name);
    if (b.op === 'add') {
      if (model) return bad('That model is already added.', 409);
      const display = text(b.display_name || '', 200);
      if (display === null) return bad('The display name must be one line.');
      cfg.models.push({ provider: provider.id, model_name: name, display_name: display || name, enabled: true });
      return done('Model added. Test it to check the connection.', { ref: LLM.ref(provider.id, name) });
    }
    if (!model) return bad('No such model.', 404);
    if (b.op === 'delete') {
      const used = modelUsers((v) => v === LLM.ref(provider.id, name));
      if (used.length) return bad(`Projects still use this model: ${uniq(used)}. Pick another model for them first.`, 409);
      cfg.models = cfg.models.filter((m) => m !== model);
      return done('Model deleted.');
    }
    if (b.op === 'update') {
      if (b.display_name !== undefined) { const v = text(b.display_name, 200); if (v === null) return bad('The display name must be one line.'); model.display_name = v || name; }
      if (typeof b.enabled === 'boolean') model.enabled = b.enabled;
      return done('Model updated.');
    }
    return bad('Unknown action.');
  }

  if (!provider) return bad('No such provider.', 404);
  if (route === 'llm-remote') { // the models the provider itself lists, to pick from
    try { return json(res, 200, { items: await LLM.remoteModels(provider) }); } catch (e) { return bad(e.message, 502); }
  }
  // llm-test: one small request to a model; the result is kept with it
  const name = b.model_name ? text(b.model_name, 200) : (cfg.models.find((m) => m.provider === provider.id && m.enabled !== false) || {}).model_name;
  const model = cfg.models.find((m) => m.provider === provider.id && m.model_name === name);
  if (!model) return bad('Add a model to this provider before testing.');
  const result = await LLM.test(provider, model.model_name);
  model.last_test = result;
  LLM.save(cfg);
  return json(res, 200, result);
}

async function post(req, res, route) {
  if (!fromThisPage(req)) return json(res, 403, { message: 'Only the factory page can do this.' });
  let b;
  try { b = await readJson(req); } catch (e) { return json(res, 400, { message: e.message }); }

  if (route.startsWith('llm-')) return llmRoute(res, route, b);
  if (route === 'projects') {
    const dir = oneLine(b.path);
    if (!dir || !fs.existsSync(dir)) return json(res, 400, { message: 'That folder does not exist.' });
    const root = addProject(dir);
    return root ? json(res, 200, { message: 'Added.', path: root }) : json(res, 400, { message: 'That folder is not inside a git repository.' });
  }
  if (route === 'merge') { // a person clicked Merge on a run whose pull request is open
    const run = runs.get(String(b.run));
    const pr = run && (run.log.match(/agent-factory: pull request (https:\/\/github\.com\/[\w.-]+\/[\w.-]+\/pull\/\d+)/) || [])[1];
    if (!pr) return json(res, 400, { message: 'That run has no GitHub pull request to merge.' });
    const r = startRun(run.project, 'merge', `Merge ${pr}`, 'merge.sh', [pr], {});
    return r ? json(res, 200, { message: 'Merging.', run: r.id }) : json(res, 409, { message: 'This project is still busy with a run. Wait for it, or stop it.' });
  }
  if (route === 'forget-key') { // removes one saved key; the agent then uses its own login
    if (!SECRETS.includes(b.key)) return json(res, 400, { message: 'Unknown key.' });
    if (fs.existsSync(CREDS)) fs.writeFileSync(CREDS, fs.readFileSync(CREDS, 'utf8').split(/\r?\n/).filter((l) => !l.startsWith(b.key + '=')).join('\n'), { mode: 0o600 });
    return json(res, 200, { message: `Removed the saved ${b.key}.` });
  }
  if (route === 'clear-runs') { // finished runs only; a run still going is kept
    let n = 0;
    for (const id of [...runs.keys()]) {
      if (live.has(id)) continue;
      runs.delete(id); fs.rmSync(path.join(RUNS, id + '.json'), { force: true }); n++;
    }
    return json(res, 200, { message: `Removed ${n} run(s).`, removed: n });
  }
  if (route === 'answer' || route === 'stop' || route === 'change') {
    const r = runs.get(String(b.run));
    if (!r) return json(res, 404, { message: 'No such run.' });
    if (route === 'change') { // a change to the ticket, taken by run-local.sh when its current step ends
      const text = typeof b.text === 'string' ? b.text.trim() : '';
      if (!text || text.length > 20000 || text.includes('\0')) return json(res, 400, { message: 'Write the change (up to 20,000 characters).' });
      if (!live.has(r.id) || r.type !== 'run' || /factory: build finished/.test(r.log)) return json(res, 409, { message: 'That run is past its build. Start a new run with the change.' });
      if (waiting(r)) return json(res, 409, { message: 'The plan is waiting for you: write the change in its answers box.' });
      fs.appendFileSync(live.get(r.id).changeFile, text + '\n\n');
      r.log += '\nfactory ui: change request sent; it is taken when the current step ends\n';
      return json(res, 200, { message: 'Sent. It is taken when the current step ends.' });
    }
    if (route === 'stop') return stopRun(r.id) ? json(res, 200, { message: 'Stopping.' }) : json(res, 409, { message: 'That run is not going.' });
    if (!waiting(r)) return json(res, 409, { message: 'Nothing is waiting for approval.' });
    const action = ['approve', 'reject', 'answer'].includes(b.action) ? b.action : null;
    const text = typeof b.text === 'string' ? b.text.trim() : '';
    if (!action) return json(res, 400, { message: 'Say approve, answer or reject.' });
    if (action === 'answer' && (!text || text.length > 4000 || text.includes('\0'))) return json(res, 400, { message: 'Write your answers (up to 4000 characters).' });
    fs.writeFileSync(live.get(r.id).approveFile, action === 'answer' ? `answer\n${text}\n` : `${action}\n`);
    return json(res, 200, { message: 'Sent.' });
  }

  const project = projects[b.project];
  if (typeof b.project !== 'number' || !project) return json(res, 400, { message: 'Pick a project first.' });
  let r;
  if (route === 'setup') {
    if (b.FACTORY_UI_KIT !== undefined) { // the UI kit's folder: saved on this computer only; empty removes it
      const v = oneLine(b.FACTORY_UI_KIT);
      if (v === null) return json(res, 400, { message: 'The UI kit folder must be one line.' });
      if (v && !fs.existsSync(path.join(v, 'agents', 'rules.md'))) return json(res, 400, { message: 'That folder has no agents/rules.md. Choose the UI kit\'s package folder.' });
      const kept = fs.existsSync(CREDS) ? fs.readFileSync(CREDS, 'utf8').split(/\r?\n/).filter((l) => l && !l.startsWith('FACTORY_UI_KIT=')) : [];
      if (v) kept.push('FACTORY_UI_KIT=' + v);
      fs.writeFileSync(CREDS, kept.join('\n') + (kept.length ? '\n' : ''), { mode: 0o600 });
    }
    const env = { FACTORY_YES: '1' };
    for (const k of [...SETTINGS, ...SECRETS]) {
      if (b[k] === undefined || b[k] === '') continue; // empty keeps the saved value, as in `factory init`
      const v = oneLine(b[k]);
      if (v === null) return json(res, 400, { message: `${k} must be one line.` });
      env[k] = v;
    }
    r = startRun(project, 'setup', 'Save settings', 'init.sh', [], env);
  } else {
    const raw = typeof b.work === 'string' ? b.work.trim() : '';
    if (raw.length > 200000) return json(res, 400, { message: 'The ticket text is over 200,000 characters; save it as a file and give its path.' });
    let work = raw.replace(/\s+/g, ' ');
    let title = work;
    // A pasted ticket (several lines, or long): saved as a requirement file, kept so Retry can reuse it.
    if (/\n/.test(raw) || work.length > 2000) {
      title = raw.split('\n')[0].replace(/^[#\s]+/, '').trim().slice(0, 120) || 'Pasted ticket';
      const slug = title.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 40) || 'ticket';
      fs.mkdirSync(path.join(HOME, 'tickets'), { recursive: true });
      work = slash(path.join(HOME, 'tickets', slug + '.md'));
      fs.writeFileSync(work, raw + '\n');
    }
    // An uploaded plan of your own: the run skips the planner. With no ticket, the plan is the ticket.
    let planPath = '';
    if (b.plan) {
      const name = typeof b.plan.name === 'string' ? path.basename(b.plan.name).replace(/\s+/g, '-') : '';
      const data = Buffer.from(typeof b.plan.data === 'string' ? b.plan.data : '', 'base64');
      if (!/^[\w.-]{1,100}\.(md|txt|docx)$/i.test(name)) return json(res, 400, { message: 'The plan must be a .md, .txt or .docx file.' });
      if (!data.length || data.length > 2e6) return json(res, 400, { message: 'The plan file is empty or over 2 MB.' });
      planPath = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'factory-plan-')), name);
      fs.writeFileSync(planPath, data);
    }
    if ((!work && !planPath) || work.length > 2000 || work.startsWith('-')) return json(res, 400, { message: 'Say what to work on.' });
    const from = ['code', 'review', 'docs', 'tests'].includes(b.from) ? b.from : '';
    if (from && planPath) return json(res, 400, { message: 'Retry a step, or upload a plan, not both.' });
    if (from) r = startRun(project, 'run', `${title} (retry from ${from})`, 'run-local.sh', [work], { FACTORY_FROM: from });
    else r = planPath
      ? startRun(project, 'run', title || 'Plan: ' + path.basename(planPath), 'run-local.sh', [work || slash(planPath)], { FACTORY_PLAN_FILE: slash(planPath) })
      : startRun(project, 'run', title, 'run-local.sh', [work], {});
    if (!r && planPath) fs.rmSync(path.dirname(planPath), { recursive: true, force: true });
  }
  if (!r) return json(res, 409, { message: 'This project is still busy with a run. Wait for it, or stop it.' });
  return json(res, 200, { message: 'Started.', run: r.id });
}

function tickets(res, project) {
  if (!project) return json(res, 200, { tickets: [] });
  const info = projectInfo(project);
  const tracker = info.settings.FACTORY_TRACKER || (info.host === 'github' ? 'github' : '');
  if (tracker !== 'github' || info.host !== 'github') return json(res, 200, { tickets: [] });
  execFile('gh', ['issue', 'list', '-R', info.repo, '--state', 'open', '--limit', '30', '--json', 'number,title,labels'],
    { encoding: 'utf8', timeout: 20000 }, (err, out) => {
      if (err) return json(res, 200, { tickets: [], message: 'Could not list GitHub issues. Run `gh auth login` once in Git Bash.' });
      try {
        json(res, 200, { tickets: JSON.parse(out).map((i) => ({ ref: String(i.number), title: i.title, labels: i.labels.map((l) => l.name) })) });
      } catch { json(res, 200, { tickets: [] }); }
    });
}

const server = http.createServer((req, res) => {
  const url = new URL(req.url, 'http://local');
  const m = /^\/api\/(setup|run|answer|stop|change|projects|clear-runs|forget-key|merge|llm-provider|llm-model|llm-test|llm-remote)$/.exec(url.pathname);
  if (req.method === 'POST' && m) return post(req, res, m[1]);
  if (req.method !== 'GET') return send(res, 405, 'text/plain', 'Not allowed');
  if (url.pathname === '/api/state') {
    const list = [...runs.values()].sort((a, b) => b.started.localeCompare(a.started)).slice(0, 300).map((r) => view(r, false));
    return json(res, 200, { projects: projects.map(projectInfo), runs: list, llm: LLM.view() });
  }
  const one = /^\/api\/runs\/([\w-]+)$/.exec(url.pathname);
  if (one) { const r = runs.get(one[1]); return r ? json(res, 200, view(r, true)) : json(res, 404, { message: 'No such run.' }); }
  if (url.pathname === '/api/tickets') return tickets(res, projects[Number(url.searchParams.get('project'))]);
  if (url.pathname === '/' || url.pathname === '/index.html') {
    return fs.readFile(path.join(__dirname, 'studio.html'), (err, data) =>
      err ? send(res, 500, 'text/plain', 'Could not read studio.html') : send(res, 200, 'text/html', data));
  }
  send(res, 404, 'text/plain', 'Not found');
});

server.listen(PORT, '127.0.0.1', () => {
  const url = `http://localhost:${server.address().port}/`;
  console.log(`agent-factory console: ${url}   (Ctrl+C to stop)`);
  if (here) console.log(`Project: ${here}`);
  if (process.env.FACTORY_NO_BROWSER) return;
  const [cmd, args] = process.platform === 'win32' ? ['cmd', ['/c', 'start', '', url]]
    : [process.platform === 'darwin' ? 'open' : 'xdg-open', [url]];
  spawn(cmd, args, { stdio: 'ignore', detached: true }).on('error', () => {}).unref();
});
