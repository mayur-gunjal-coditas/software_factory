#!/usr/bin/env node
// LLM configuration: providers (a connection: kind, address, key) and their models, kept on this
// computer in ~/.agent-factory/llm.json (readable only by you). Used by the console (Settings >
// LLM configuration: add, test) and by run-local.sh, which turns a model reference into the
// environment and model name the chosen agent CLI needs, so no manual `export` is needed.
//
// A model reference is `llm:<provider-id>/<model-name>`. It is what goes in FACTORY_MODEL* settings,
// so it is the same on every computer that has a provider of that id. Anything else in those
// settings (opus, openrouter/x/y) is passed to the agent unchanged, as before.
//
// CLI (for run-local.sh):  node llm.js model <agent> <ref>   the model name for that agent
//                          node llm.js env <agent> <ref>     NUL-separated KEY=VALUE pairs to set
//                          node llm.js label <ref>           a readable name for a report
// Errors go to stderr with exit code 2.
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');

const HOME = process.env.FACTORY_HOME || path.join(os.homedir(), '.agent-factory');
const FILE = process.env.FACTORY_LLM_CONFIG || path.join(HOME, 'llm.json');
const CREDS = process.env.FACTORY_CREDENTIALS || path.join(HOME, 'credentials');
const PREFIX = 'llm:';
const KINDS = ['anthropic', 'openai_compatible'];

const PRESETS = [
  { id: 'anthropic', label: 'Anthropic (Claude)', kind: 'anthropic', base_url: '' },
  { id: 'openai', label: 'OpenAI', kind: 'openai_compatible', base_url: 'https://api.openai.com/v1' },
  { id: 'openrouter', label: 'OpenRouter', kind: 'openai_compatible', base_url: 'https://openrouter.ai/api/v1' },
  { id: 'ollama', label: 'Ollama', kind: 'openai_compatible', base_url: 'http://127.0.0.1:11434/v1' },
  { id: 'vllm', label: 'vLLM', kind: 'openai_compatible', base_url: 'http://localhost:8000/v1' },
  { id: 'lmstudio', label: 'LM Studio', kind: 'openai_compatible', base_url: 'http://127.0.0.1:1234/v1' },
  { id: 'llamacpp', label: 'llama.cpp server', kind: 'openai_compatible', base_url: 'http://127.0.0.1:8080/v1' },
  { id: 'openai_compatible', label: 'Other OpenAI-compatible', kind: 'openai_compatible', base_url: '' },
];

// Which agent CLI can talk to which kind of provider.
const AGENTS_FOR = { anthropic: ['claude', 'opencode'], openai_compatible: ['opencode', 'codex'] };

// --- Storage ---
function load() {
  try {
    const j = JSON.parse(fs.readFileSync(FILE, 'utf8'));
    return { providers: Array.isArray(j.providers) ? j.providers : [], models: Array.isArray(j.models) ? j.models : [] };
  } catch { return { providers: [], models: [] }; }
}
function save(cfg) {
  fs.mkdirSync(path.dirname(FILE), { recursive: true });
  const tmp = FILE + '.new';
  fs.writeFileSync(tmp, JSON.stringify(cfg, null, 2), { mode: 0o600 });
  fs.renameSync(tmp, FILE);
}

const slug = (s) => String(s).toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 40);
const ref = (providerId, modelName) => `${PREFIX}${providerId}/${modelName}`;
function parseRef(r) {
  if (typeof r !== 'string' || !r.startsWith(PREFIX)) return null;
  const rest = r.slice(PREFIX.length), i = rest.indexOf('/');
  return i > 0 && i < rest.length - 1 ? { provider: rest.slice(0, i), model: rest.slice(i + 1) } : null;
}

// A key kept from `factory init` / the console, for a provider that has none of its own.
function savedKey(name) {
  if (process.env[name]) return process.env[name];
  try {
    for (const line of fs.readFileSync(CREDS, 'utf8').split(/\r?\n/)) if (line.startsWith(name + '=')) return line.slice(name.length + 1);
  } catch { /* none */ }
  return '';
}
const keyOf = (p) => p.api_key || (p.kind === 'anthropic' && !p.base_url ? savedKey('ANTHROPIC_API_KEY') : '');
const hint = (k) => (k ? (k.length > 10 ? k.slice(0, 4) + '…' + k.slice(-4) : '••••') : '');

