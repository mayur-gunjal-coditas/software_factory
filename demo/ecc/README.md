# Demo: agent-factory on a fork of ECC

Two issues show both outcomes: one the factory fixes, and one it correctly
refuses and hands to a human.

## Set up the fork (once)

1. Fork [affaan-m/ECC](https://github.com/affaan-m/ECC) to your account.
2. On the fork, open **Settings → General** and enable **Issues**. Forks have
   them off by default.
3. Open the **Actions** tab and enable workflows. Then disable the fork's own
   **CI** workflow (Actions → CI → ⋯ → Disable workflow). ECC's CI runs a
   large OS matrix that the demo does not need.
4. Add the repository secret `ANTHROPIC_API_KEY`.
5. Install the Claude GitHub App on the fork. In Claude Code, run
   `/install-github-app`.
6. Copy [templates/factory.yml](../../templates/factory.yml) to
   `.github/workflows/factory.yml` on the fork's `main` branch, unchanged:
   ECC is Node.js, which the template already assumes.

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

## What to show

1. Label both issues `factory:backlog` and open the **Actions** tab: two runs.
2. Issue 1 ends in `factory:verify` with a PR. Walk through the regression
   test, the fix, and the merge-confidence table.
3. Issue 2 ends in `factory:needs-human` with the agent's explanation.
4. Merge the PR yourself. The factory never merges.
