// Tests scripts/lib/ui-lint.js: ESLint's report becomes finding lines, a clean run exits 0, errors exit 1,
// and a missing kit or a broken eslint is skipped with a reason (exit 3). Uses a fake eslint; never installs anything.
// Run: node tests/ui-lint.test.js
'use strict';
const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');
const { parse } = require('../scripts/lib/ui-lint.js');

let fails = 0;
function test(name, fn) {
  try { fn(); console.log('  ok   ' + name); } catch (e) { fails += 1; console.log('  FAIL ' + name + '\n       ' + e.message); }
}

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'ui-lint-'));
const repo = path.join(dir, 'repo');
const kitDir = path.join(dir, 'kit');
fs.mkdirSync(path.join(repo, 'src'), { recursive: true });
fs.mkdirSync(path.join(kitDir, 'eslint'), { recursive: true });
fs.writeFileSync(path.join(kitDir, 'eslint', 'index.js'), 'export default {}');
fs.writeFileSync(path.join(repo, 'src', 'Bad.tsx'), '<Button className="x" />');
fs.writeFileSync(path.join(repo, 'src', 'Good.tsx'), '<Button />');
const fake = path.join(dir, 'eslint.js');
fs.writeFileSync(fake, `
const fs = require('fs'), path = require('path');
const files = process.argv.slice(process.argv.indexOf('--') + 1);
const out = files.map((f) => ({ filePath: path.resolve(f), messages: fs.readFileSync(f, 'utf8').includes('className=')
  ? [{ ruleId: 'sunset/no-seal-bypass', severity: 2, line: 1, message: 'className on Button.\\nWrap it.' },
     { ruleId: 'sunset/icon-weight', severity: 1, line: 2, message: 'give it weight="duotone"' }] : [] }));
console.log(JSON.stringify(out)); process.exit(out.some((o) => o.messages.some((m) => m.severity === 2)) ? 1 : 0);
`);
const run = (args, env) => spawnSync(process.execPath, [path.join(__dirname, '../scripts/lib/ui-lint.js'), ...args],
  { encoding: 'utf8', env: { ...process.env, FACTORY_HOME: path.join(dir, 'home'), ...env } });

console.log('ui-lint.js');
test('parse: error is HIGH and blocks, warning is MEDIUM, a parse error is HIGH; message on one line, path relative', () => {
  const { lines, blocking } = parse([{ filePath: path.join(repo, 'src', 'A.tsx'), messages: [
    { ruleId: 'r/one', severity: 2, line: 3, message: 'two\nlines' }, { ruleId: 'r/two', severity: 1, line: 4, message: 'warn' },
    { ruleId: null, fatal: true, severity: 2, line: 1, message: 'Unexpected token' }] }], repo);
  assert.strictEqual(blocking, 2);
  assert.match(lines[0], /^- \[HIGH\] \[ui\] two lines: src\/A\.tsx:3\. Failure: .*r\/one\. Fix: .*rules\.md$/);
  assert.match(lines[1], /^- \[MEDIUM\] \[ui\] warn: src\/A\.tsx:4\./);
  assert.match(lines[2], /^- \[HIGH\] \[ui\] Unexpected token: src\/A\.tsx:1\. .*parse-error.*syntax/);
});
test('a file with an error -> exit 1, finding lines printed (the warning too)', () => {
  const r = run([kitDir, repo, 'src/Bad.tsx', 'src/Good.tsx'], { FACTORY_UI_LINT_ESLINT: fake });
  assert.strictEqual(r.status, 1, r.stdout + r.stderr);
  assert.match(r.stdout, /^- \[HIGH\] \[ui\] className on Button\. Wrap it\.: src\/Bad\.tsx:1\./m);
  assert.match(r.stdout, /^- \[MEDIUM\] \[ui\] give it weight/m);
  assert.doesNotMatch(r.stdout, /Good\.tsx/);
});
test('clean files -> exit 0, nothing printed', () => {
  const r = run([kitDir, repo, 'src/Good.tsx'], { FACTORY_UI_LINT_ESLINT: fake });
  assert.strictEqual(r.status, 0, r.stdout + r.stderr);
  assert.strictEqual(r.stdout.trim(), '');
});
test('the config it writes loads the kit\'s rules and the TypeScript parser, for jsx and tsx only', () => {
  const cfg = fs.readFileSync(path.join(dir, 'home', 'ui-lint', 'sunset.config.mjs'), 'utf8');
  assert.match(cfg, /from "\.\/sunset-rules\.mjs"/);
  assert.match(cfg, /tseslint\.parser/);
  assert.match(cfg, /\*\*\/\*\.\{jsx,tsx\}/);
  assert.ok(fs.existsSync(path.join(dir, 'home', 'ui-lint', 'sunset-rules.mjs')));
});
test('a kit without eslint/index.js -> skipped with a reason, exit 3', () => {
  const r = run([path.join(dir, 'nokit'), repo, 'src/Bad.tsx'], { FACTORY_UI_LINT_ESLINT: fake });
  assert.strictEqual(r.status, 3);
  assert.match(r.stdout, /^factory: UI lint skipped: the UI kit has no eslint\/index\.js/);
});
test('eslint that crashes -> skipped with its message, exit 3, never a false pass', () => {
  const broken = path.join(dir, 'broken.js');
  fs.writeFileSync(broken, 'console.error("Oops: config invalid"); process.exit(2);');
  const r = run([kitDir, repo, 'src/Bad.tsx'], { FACTORY_UI_LINT_ESLINT: broken });
  assert.strictEqual(r.status, 3);
  assert.match(r.stdout, /UI lint skipped: eslint failed: .*config invalid/);
});

console.log(fails ? `${fails} failed` : 'all passed');
process.exit(fails ? 1 : 0);
