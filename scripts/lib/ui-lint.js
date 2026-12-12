#!/usr/bin/env node
// Runs the UI kit's own ESLint rules on the .jsx/.tsx files a run changed, and prints one finding per line
// in the format the reviewers use. ESLint and the TypeScript parser live in a private folder
// (~/.agent-factory/ui-lint, installed once), so the repo being worked on needs no lint setup.
// Usage: ui-lint.js <ui-kit-folder> <repo-folder> <file>...
// Exit: 0 clean (warnings may be printed), 1 blocking findings, 3 skipped (the first line says why).
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

const oneLine = (s) => String(s).replace(/\s+/g, ' ').trim();

// ESLint's JSON report -> finding lines. An error is HIGH (blocks the run); a warning is MEDIUM.
function parse(report, repo) {
  const lines = [];
  let blocking = 0;
  for (const f of report) {
    const file = path.relative(repo, f.filePath).split(path.sep).join('/');
    for (const m of f.messages) {
      const high = m.severity === 2 || m.fatal;
      if (high) blocking += 1;
      const rule = m.ruleId || 'parse-error';
      const fix = m.ruleId ? `follow ${rule} in .factory/ui-kit/agents/rules.md` : 'fix the syntax so the file can be read';
      lines.push(`- [${high ? 'HIGH' : 'MEDIUM'}] [ui] ${oneLine(m.message)}: ${file}:${m.line || 1}. Failure: breaks the UI kit's rule ${rule}. Fix: ${fix}`);
    }
  }
  return { lines, blocking };
}

function skip(why) {
  console.log(`factory: UI lint skipped: ${why}`);
  process.exit(3);
}

function ensureTooling(tool) {
  const eslintJs = path.join(tool, 'node_modules', 'eslint', 'bin', 'eslint.js');
  if (fs.existsSync(eslintJs)) return eslintJs;
  fs.mkdirSync(tool, { recursive: true });
  fs.writeFileSync(path.join(tool, 'package.json'), JSON.stringify({ name: 'factory-ui-lint', private: true, type: 'module' }));
  console.log('factory: installing the UI lint tools once (eslint 9, typescript-eslint)...');
  // Fixed arguments only. Windows needs a shell to start npm.cmd.
  const r = spawnSync('npm', ['install', '--no-audit', '--no-fund', '--ignore-scripts', 'eslint@9', 'typescript-eslint@8'],
    { cwd: tool, encoding: 'utf8', timeout: 300000, shell: process.platform === 'win32' });
  if (r.status !== 0 || !fs.existsSync(eslintJs)) skip(`could not install eslint and typescript-eslint (${oneLine((r.stderr || r.error || '').toString()).slice(0, 200)}); connect to the internet once, or install them in ${tool}`);
  return eslintJs;
}

function main(argv) {
  const [kitDir, repo, ...files] = argv;
  if (!kitDir || !repo || !files.length) skip('usage: ui-lint.js <ui-kit-folder> <repo-folder> <file>...');
  const rules = path.join(kitDir, 'eslint', 'index.js');
  if (!fs.existsSync(rules)) skip('the UI kit has no eslint/index.js');
  const tool = path.join(process.env.FACTORY_HOME || path.join(os.homedir(), '.agent-factory'), 'ui-lint');
  // FACTORY_UI_LINT_ESLINT: use this eslint.js instead of installing one (the tests use it).
  const eslintJs = process.env.FACTORY_UI_LINT_ESLINT || ensureTooling(tool);
  fs.mkdirSync(tool, { recursive: true });
  fs.copyFileSync(rules, path.join(tool, 'sunset-rules.mjs')); // a local copy, so it loads as a module wherever the kit is
  fs.writeFileSync(path.join(tool, 'sunset.config.mjs'), [
    'import sunset from "./sunset-rules.mjs"',
    'import tseslint from "typescript-eslint"',
    'export default [{ files: ["**/*.{jsx,tsx}"], languageOptions: { parser: tseslint.parser }, ...sunset.configs.recommended }]',
    '',
  ].join('\n'));
  const r = spawnSync(process.execPath, [eslintJs, '-c', path.join(tool, 'sunset.config.mjs'), '--no-warn-ignored', '-f', 'json', '--', ...files],
    { cwd: repo, encoding: 'utf8', timeout: 300000, maxBuffer: 20 * 1024 * 1024 });
  let report;
  try { report = JSON.parse(r.stdout); } catch { report = null; }
  if (!Array.isArray(report) || r.status > 1) skip(`eslint failed: ${oneLine(r.stderr || r.stdout || r.error || '').slice(0, 300)}`);
  const { lines, blocking } = parse(report, repo);
  lines.forEach((l) => console.log(l));
  process.exit(blocking > 0 ? 1 : 0);
}

module.exports = { parse };
if (require.main === module) main(process.argv.slice(2));