// What the page may see: never the key itself.
function view(cfg = load()) {
  const providers = cfg.providers.map((p) => {
    const own = Boolean(p.api_key), inherited = !own && p.kind === 'anthropic' && !p.base_url && Boolean(savedKey('ANTHROPIC_API_KEY'));
    const { api_key, ...rest } = p;
    return { ...rest, key_hint: hint(p.api_key), key_set: own, key_inherited: inherited,
      configured: own || inherited || (p.kind === 'openai_compatible' && Boolean(p.base_url)) || (p.kind === 'anthropic' && Boolean(p.base_url)),
      agents: AGENTS_FOR[p.kind] || [] };
  });
  return { presets: PRESETS, providers, models: cfg.models.map((m) => ({ ...m, ref: ref(m.provider, m.model_name) })) };
}

// --- Talking to a provider ---
function root(p) {
  let b = String(p.base_url || '').trim().replace(/\/+$/, '');
  if (!b && p.kind === 'anthropic') b = 'https://api.anthropic.com';
  return b.endsWith('/v1') ? b : b + '/v1';
}
function headers(p) {
  const key = keyOf(p);
  if (p.kind === 'anthropic') return { 'content-type': 'application/json', 'anthropic-version': '2023-06-01', ...(key ? { 'x-api-key': key } : {}) };
  return { 'content-type': 'application/json', ...(key ? { authorization: 'Bearer ' + key } : {}) };
}
const scrub = (text, p) => { const k = keyOf(p); return k ? String(text).split(k).join('***') : String(text); };
async function call(p, method, url, body, ms) {
  const r = await fetch(url, { method, headers: headers(p), body: body ? JSON.stringify(body) : undefined, signal: AbortSignal.timeout(ms || 30000) });
  const text = await r.text();
  let j = null; try { j = JSON.parse(text); } catch { /* not JSON */ }
  return { r, j, text };
}
function reason(res, p) {
  const m = res.j && (res.j.error && (res.j.error.message || res.j.error) || res.j.message);
  return scrub(`HTTP ${res.r.status}: ${typeof m === 'string' ? m : res.text.slice(0, 200)}`, p).slice(0, 300);
}

// A one-line request to a model: proves the address, the key and the model name all work.
async function test(p, modelName) {
  const t0 = Date.now(), out = { tested_at: new Date().toISOString(), model: modelName };
  try {
    if (p.kind === 'anthropic' && !keyOf(p) && !p.base_url) return { ...out, ok: false, detail: 'No API key. Add one to this provider, or save ANTHROPIC_API_KEY.' };
    if (p.kind === 'openai_compatible' && !p.base_url) return { ...out, ok: false, detail: 'This provider has no base URL.' };
    const res = p.kind === 'anthropic'
      ? await call(p, 'POST', root(p) + '/messages', { model: modelName, max_tokens: 16, messages: [{ role: 'user', content: 'Reply with the word ok.' }] })
      : await call(p, 'POST', root(p) + '/chat/completions', { model: modelName, max_tokens: 16, messages: [{ role: 'user', content: 'Reply with the word ok.' }] });
    if (!res.r.ok) return { ...out, ok: false, detail: reason(res, p) };
    const reply = p.kind === 'anthropic' ? res.j && res.j.content && res.j.content[0] && res.j.content[0].text
      : res.j && res.j.choices && res.j.choices[0] && res.j.choices[0].message && res.j.choices[0].message.content;
    return { ...out, ok: true, detail: `${modelName} answered in ${((Date.now() - t0) / 1000).toFixed(1)}s${reply ? ': “' + String(reply).trim().slice(0, 40) + '”' : ''}` };
  } catch (e) {
    const cause = e.cause && (e.cause.code || e.cause.message);
    return { ...out, ok: false, detail: scrub(e.name === 'TimeoutError' ? 'Timed out after 30 s.' : `Could not reach ${root(p)}${cause ? ' (' + cause + ')' : ''}`, p) };
  }
}

