#!/usr/bin/env node
// Creates the "agent-factory approvals" canvas in your SuperPlane.
//   SUPERPLANE_TOKEN=... FACTORY_REPO=owner/name node local/superplane/import.js
// Optional: SUPERPLANE_URL (default https://localhost), SUPERPLANE_INTEGRATION
// (the name of your GitHub connection in SuperPlane, if you have more than one).
// No dependencies. Node 18+.
'use strict';
const fs = require('fs');
const path = require('path');

const BASE = (process.env.SUPERPLANE_URL || 'https://localhost').replace(/\/+$/, '');
const TOKEN = process.env.SUPERPLANE_TOKEN || '';
const REPO = process.env.FACTORY_REPO || '';
const WANT = process.env.SUPERPLANE_INTEGRATION || '';

function fail(msg) {
  console.error('import: ' + msg);
  process.exit(1);
}

async function api(method, route, body) {
  const res = await fetch(BASE + route, {
    method,
    headers: { Authorization: 'Bearer ' + TOKEN, 'Content-Type': 'application/json', Accept: 'application/json' },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  if (!res.ok) fail(`${method} ${route} returned ${res.status}: ${text.slice(0, 300)}`);
  return text ? JSON.parse(text) : {};
}

// protojson writes lowerCamelCase names; accept snake_case too.
const pick = (o, camel, snake) => (o ? o[camel] ?? o[snake] : undefined);

async function main() {
  if (!TOKEN) fail('set SUPERPLANE_TOKEN (Profile → API token in SuperPlane).');
  if (!/^[\w.-]+\/[\w.-]+$/.test(REPO)) fail('set FACTORY_REPO to owner/name.');

  const me = await api('GET', '/api/v1/me');
  const org = pick(me.user, 'organizationId', 'organization_id');
  if (!org) fail('could not read your organization from /api/v1/me.');

  const { integrations = [] } = await api('GET', `/api/v1/organizations/${encodeURIComponent(org)}/integrations`);
  const github = integrations
    .map((i) => i.metadata || {})
    .filter((m) => pick(m, 'integrationName', 'integration_name') === 'github')
    .filter((m) => !WANT || m.name === WANT);
  if (github.length === 0) fail('no GitHub connection found. In SuperPlane, connect GitHub first' + (WANT ? ` (looked for "${WANT}").` : '.'));
  if (github.length > 1) fail('several GitHub connections; set SUPERPLANE_INTEGRATION to one of: ' + github.map((m) => m.name).join(', '));
  const { id, name } = github[0];

  // JSON strings are valid YAML scalars, so quoting this way cannot break the document.
  const yaml = fs.readFileSync(path.join(__dirname, 'factory-approval.canvas.yaml'), 'utf8')
    .replace(/__REPO__/g, JSON.stringify(REPO))
    .replace(/__INTEGRATION_ID__/g, JSON.stringify(id))
    .replace(/__INTEGRATION_NAME__/g, JSON.stringify(name));

  const created = await api('POST', '/api/v1/canvases', {
    name: 'agent-factory approvals',
    description: 'Approve each factory pull request before it is merged.',
  });
  const canvasId = created.canvas && created.canvas.metadata && created.canvas.metadata.id;
  if (!canvasId) fail('SuperPlane did not return the new canvas id.');

  await api('PUT', `/api/v1/canvases/${canvasId}/staging`, {
    operations: [{ path: 'canvas.yaml', content: Buffer.from(yaml).toString('base64') }],
  });
  await api('POST', `/api/v1/canvases/${canvasId}/staging/commit`, { commitMessage: 'Add agent-factory approvals' });

  console.log(`Created canvas ${canvasId} for ${REPO} using GitHub connection "${name}".`);
  console.log(`Open ${BASE} to see it.`);
}

main().catch((e) => fail(e.message));
