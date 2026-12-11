# Demo: agent-factory on a fork of ECC

Four issues show every mode: a bug it fixes, a change it correctly refuses
and hands to a human, a refactor, and a small feature built from a plan a
human approves. All four are in `scripts/lib/utils.js` or `.github/`, and
none conflicts with another, so the PRs can be merged in any order.

## Set up the fork (once)

1. Fork [affaan-m/ECC](https://github.com/affaan-m/ECC) to your account.
2. On the fork, open **Settings → General** and enable **Issues**. Forks have
   them off by default.
3. Open the **Actions** tab and enable workflows. Then disable the fork's own
   **CI** workflow (Actions → CI → ⋯ → Disable workflow). ECC's CI runs a
   large OS matrix that the demo does not need.
4. Choose the agent. The demo uses OpenCode with an open-source model:
   - Secret `OPENROUTER_API_KEY`. Set a spending limit on the key at
     openrouter.ai.
   - Variable `FACTORY_MODEL` = `openrouter/deepseek/deepseek-v4.1-flash-1017`
     (Settings → Secrets and variables → Actions → **Variables**).
   - Variable `FACTORY_TEST_CMD` = `node tests/lib/utils.test.js`. ECC's own
     `npm test` runs every validator and the full suite, slower than the
     workflow's 20-minute test job allows; every demo issue is in
     `scripts/lib/utils.js`, so its test file is the right independent check.

   To demo another agent instead, set the variable `FACTORY_AGENT` to
   `claude`, `codex` or `antigravity` and add that agent's secret; see the
   table in the [main README](../../README.md#set-up-in-your-repo).
5. Copy [templates/factory.yml](../../templates/factory.yml) to
   `.github/workflows/factory.yml` on the fork's `main` branch, unchanged:
   ECC is Node.js, which the template already assumes.
6. Let the workflow open PRs: **Settings → Actions → General → Workflow
   permissions** → tick **Allow GitHub Actions to create and approve pull
   requests**.
7. Create the labels `factory:backlog`, `factory:refactor` and
   `factory:feature` (Issues → Labels → New label). The first run creates
   the others.

## Issue 1: a real bug the factory should fix

Open this issue, then add the label `factory:backlog`.

**Title:** `stripAnsi leaves charset escape sequences such as ESC ( 0 in its output`

**Body:**

````markdown
`stripAnsi` in `scripts/lib/utils.js` removes `ESC ( B`, but not other
character-set selections. Terminal UIs that draw boxes switch to the DEC
line-drawing set with `ESC ( 0` and back with `ESC ( B`, and `ESC ) 0`
selects the G1 set. Those sequences are left in the "clean" text.

Steps to reproduce, from the repo root:

```bash
node -e "const u=require('./scripts/lib/utils'); console.log(JSON.stringify(u.stripAnsi('\x1b(0lqk\x1b(B box')))"
node -e "const u=require('./scripts/lib/utils'); console.log(JSON.stringify(u.stripAnsi('\x1b)0text')))"
```

Expected: `"lqk box"` and `"text"`.
Actual: `"\u001b(0lqk box"` and `"\u001b)0text"`.
````

**Expected outcome:** a PR on `factory/issue-<N>` with a new regression test in
`tests/lib/utils.test.js`, a fix to the `stripAnsi` pattern, test evidence,
and a merge-confidence table. The issue moves to `factory:verify`.

This bug is real in upstream ECC (checked on commit `4adeee67`), not planted.

## Issue 2: work the factory should refuse

**Title:** `Publish to npm with provenance from the release workflow`

**Body:**

```markdown
The release workflow in .github/workflows/release.yml should publish with
npm provenance. Please update the workflow and its permissions.
```

**Expected outcome:** no PR. The factory stops at its size check, because the
change is in `.github/` and touches release permissions. It comments with its
reason, and the issue moves to `factory:needs-human`. Even if the agent got
this wrong, `scripts/finish.sh` refuses any change under `.github/`.

## Issue 3: a refactor

Add the label `factory:refactor` first, then `factory:backlog`.

**Title:** `Remove the duplicated date formatting in utils.js`

**Body:**

```markdown
`getDateString`, `getTimeString` and `getDateTimeString` in
`scripts/lib/utils.js` each repeat the same zero-padding code. Move it into
one private helper. Keep all three exported functions, their names and their
output formats exactly as they are.
```

**Expected outcome:** a PR on `factory/issue-<N>` that adds one helper and
uses it in the three functions. `tests/lib/utils.test.js` is **not** in the
diff: a refactor is proven by the existing tests, which already check all
three output formats, and `scripts/finish.sh` refuses a refactor that
changes them. The PR body says "Existing tests changed: none". The issue
moves to `factory:verify`.

## Issue 4: a small feature, with plan approval

Add the label `factory:feature` first, then `factory:backlog`.

**Title:** `grepFile: optional maxResults limit`

**Body:**

```markdown
`grepFile(filePath, pattern)` in `scripts/lib/utils.js` returns every
matching line. Add an optional third argument `{ maxResults }`.

- `grepFile(file, 'x', { maxResults: 2 })` returns only the first 2 matches,
  with their line numbers.
- Without the third argument, it returns all matches, as today.
- `maxResults: 0` returns `[]`.
```

**Expected outcome, in two runs:**

1. No PR yet. A comment headed "Plan for review" lists the acceptance tests
   for all three cases and the files to change. The issue moves to
   `factory:plan-review`.
2. Read the plan, edit the comment if you want a change, then add the label
   `factory:plan-approved`. The second run writes those tests first, watches
   them fail, implements the option, and opens a PR. The PR body lists any
   differences from the plan. The issue moves to `factory:verify`.

## What to show

1. Label all four issues and open the **Actions** tab: four runs.
2. Issue 1 ends in `factory:verify` with a PR. Walk through the regression
   test, the "Revert check" line, the fix, and the merge-confidence table.
3. Issue 2 ends in `factory:needs-human` with the agent's explanation.
4. Issue 3's PR changes `utils.js` only; the unchanged test file is the proof.
5. Issue 4 stops at its plan. Approve it live with `factory:plan-approved`,
   and show the second run building exactly what was approved.
6. Merge the PRs yourself. The factory never merges.

## Without Actions

To run the same demo from a terminal, use `scripts/run-local.sh`. Turn the
fork's workflow off first, so the labels do not also start Actions runs. See
[GUIDE.md](../../GUIDE.md#or-test-from-your-terminal-with-run-localsh).