async function remoteModels(p) {
  if (p.kind === 'openai_compatible' && !p.base_url) throw new Error('This provider has no base URL.');
  const res = await call(p, 'GET', root(p) + '/models');
  if (!res.r.ok) throw new Error(reason(res, p));
  const items = (res.j && (res.j.data || res.j.models)) || [];
  return items.map((x) => (typeof x === 'string' ? x : x.id || x.name)).filter(Boolean).sort();
}

// --- Making a model reference usable by an agent CLI ---
function resolve(agent, r) {
  const pr = parseRef(r);
  if (!pr) return { model: r, env: {} };
  const cfg = load();
  const p = cfg.providers.find((x) => x.id === pr.provider);
  const m = p && cfg.models.find((x) => x.provider === p.id && x.model_name === pr.model);
  if (!p || !m) throw new Error(`${r} is not set up on this computer. Add provider "${pr.provider}" with model "${pr.model}" under Settings > LLM configuration in factory ui.`);
  if (p.enabled === false || m.enabled === false) throw new Error(`${r} is turned off under Settings > LLM configuration.`);
  const ok = AGENTS_FOR[p.kind] || [];
  if (!ok.includes(agent)) {
    throw new Error(`${p.name} is ${p.kind === 'anthropic' ? 'an Anthropic' : 'an OpenAI-compatible'} provider, which the ${agent} agent cannot use. Use ${ok.join(' or ')} as the coding agent, or pick another model.`);
  }
  const key = keyOf(p), env = {};
  if (agent === 'claude') {
    if (key) env.ANTHROPIC_API_KEY = key;
    if (p.base_url) env.ANTHROPIC_BASE_URL = String(p.base_url).replace(/\/+$/, '').replace(/\/v1$/, '');
    return { model: m.model_name, env };
  }
  if (agent === 'codex') {
    if (key) env.OPENAI_API_KEY = key;
    env.OPENAI_BASE_URL = root(p);
    return { model: m.model_name, env };
  }
  // opencode: define the provider inline, so nothing has to be written to opencode's own config.
  const models = {};
  for (const x of cfg.models) if (x.provider === p.id && x.enabled !== false) models[x.model_name] = { name: x.display_name || x.model_name };
  const options = { baseURL: root(p), ...(key ? { apiKey: key } : {}) };
  env.OPENCODE_CONFIG_CONTENT = JSON.stringify({ provider: { [p.id]: { npm: p.kind === 'anthropic' ? '@ai-sdk/anthropic' : '@ai-sdk/openai-compatible', name: p.name, options, models } } });
  if (key) env.FACTORY_LLM_API_KEY = key; // a *_API_KEY variable, so the run's log masks it
  return { model: `${p.id}/${m.model_name}`, env };
}
function label(r) {
  const pr = parseRef(r);
  if (!pr) return r;
  const cfg = load(), p = cfg.providers.find((x) => x.id === pr.provider), m = cfg.models.find((x) => x.provider === pr.provider && x.model_name === pr.model);
  return m ? `${m.display_name || m.model_name}${p ? ' (' + p.name + ')' : ''}` : r;
}

module.exports = { FILE, PRESETS, AGENTS_FOR, KINDS, PREFIX, load, save, view, slug, ref, parseRef, test, remoteModels, resolve, label, root };

if (require.main === module) {
  const [cmd, a, b] = process.argv.slice(2);
  try {
    if (cmd === 'label') process.stdout.write(label(a));
    else if (cmd === 'model') process.stdout.write(resolve(a, b).model);
    else if (cmd === 'env') process.stdout.write(Object.entries(resolve(a, b).env).map(([k, v]) => `${k}=${v}\0`).join(''));
    else throw new Error('usage: llm.js model|env <agent> <ref> | label <ref>');
  } catch (e) { process.stderr.write(e.message + '\n'); process.exit(2); }
}
