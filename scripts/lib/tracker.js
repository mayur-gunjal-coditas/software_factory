#!/usr/bin/env node
// Ticket systems other than GitHub issues: Jira and Azure Boards. GitHub issues are handled with `gh`.
// Status is kept as the same factory:* labels GitHub uses (Jira labels, Azure Boards tags), plus comments,
// so no project workflow or status names need configuring.
// Usage:
//   tracker.js fetch   <jira|ado> <id> <out.md>          writes the ticket as text; prints "<kind> <stage>"
//   tracker.js plan    <jira|ado> <id> <out.md>          writes the newest plan comment you posted; exits 2 if none
//   tracker.js report  <jira|ado> <id> <state> [file]    sets label factory:<state>; posts the file as a comment
//   tracker.js comment <jira|ado> <id> <file>            posts the file as a comment
//   tracker.js create  <jira|ado> <title> <body.md> <label,...>   creates a ticket; prints its id
// Jira: FACTORY_JIRA_URL, JIRA_API_TOKEN, and JIRA_EMAIL for Jira Cloud (without it, the token is sent
//   as a Bearer token, for Jira Server and Data Center); FACTORY_JIRA_PROJECT for create.
// Azure Boards: FACTORY_ADO_ORG, FACTORY_ADO_PROJECT, AZURE_DEVOPS_PAT.
'use strict';
const fs = require('fs');

const PLAN_MARK = '(agent-factory plan)';
const FACTORY_LABELS = ['backlog', 'in-progress', 'plan-review', 'plan-approved', 'verify', 'needs-human']
  .map((s) => 'factory:' + s);

function need(name) {
  if (!process.env[name]) throw new Error(`set ${name}`);
  return process.env[name];
}
const b64 = (s) => Buffer.from(s).toString('base64');

