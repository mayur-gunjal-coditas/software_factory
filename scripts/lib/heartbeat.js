#!/usr/bin/env node
// Reports a run to a Factory Floor style server: POST FACTORY_HEARTBEAT_URL with a Bearer token.
// Message format (the server's reporting guide): { type, stage, status, now, progress, ... } where
//   type   pipeline | heartbeat | stage_change | human_intervention | artifact | done
//   status working | blocked | waiting_on_human | done
//   stage  one of the stages sent in the `pipeline` message
// Usage: heartbeat.js <type> [--stage S] [--status ST] [--now TEXT] [--message TEXT] [--human 1]
// Environment: FACTORY_HEARTBEAT_URL, HEARTBEAT_TOKEN, HB_STATE (a file this script keeps between calls),
//   HB_STAGES (space-separated, for `pipeline`), HB_REMOTE (the repo's origin URL, for links.repo),
//   HB_QUIET=1 (print only failures).
// Every call prints one line saying what the server answered, so a rejected message is never silent.
// It never fails the run: it always exits 0, and gives up after 5 seconds.
'use strict';
const fs = require('fs');
const e = process.env;

const [type, ...rest] = process.argv.slice(2);
const opt = {};
for (let i = 0; i < rest.length; i += 2) opt[rest[i].replace(/^--/, '')] = rest[i + 1];

const STATUSES = ['working', 'blocked', 'waiting_on_human', 'done'];
const cut = (s, n) => String(s).replace(/\s+/g, ' ').trim().slice(0, n);

let st = {};
try { st = JSON.parse(fs.readFileSync(e.HB_STATE, 'utf8')); } catch { /* first call */ }
if (type === 'pipeline') st.stages = (e.HB_STAGES || '').split(/\s+/).filter(Boolean).map((s) => cut(s, 30));
st.stages = st.stages || [];
if (opt.stage && st.stages.includes(opt.stage)) st.stage = opt.stage; // a stage the server was not told about is refused
if (STATUSES.includes(opt.status)) st.status = opt.status;
if (opt.now) st.now = cut(opt.now, 200);
if (opt.human) st.humans = (st.humans || 0) + 1;
try { if (e.HB_STATE) fs.writeFileSync(e.HB_STATE, JSON.stringify(st)); } catch { /* not fatal */ }

// https address of the repo, without any credentials, if origin is one we can turn into a link
function repoUrl(remote) {
  let u = String(remote || '').trim().replace(/\.git$/, '');
  const ssh = /^git@([^:]+):(.+)$/.exec(u) || /^ssh:\/\/git@([^/]+)\/(.+)$/.exec(u);
  if (ssh) u = `https://${ssh[1]}/${ssh[2]}`;
  const m = /^https?:\/\/(?:[^@/]+@)?(.+)$/.exec(u);
  return m ? 'https://' + m[1] : '';
}
const links = repoUrl(e.HB_REMOTE) ? { repo: repoUrl(e.HB_REMOTE) } : null;

const body = { type };
if (type === 'pipeline') body.stages = st.stages;
if (type === 'done') {
  body.status = 'done';
  if (opt.message) body.message = cut(opt.message, 200);
} else {
  if (st.stage) body.stage = st.stage;
  body.status = st.status || 'working';
  if (st.now) body.now = st.now;
  if (opt.message) body.message = cut(opt.message, 200);
  const i = st.stages.indexOf(st.stage);
  if (st.stages.length && i >= 0) body.progress = { done: i, total: st.stages.length };
  if (st.humans) body.human_interventions = st.humans;
}
if (links) body.links = links;

const tag = `heartbeat ${type}${body.stage ? ' ' + body.stage : ''}${type === 'done' ? '' : ' ' + body.status}`;
const say = (ok, text) => { if (!ok || e.HB_QUIET !== '1') console.log(`factory: ${tag} -> ${text}`); };

(async () => {
  try {
    const headers = { 'Content-Type': 'application/json' };
    if (e.HEARTBEAT_TOKEN) headers.Authorization = 'Bearer ' + e.HEARTBEAT_TOKEN;
    const r = await fetch(e.FACTORY_HEARTBEAT_URL, { method: 'POST', headers, body: JSON.stringify(body), signal: AbortSignal.timeout(5000) });
    if (r.ok) return say(true, r.status);
    const text = cut(await r.text().catch(() => ''), 300);
    const why = r.status === 401 ? ' (the heartbeat token is missing or wrong)' : r.status === 429 ? ' (too many messages)' : '';
    say(false, `${r.status} REJECTED${why}${text ? ': ' + text : ''}`);
  } catch (err) {
    const cause = err.cause && (err.cause.code || err.cause.message);
    say(false, `FAILED: ${err.name === 'TimeoutError' ? 'no answer in 5 s' : err.message}${cause ? ' (' + cause + ')' : ''}`);
  }
})();
