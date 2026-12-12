#!/usr/bin/env node
// Masks credentials in a run's output, passes it on to stdout, and appends it, with a time and the
// run id on each line, to a log trail file that is never cut or removed by the factory.
// Usage: some-command 2>&1 | mask.js <trail-file> <run-id>
// Masked: the value of every environment variable named like a key or token, and common key shapes.
'use strict';
const fs = require('fs');
const path = require('path');

const SECRET_NAME = /(_API_KEY|_TOKEN|_PAT|_SECRET|_PASSWORD)$/;
const SHAPES = [
  /sk-ant-[A-Za-z0-9_-]{16,}/g, /sk-(?:or-|proj-)?[A-Za-z0-9_-]{20,}/g, // Anthropic, OpenAI, OpenRouter
  /gh[pousr]_[A-Za-z0-9]{20,}/g, /github_pat_[A-Za-z0-9_]{20,}/g, // GitHub
  /AIza[0-9A-Za-z_-]{30,}/g, /xox[abprs]-[A-Za-z0-9-]{10,}/g, // Google, Slack
  /(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{16,}/gi, // auth headers
];

function masker(env) {
  const values = Object.entries(env)
    .filter(([k, v]) => SECRET_NAME.test(k) && typeof v === 'string' && v.length >= 8)
    .map(([, v]) => v)
    .sort((a, b) => b.length - a.length); // longest first, so a key that contains another is masked whole
  return (text) => {
    let out = text;
    for (const v of values) out = out.split(v).join('***');
    for (const re of SHAPES) out = out.replace(re, (m, scheme) => (typeof scheme === 'string' ? `${scheme} ***` : '***'));
    return out;
  };
}

function main() {
  const [trail, runId = '-'] = process.argv.slice(2);
  const mask = masker(process.env);
  let fd = null;
  if (trail) {
    try { fs.mkdirSync(path.dirname(trail), { recursive: true }); fd = fs.openSync(trail, 'a'); } catch { fd = null; }
  }
  const write = (text) => {
    const clean = mask(text);
    process.stdout.write(clean);
    if (fd !== null) {
      const stamp = new Date().toISOString();
      const lines = clean.replace(/\n$/, '').split('\n').map((l) => `${stamp} ${runId} ${l}\n`).join('');
      try { fs.writeSync(fd, lines); } catch { /* a full disk must not stop the run */ }
    }
  };
  let pending = '';
  let timer = null;
  const flush = () => { timer = null; if (pending) { write(pending.endsWith('\n') ? pending : pending + '\n'); pending = ''; } };
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (d) => {
    pending += d;
    const cut = pending.lastIndexOf('\n');
    if (cut >= 0) { write(pending.slice(0, cut + 1)); pending = pending.slice(cut + 1); }
    clearTimeout(timer);
    if (pending) timer = setTimeout(flush, 200); // a line still being written is shown soon anyway
  });
  process.stdin.on('end', () => { clearTimeout(timer); flush(); if (fd !== null) fs.closeSync(fd); });
}

module.exports = { masker };
if (require.main === module) main();