async function call(method, url, headers, body, type = 'application/json') {
  const res = await fetch(url, {
    method,
    headers: { Accept: 'application/json', ...(body === undefined ? {} : { 'Content-Type': type }), ...headers },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  if (!res.ok) throw new Error(`${method} ${url} -> ${res.status} ${text.slice(0, 300)}`);
  return text ? JSON.parse(text) : null;
}

// Azure Boards stores rich text as HTML; the agent and the marker check want plain text.
function htmlToText(html) {
  return String(html || '')
    .replace(/<br\s*\/?>/gi, '\n').replace(/<\/(p|div|li|h\d|tr)>/gi, '\n').replace(/<[^>]+>/g, '')
    .replace(/&nbsp;/g, ' ').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'").replace(/&amp;/g, '&').replace(/\n{3,}/g, '\n\n').trim();
}
const escapeHtml = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');

const jira = {
  api: () => need('FACTORY_JIRA_URL').replace(/\/+$/, '') + '/rest/api/2',
  auth: () => ({
    Authorization: process.env.JIRA_EMAIL
      ? 'Basic ' + b64(`${process.env.JIRA_EMAIL}:${need('JIRA_API_TOKEN')}`)
      : 'Bearer ' + need('JIRA_API_TOKEN'),
  }),
  async get(key) {
    const i = await call('GET', `${jira.api()}/issue/${encodeURIComponent(key)}?fields=summary,description,issuetype,labels,comment`, jira.auth());
    const f = i.fields;
    return {
      title: f.summary, body: f.description || '', type: (f.issuetype && f.issuetype.name) || '', labels: f.labels || [],
      comments: ((f.comment && f.comment.comments) || []).map((c) => ({ author: c.author && (c.author.accountId || c.author.name), body: c.body || '' })),
    };
  },
  async me() {
    const m = await call('GET', `${jira.api()}/myself`, jira.auth());
    return m.accountId || m.name;
  },
  async setLabels(key, add, remove) {
    await call('PUT', `${jira.api()}/issue/${encodeURIComponent(key)}`, jira.auth(),
      { update: { labels: [...remove.map((r) => ({ remove: r })), ...add.map((a) => ({ add: a }))] } });
  },
  async comment(key, text) {
    await call('POST', `${jira.api()}/issue/${encodeURIComponent(key)}/comment`, jira.auth(), { body: text });
  },
  async create(title, body, labels) {
    const r = await call('POST', `${jira.api()}/issue`, jira.auth(), {
      fields: {
        project: { key: need('FACTORY_JIRA_PROJECT') }, summary: title, description: body, labels,
        issuetype: { name: process.env.FACTORY_JIRA_ISSUE_TYPE || 'Task' },
      },
    });
    return r.key;
  },
};

const ado = {
  org: () => `${(process.env.FACTORY_ADO_API || 'https://dev.azure.com').replace(/\/+$/, '')}/${encodeURIComponent(need('FACTORY_ADO_ORG'))}`,
  project: () => `${ado.org()}/${encodeURIComponent(need('FACTORY_ADO_PROJECT'))}`,
  auth: () => ({ Authorization: 'Basic ' + b64(':' + need('AZURE_DEVOPS_PAT')) }),
  tags: (s) => String(s || '').split(';').map((t) => t.trim()).filter(Boolean),
  async fields(id) {
    return (await call('GET', `${ado.project()}/_apis/wit/workitems/${id}?api-version=7.1`, ado.auth())).fields;
  },
  async get(id) {
    const f = await ado.fields(id);
    const c = await call('GET', `${ado.project()}/_apis/wit/workItems/${id}/comments?api-version=7.1-preview.4`, ado.auth());
    const repro = f['Microsoft.VSTS.TCM.ReproSteps'];
    return {
      title: f['System.Title'], type: f['System.WorkItemType'] || '', labels: ado.tags(f['System.Tags']),
      body: htmlToText(f['System.Description']) + (repro ? `\n\nRepro steps:\n${htmlToText(repro)}` : ''),
      comments: (c.comments || []).map((x) => ({ author: x.createdBy && x.createdBy.id, body: htmlToText(x.text) })),
    };
  },
  async me() {
    return (await call('GET', `${ado.org()}/_apis/connectionData`, ado.auth())).authenticatedUser.id;
  },
  async setLabels(id, add, remove) {
    const tags = ado.tags((await ado.fields(id))['System.Tags']).filter((t) => !remove.includes(t));
    for (const a of add) if (!tags.includes(a)) tags.push(a);
    await call('PATCH', `${ado.project()}/_apis/wit/workitems/${id}?api-version=7.1`, ado.auth(),
      [{ op: 'add', path: '/fields/System.Tags', value: tags.join('; ') }], 'application/json-patch+json');
  },
  async comment(id, text) {
    await call('POST', `${ado.project()}/_apis/wit/workItems/${id}/comments?format=markdown&api-version=7.1-preview.4`, ado.auth(), { text });
  },
  async create(title, body, labels) {
    const type = encodeURIComponent('$' + (process.env.FACTORY_ADO_WORK_ITEM_TYPE || 'Task'));
    const r = await call('POST', `${ado.project()}/_apis/wit/workitems/${type}?api-version=7.1`, ado.auth(), [
      { op: 'add', path: '/fields/System.Title', value: title },
      { op: 'add', path: '/fields/System.Description', value: escapeHtml(body).replace(/\n/g, '<br>') },
      { op: 'add', path: '/fields/System.Tags', value: labels.join('; ') },
    ], 'application/json-patch+json');
    return String(r.id);
  },
};

// A factory label wins; otherwise a Bug is a bug fix and anything else (story, task) a feature,
// which always waits for plan approval.
function kindOf(t) {
  if (t.labels.includes('factory:feature')) return 'feature';
  if (t.labels.includes('factory:refactor')) return 'refactor';
  return /bug|defect/i.test(t.type) ? 'bug' : 'feature';
}

async function main(argv) {
  const [cmd, src, ...args] = argv;
  const sys = { jira, ado }[src];
  if (!sys) throw new Error(`unknown ticket system '${src}': use jira or ado`);
  if (cmd === 'fetch') {
    const [id, out] = args;
    const t = await sys.get(id);
    fs.writeFileSync(out, `# ${t.title}\n\n${t.body}\n\n` +
      t.comments.map((c) => `---\nComment:\n${c.body}\n`).join('\n'));
    return `${kindOf(t)} ${t.labels.includes('factory:plan-approved') ? 'build' : 'plan'}`;
  }
  if (cmd === 'plan') {
    // Only your own plan comments count: anyone who can comment could post a fake plan.
    const [id, out] = args;
    const [t, me] = await Promise.all([sys.get(id), sys.me()]);
    const plan = t.comments.filter((c) => c.author === me && c.body.trimStart().startsWith(PLAN_MARK)).pop();
    if (!plan) return { exit: 2 };
    fs.writeFileSync(out, plan.body);
    return '';
  }
  if (cmd === 'report') {
    const [id, state, file] = args;
    const label = 'factory:' + state;
    await sys.setLabels(id, [label], FACTORY_LABELS.filter((l) => l !== label));
    if (file && fs.existsSync(file) && fs.statSync(file).size) await sys.comment(id, fs.readFileSync(file, 'utf8'));
    return '';
  }
  if (cmd === 'comment') {
    const [id, file] = args;
    await sys.comment(id, fs.readFileSync(file, 'utf8'));
    return '';
  }
  if (cmd === 'create') {
    const [title, file, labels] = args;
    return sys.create(title, fs.readFileSync(file, 'utf8'), (labels || '').split(',').filter(Boolean));
  }
  throw new Error('usage: tracker.js fetch|plan|report|comment|create <jira|ado> ...');
}

module.exports = { main, htmlToText, kindOf, PLAN_MARK };
if (require.main === module) {
  main(process.argv.slice(2)).then((out) => {
    if (out && out.exit) process.exit(out.exit);
    if (out) console.log(out);
  }, (err) => { console.error(`tracker.js: ${err.message}`); process.exit(1); });
}
