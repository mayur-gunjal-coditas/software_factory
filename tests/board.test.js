// Tests docs/board.js, the dashboard's data logic. Run: node tests/board.test.js
'use strict';
const assert = require('assert');
const { stageOf, parseFooter, parseConfidence, buildBoard } = require('../docs/board.js');

let fails = 0;
function test(name, fn) {
  try {
    fn();
    console.log('  ok   ' + name);
  } catch (e) {
    fails += 1;
    console.log('  FAIL ' + name + '\n       ' + e.message);
  }
}

const issue = (number, labels, state = 'open', title = 'Issue ' + number) => ({
  number, title, state, html_url: 'https://github.com/o/r/issues/' + number,
  labels: labels.map((name) => ({ name })),
});
const pull = (n, body, extra = {}) => ({
  number: 100 + n, head: { ref: 'factory/issue-' + n, sha: 'sha' + n }, html_url: 'https://github.com/o/r/pull/' + (100 + n),
  state: 'open', merged_at: null, body, ...extra,
});
const footer = (agent, model) => `\n\n_agent-factory · agent: ${agent} · model: ${model}_\n`;

console.log('board.js');

test('stageOf: label decides the open stage; closed is done; others ignored', () => {
  assert.strictEqual(stageOf(issue(1, ['factory:backlog'])), 'backlog');
  assert.strictEqual(stageOf(issue(1, ['bug', 'factory:verify'])), 'verify');
  assert.strictEqual(stageOf(issue(1, ['factory:verify'], 'closed')), 'done');
  assert.strictEqual(stageOf(issue(1, ['bug'])), null);
  assert.strictEqual(stageOf(issue(1, ['factory:backlog', 'factory:needs-human'])), 'needs-human');
});

test('stageOf: a feature plan waiting for approval needs a human; an approved one is in progress', () => {
  assert.strictEqual(stageOf(issue(1, ['factory:feature', 'factory:plan-review'])), 'needs-human');
  assert.strictEqual(stageOf(issue(1, ['factory:feature', 'factory:plan-approved'])), 'in-progress');
  assert.strictEqual(stageOf(issue(1, ['factory:refactor', 'factory:backlog'])), 'backlog');
});

test('parseFooter reads agent and model; null without a footer', () => {
  assert.deepStrictEqual(parseFooter('body' + footer('opencode', 'openrouter/google/gemma-4-31b-it:free')),
    { agent: 'opencode', model: 'openrouter/google/gemma-4-31b-it:free' });
  assert.strictEqual(parseFooter('no footer here'), null);
  assert.strictEqual(parseFooter(null), null);
});

test('parseConfidence reads the reviewer heading, any case', () => {
  assert.strictEqual(parseConfidence('### Merge confidence: High\n| x |'), 'High');
  assert.strictEqual(parseConfidence('**Merge confidence:** low'), 'Low');
  assert.strictEqual(parseConfidence('nothing'), null);
});

test('buildBoard places cards, links PRs and runs, skips non-factory items', () => {
  const issues = [
    issue(1, ['factory:verify'], 'open', 'stripAnsi bug'),
    issue(2, ['factory:needs-human']),
    issue(3, ['factory:verify'], 'closed'),
    issue(4, ['bug']),
    { ...issue(5, ['factory:verify']), pull_request: {} },
  ];
  const pulls = [
    pull(1, '### Merge confidence: Medium' + footer('opencode', 'm1')),
    pull(3, 'x' + footer('claude', 'm2'), { state: 'closed', merged_at: '2026-12-10T00:00:00Z' }),
    { head: { ref: 'feature/other' }, html_url: 'x', state: 'open', body: '' },
  ];
  const runs = [
    { display_title: 'stripAnsi bug', html_url: 'run-new', status: 'completed', conclusion: 'success' },
    { display_title: 'stripAnsi bug', html_url: 'run-old', status: 'completed', conclusion: 'failure' },
  ];
  const b = buildBoard(issues, pulls, runs);
  const col = (k) => b.columns.find((c) => c.key === k).cards.map((c) => c.number);

  assert.deepStrictEqual(col('verify'), [1]);
  assert.deepStrictEqual(col('needs-human'), [2]);
  assert.deepStrictEqual(col('done'), [3]);
  assert.deepStrictEqual(col('backlog'), []);
  const c1 = b.columns.find((c) => c.key === 'verify').cards[0];
  assert.strictEqual(c1.pr.confidence, 'Medium');
  assert.strictEqual(c1.pr.number, 101);
  assert.strictEqual(c1.pr.sha, 'sha1', 'card carries the head commit to approve');
  assert.strictEqual(c1.agent, 'opencode');
  assert.strictEqual(c1.run.url, 'run-new', 'newest run wins');
  assert.strictEqual(b.columns.find((c) => c.key === 'done').cards[0].pr.state, 'merged');
  assert.deepStrictEqual(b.totals, { issues: 3, prs: 2, merged: 1, needsHuman: 1 });
  assert.deepStrictEqual(b.agents, [
    { agent: 'opencode', prs: 1, merged: 0 },
    { agent: 'claude', prs: 1, merged: 1 },
  ]);
});

test('buildBoard copes with empty or missing data', () => {
  const b = buildBoard(undefined, undefined, undefined);
  assert.strictEqual(b.columns.length, 5);
  assert.strictEqual(b.totals.issues, 0);
});

if (fails) {
  console.log(fails + ' failed');
  process.exit(1);
}
console.log('all passed');
