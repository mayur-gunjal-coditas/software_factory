#!/usr/bin/env node
// Code hosts: tells GitHub, Azure Repos and Bitbucket apart from a git remote, and opens pull
// requests on Azure Repos and Bitbucket (GitHub PRs are opened with `gh` in finish.sh).
// Usage:
//   host.js parse <remote-url>
//     prints, tab-separated: "github <owner/repo>" | "azure <org> <project> <repo>" | "bitbucket <workspace> <repo>" | "unknown"
//   host.js open-pr <remote-url> <branch> <base-branch> <title> <body-file> [azure-work-item-id]
//     prints the new pull request's URL
// Auth: Azure Repos AZURE_DEVOPS_PAT; Bitbucket BITBUCKET_ACCESS_TOKEN, or BITBUCKET_USER with BITBUCKET_TOKEN.
'use strict';
const fs = require('fs');

function parse(url) {
  const d = (s) => decodeURIComponent(s);
  let m;
  if ((m = /github\.com[:/]([^/]+)\/([^/]+?)(?:\.git)?\/?$/.exec(url))) return ['github', `${m[1]}/${m[2]}`];
  if ((m = /dev\.azure\.com\/([^/]+)\/([^/]+)\/_git\/([^/]+?)\/?$/.exec(url))) return ['azure', d(m[1]), d(m[2]), d(m[3])];
  if ((m = /ssh\.dev\.azure\.com:v3\/([^/]+)\/([^/]+)\/([^/]+?)\/?$/.exec(url))) return ['azure', d(m[1]), d(m[2]), d(m[3])];
  if ((m = /([^./@]+)\.visualstudio\.com\/(?:DefaultCollection\/)?([^/]+)\/_git\/([^/]+?)\/?$/.exec(url))) {
    return ['azure', d(m[1]), d(m[2]), d(m[3])];
  }
  if ((m = /bitbucket\.org[:/]([^/]+)\/([^/]+?)(?:\.git)?\/?$/.exec(url))) return ['bitbucket', m[1], m[2]];
  return ['unknown'];
}

async function call(method, url, headers, body) {
  const res = await fetch(url, {
    method,
    headers: { Accept: 'application/json', 'Content-Type': 'application/json', ...headers },
    body: JSON.stringify(body),
  });
  const text = await res.text();
  if (!res.ok) throw new Error(`${method} ${url} -> ${res.status} ${text.slice(0, 300)}`);
  return JSON.parse(text);
}

function need(name) {
  if (!process.env[name]) throw new Error(`set ${name}`);
  return process.env[name];
}

async function openPr(remote, branch, base, title, bodyFile, workItem) {
  const host = parse(remote);
  let body = fs.readFileSync(bodyFile, 'utf8');
  if (host[0] === 'azure') {
    const [, org, project, repo] = host;
    const api = (process.env.FACTORY_ADO_API || 'https://dev.azure.com').replace(/\/+$/, '');
    const e = encodeURIComponent;
    // Azure Repos limits a PR description to 4000 characters.
    if (body.length > 4000) body = body.slice(0, 3900) + '\n\n_(Description shortened: Azure Repos allows 4000 characters.)_';
    const pr = await call('POST', `${api}/${e(org)}/${e(project)}/_apis/git/repositories/${e(repo)}/pullrequests?api-version=7.1`,
      { Authorization: 'Basic ' + Buffer.from(':' + need('AZURE_DEVOPS_PAT')).toString('base64') },
      {
        sourceRefName: `refs/heads/${branch}`, targetRefName: `refs/heads/${base}`, title, description: body,
        ...(workItem ? { workItemRefs: [{ id: String(workItem) }] } : {}),
      });
    return `${api}/${e(org)}/${e(project)}/_git/${e(repo)}/pullrequest/${pr.pullRequestId}`;
  }
  if (host[0] === 'bitbucket') {
    const [, workspace, repo] = host;
    const api = (process.env.FACTORY_BITBUCKET_API || 'https://api.bitbucket.org/2.0').replace(/\/+$/, '');
    const auth = process.env.BITBUCKET_ACCESS_TOKEN
      ? 'Bearer ' + process.env.BITBUCKET_ACCESS_TOKEN
      : 'Basic ' + Buffer.from(`${need('BITBUCKET_USER')}:${need('BITBUCKET_TOKEN')}`).toString('base64');
    const pr = await call('POST', `${api}/repositories/${workspace}/${repo}/pullrequests`, { Authorization: auth }, {
      title, description: body, source: { branch: { name: branch } }, destination: { branch: { name: base } },
    });
    return pr.links.html.href;
  }
  throw new Error(`host.js opens pull requests on Azure Repos and Bitbucket only, not on: ${remote}`);
}

async function main(argv) {
  const [cmd, ...args] = argv;
  if (cmd === 'parse') return parse(args[0] || '').join('\t');
  if (cmd === 'open-pr') return openPr(...args);
  throw new Error('usage: host.js parse <remote> | open-pr <remote> <branch> <base> <title> <body-file> [work-item]');
}

module.exports = { parse, openPr, main };
if (require.main === module) {
  main(process.argv.slice(2)).then((out) => out && console.log(out),
    (err) => { console.error(`host.js: ${err.message}`); process.exit(1); });
}
