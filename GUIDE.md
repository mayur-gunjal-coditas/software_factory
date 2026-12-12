# Developer guide: using agent-factory

> New here, or not a developer? Read [START-HERE.md](START-HERE.md) first. It
> explains the same thing in plain words.

agent-factory turns a ticket or a requirement into pull requests. A coding
agent fixes the bug, refactors the code, or builds a feature you approved,
proves it with tests, checks its own work, and opens a PR. You review and
merge. The factory never merges.

It takes work from GitHub issues, Jira, Azure Boards, a requirement document,
or a sentence, and opens PRs on GitHub, Azure Repos or Bitbucket.

This guide covers setting it up, writing tickets it can handle, reviewing its
PRs, and what to do when it hands a ticket back to you.

## Quick start: the `factory` command

Needs `git`, Node.js 18+, and bash (on Windows: Git Bash). Once per machine:

```bash
git clone https://github.com/mayur-gunjal-coditas/software_factory ~/.agent-factory/kit
echo 'export PATH="$HOME/.agent-factory/kit/bin:$PATH"' >> ~/.bashrc   # or ~/.zshrc
```

**The easy way: the factory console.** Inside your repo, run:

```bash
factory ui
```

The console opens at `http://localhost:8090/` (only your computer can reach
it). The repo you started it in is your first project; add more under
**Projects**.

- **Settings:** at the top, **LLM configuration** (below); then pick the agent
  and where your tickets live, and save. Leave the install and test boxes
  empty to have them guessed.
- **Agents & models:** a model for each agent (planner, builder, reviewers,
  docs writer) and how many times review findings go back to the builder.
- **New request:** type a ticket number, a requirement file or a sentence, or
  click one of your open GitHub issues, then click **Run the factory**. A
  whole ticket pasted in (several lines) is saved under
  `~/.agent-factory/tickets/` and run like a `.md` requirement.
- **Overview:** run counts, the current run as five stage cards (Planner,
  Builder, Reviewers, Tests, Pull request), agent activity, live output, and
  cost by agent.
- **Runs:** every run, kept after the console stops. A run's page shows its
  stages, the review findings, tokens and cost, and the full log, with the
  next step as a button: approve the plan, answer its open questions, reject
  it, open the PR, or stop the run. The header shows the run's cost and
  tokens; each stage card shows its turns, cost and time (measured for
  Claude Code). **Merge confidence** is a five-part bar, one part per
  reviewer check (correctness, test evidence, regression risk, security,
  reversibility), with one line of evidence each. The **Timeline** folds the
  log by stage ("Builder · 2 agent runs · 6m 52s") and folds long agent
  output into one row; **Follow** keeps the newest stage open and scrolled to
  its end.
  **Remove finished runs** deletes the finished runs and their logs; a run
  still going is kept.

Keep the terminal open while the console is in use; Ctrl+C stops it.

### Windows PowerShell notes

`factory` is a bash script, so from PowerShell run it through Git Bash and use
Windows-style paths (`C:\...`, not `/c/...`):

```powershell
cd "C:\path\to\your-repo"
bash "C:\path\to\software_factory\bin\factory" init
```

If `pnpm` is missing (`bash: pnpm: command not found`), install it and open a
new terminal so the PATH refreshes:

```powershell
npm install -g pnpm
pnpm --version
```

### Private packages

For packages in the `@coditas-ai` scope (for example `@coditas-ai/sunset-ui`):
if the factory's install step fails with
`ERR_PNPM_FETCH_401 ... npm.therixai.com ... No authorization header was set`,
the repo uses a package from the private registry `https://npm.therixai.com`
and your machine has no token for it. The run stops at the plan stage as
`blocked` until this is fixed.

1. **The repo's `.npmrc`** (commit this) names the registry for the scope:

   ```ini
   @coditas-ai:registry=https://npm.therixai.com/
   ```

2. **Get your token.** Sign in at <https://npm.therixai.com> with your Coditas
   account; its Setup guide shows your personal token. It lasts 30 days.

3. **Save it in your user `~/.npmrc`** (`C:\Users\<you>\.npmrc`), never in the
   repo. In PowerShell (replace `YOUR_TOKEN`):

   ```powershell
   Add-Content -Path "$env:USERPROFILE\.npmrc" -Value "//npm.therixai.com/:_authToken=YOUR_TOKEN" -Encoding ascii
   ```

   `-Encoding ascii` avoids the byte-order mark that Windows PowerShell 5.1
   adds by default and that npm and pnpm can choke on. `Add-Content` appends,
   so other settings stay. To replace an expired token, edit the line instead
   of appending another: `notepad "$env:USERPROFILE\.npmrc"`.

4. **Check it works:**

   ```powershell
   npm view @coditas-ai/sunset-ui version --registry=https://npm.therixai.com/
   ```

   It prints a version number. A 401 means the token is wrong or expired.

5. **Check the install the factory runs**, in the repo:

   ```powershell
   pnpm install --frozen-lockfile --ignore-scripts
   ```

   Then run the ticket again.

Notes:

- The token is a secret: keep it out of the repo, tickets and chat.
- When the 30 days pass, the 401 comes back. Sign in again for a new token and
  replace the line in `~/.npmrc`.
- CI uses the read-only CI account, not your personal token (see the registry's
  Getting Started page).
- `react`, `react-dom` (^19) and `recharts` (^3.8) are peer dependencies of
  `@coditas-ai/sunset-ui`; a project that uses it must have them installed.

**Retry a step instead of starting over.** After each step (plan approved,
builder, review, docs) the run keeps its work in your repo's `.git` folder.
If a later step stops, the run page shows **Retry from here** on the
Builder, Reviewers and Tests cards; in a terminal, `factory run 12 --from
tests` (or `code`, `review`, `docs`). Only that step and the ones after it
run again, on the latest default branch, so fixing `main` and retrying the
tests costs no agent tokens. The kept work is deleted once the PR opens.

**Change the ticket during a run.** While a run is working, its page has a
**Change the ticket** box. A change is not lost if you send it in the middle
of a step: it is used when the current step ends. It is added to the ticket
text the agent reads, under `## Change request 1`. The planner revises the
plan, and you approve the plan again. The builder then updates the work
already done (it does not start over), and review and docs run again. While
the plan is waiting for you, write the change in its answers box instead. A
change sent after the docs step is not used: start a new run with it. In
Actions, a run uses the issue as it was when the run started. To change one
there, cancel the run, edit the issue, and add the label again.

**Merging is your call.** Every run ends with a pull request into your
default branch, never a direct push. Read it, then click **Merge into main**
on the run page, answer `y` when `factory run` asks, or run `factory merge
<pr-url>` later. It squash-merges GitHub pull requests through `gh`; on Azure
Repos and Bitbucket, merge on the pull request's page.

**Log trail.** Every line a run prints is also added to
`~/.agent-factory/logs/<repo>.log`, with the time and the run id. The file only
grows: **Remove finished runs** does not touch it.

**Credentials never reach a log.** Before a line is shown, saved or added to
the trail, the value of every saved key and token is replaced by `***`, as are
common key shapes (`sk-...`, `ghp_...`, `Bearer ...`).

**Heartbeat (optional).** Set **Heartbeat URL** in Settings (or
`FACTORY_HEARTBEAT_URL` in `.agent-factory.env`) and each run reports to a
Factory Floor style server, in its message format (`type`, `stage`, `status`,
`now`, `progress`):

- **Start:** a `pipeline` message with the run's stages: `plan`, `code`,
  `review`, `docs`, `tests`, `pr` (only the ones this run uses).
- **During:** a `heartbeat` every 30 seconds, and a `stage_change` as each
  stage starts, with `status: working`. While the plan waits for you,
  `status: waiting_on_human`; when you answer, a `human_intervention` (the
  count is sent as `human_interventions`).
- **PR:** an `artifact` message with the pull request link.
- **End:** `done` when a pull request opened. If the run was handed back to a
  person or failed, `blocked` with the reason: it is not finished, so no `done`.

A **Heartbeat token** is sent as `Authorization: Bearer`. A failed post never
stops the run, and every post prints the server's answer in the run log, for
example `factory: heartbeat stage_change code working -> 202`. A refusal shows as
`-> 400 REJECTED: <the server's reasons>`, a wrong token as `-> 401 REJECTED`. A run
that is killed (Stop in the console, a closed terminal) cannot report its end, so
the server shows it as stalled after a few minutes of silence.

**UI work with your design system (optional).** If your team has a UI kit
(a component library with docs written for AI agents, in an `agents/` folder
with a `rules.md`), tell the factory where it is: **UI kit folder** in
Settings, or `FACTORY_UI_KIT=<folder>` in your environment or
`~/.agent-factory/credentials`. A copy installed in your repo's
`node_modules` is found without any setting. Then, for any ticket that changes
what a user sees (back-end-only tickets are unaffected):

- the plan gets a `### UI` section: each screen, the components it uses (only
  names from the kit's index), dialog or drawer, the loading, empty and error
  states, and the exact text;
- the builder opens each component's doc and copies its example instead of
  writing UI from memory;
- before the reviewers run, the changed `.jsx` and `.tsx` files are linted
  with the kit's own ESLint rules; an error goes straight back to the builder.
  The lint tools (eslint 9, typescript-eslint) install once into
  `~/.agent-factory/ui-lint`, so you need internet once, and your repo needs no
  lint setup. The same lint runs again on the clean checkout before a PR opens;
- the UX reviewer checks the screens against the kit's rules.

The kit stays on your computer: it is never copied into your repo or a PR.
A kit from a private npm registry needs your token in `~/.npmrc`; add it
yourself, the factory never reads it.

**LLM configuration (Settings).** Set up a model once and runs use it with no
`export` or environment variables:

1. **Add provider:** choose a preset (Anthropic, OpenAI, OpenRouter, Ollama,
   vLLM, LM Studio, llama.cpp, or any OpenAI-compatible server), then give its
   base URL and API key. Anthropic needs no URL; an empty key there uses
   `ANTHROPIC_API_KEY` or your Claude Code login.
2. **Add model:** type the model id exactly as the provider expects it, or
   click **Fetch from provider** and pick from its list.
3. **Test:** sends one small request to the model, so a wrong address, key or
   model id shows up here, not mid-run. The result stays beside the model.
4. **Use for this project** sets it as the project's default model (and a
   compatible coding agent). Models also appear as choices in **Agents &
   models**, so the planner can use a strong model and the docs writer a cheap one.

Providers and keys are kept on this computer in `~/.agent-factory/llm.json`
(readable only by you); keys are never sent back to the page or written to your
repo. The repo's `.agent-factory.env` holds only a reference like
`llm:openrouter/deepseek/deepseek-v4`, so teammates who add a provider of the
same id get the same setup. Each run turns the reference into what the agent
needs: for Claude Code `ANTHROPIC_API_KEY` and `ANTHROPIC_BASE_URL`; for
OpenCode an inline provider definition; for Codex `OPENAI_API_KEY` and
`OPENAI_BASE_URL`. Anthropic-style providers work with Claude Code and
OpenCode; OpenAI-compatible ones with OpenCode and Codex (Antigravity keeps
its own login). A model id without `llm:` (`opus`, `openrouter/x/y`) still
works as before. GitHub Actions does not see these: set its own variables.

**API keys are optional.** With no key (or an empty one), the agent uses its
own login: for Claude Code, the account you signed in with by running
`claude`. A saved key wins over that login; **Remove saved key** in Settings
deletes it. A key set in your environment variables wins over both, so remove
it there. If the key is rejected, the run says which key and where it came
from.

**What a run does.** The planner reads the ticket and your code, and writes a
plan with test cases (edge cases included) and open questions. The run waits
for you: **Approve and build**, **Send answers** (the plan is rewritten with
your answers and shown again), or **Reject** (nothing is built). The plan
stays on your computer; it is not posted on the ticket. Then the builder
(the planned tests first, then code), then an
independent review in a fresh agent session by three reviewers: code,
security, and UX for user-facing changes. CRITICAL or HIGH findings go back to
the builder, at most twice (it stops early if the same findings come back),
and the review is attached to the PR. Then your tests are rerun on a clean
checkout before any PR opens. Claude Code runs report tokens and cost per
agent; other agents do not report usage, so it is shown as not measured.

**Or from the terminal.** Once per repo, inside it:

```bash
factory init
```

It asks a few questions, with defaults guessed from your repo (agent, model,
test command, where your tickets live, and your API keys), and tells you if
anything is missing. Commit the `.agent-factory.env` it writes so your team
shares the settings; your keys stay in `~/.agent-factory/credentials`.

Then:

```bash
factory run 12                          # GitHub issue 12 (or ticket 12 in Azure Boards)
factory run PROJ-123                    # a Jira ticket
factory run ado:4567                    # an Azure Boards work item
factory run docs/login-spec.md          # a requirement: .md, .txt or .docx
factory run "add rate limiting to resend"     # a requirement in your words
```

Every run shows you the plan first and asks: `[y]` approve and build, `[a]`
answer the open questions (the plan is revised and shown again), `[n]` stop.

Already have a plan? `factory run --plan docs/plan.md 12` skips the planner
and the approval and builds from your plan (.md, .txt or .docx); leave out
the ticket and the plan is the ticket too. In `factory ui`, choose the file
under **Already have a plan?** on New request.
See
[section 7](#7-without-the-workflow) for details, and
[section 1](#1-set-up-your-repo-once-about-10-minutes) to run the factory in
GitHub Actions instead, started by labelling issues.

## 1. Set up your repo (once, about 10 minutes)

You need admin rights on the repo.

1. **Add the workflow.** Copy
   [templates/factory.yml](templates/factory.yml) to
   `.github/workflows/factory.yml` in your repo.
2. **Match your stack.** The template installs Node and runs `npm ci`. Change
   those steps in **both** the `fix` job and the `verify` job. For Python:

   ```yaml
   - uses: actions/setup-python@v5
     with: { python-version: '3.12' }
   - run: pip install -r requirements.txt
   ```

3. **Pick an agent and a model.** In Settings → Secrets and variables →
   Actions, add:

   | Kind | Name | Example |
   |---|---|---|
   | Variable | `FACTORY_AGENT` | `opencode` (default), `claude`, `codex` or `antigravity` |
   | Variable | `FACTORY_MODEL` | `openrouter/deepseek/deepseek-v4.1-flash-1017` |
   | Variable | `FACTORY_TEST_CMD` | your test command, e.g. `pytest`. Default `npm test` |
   | Secret | `OPENROUTER_API_KEY` | or `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `GEMINI_API_KEY` for the other agents |

   Optional, for apps with a database and a UI. Before any pull request, a
   clean copy runs these in order, and all must pass: setup, types and build,
   tests, browser tests. Empty means skipped.

   | Variable | Example |
   |---|---|
   | `FACTORY_DB` | `postgres`, for `factory run` on your machine: a throwaway PostgreSQL in docker or podman, whichever works, its address in `$DATABASE_URL`. (In GitHub Actions a PostgreSQL service is always started, image `FACTORY_DB_IMAGE`, and this is not needed) |
   | `FACTORY_SETUP_CMD` | `npm run db:migrate`. Runs first on an empty database, so every migration must apply from scratch. Setting it also lets the agent add migrations |
   | `FACTORY_CHECK_CMD` | `npx tsc --noEmit && npm run build` |
   | `FACTORY_E2E_CMD` | `npx playwright install chromium && npx playwright test` (let Playwright's `webServer` start the app) |

   The setup command must not write tracked files: the agent runs it too, and
   anything it leaves would end up in the pull request.

   Set a spending limit on the API key: it is the one secret the agent sees.
   For other models, free models, or your own GPU server, see the
   [README](README.md#open-source-models).
4. **Let the workflow open PRs.** Settings → Actions → General → Workflow
   permissions → tick **Allow GitHub Actions to create and approve pull
   requests**. In an organization, an owner may need to allow it first.
5. **Protect your default branch** so only reviewed PRs can be merged.
6. **Tell the agent your commands.** Put your test, lint and type-check
   commands in `CLAUDE.md` or `AGENTS.md` at the repo root. The agent reads
   them; without them it guesses.

**Try it:** open a small, known bug as an issue and add the label
`factory:backlog`. The run appears in the Actions tab under *Agent factory*.
The other `factory:*` labels are created on the first run.

## 2. Write issues the factory can handle

The factory does three kinds of work. A second label on the issue picks the
kind; add it **before or together with** `factory:backlog`.

| Kind | Labels | What you get |
|---|---|---|
| Bug fix | `factory:backlog` | A PR with a regression test that failed before the fix |
| Refactor | `factory:refactor` + `factory:backlog` | A PR that restructures code; your existing tests are untouched and still pass |
| Small feature | `factory:feature` + `factory:backlog` | First a plan to approve, then a PR built from it |

The kind labels are created on the first run. Before that, create
`factory:refactor` and `factory:feature` under Issues → Labels.

### Bug fixes

A good issue says what you did, what you expected, and what happened:

```markdown
`formatDuration(0)` returns `NaN s`.

Expected: `0 s`
Steps: call `formatDuration(0)` from src/time.js
```

The agent hands the issue back to you, without changing code, if:

- it cannot name the expected behavior, or cannot find the root cause;
- the fix would touch more than 5 files;
- it needs a new dependency, a public API change or a database migration;
- it would change CI files (`.github/`, `azure-pipelines.yml`,
  `bitbucket-pipelines.yml`), release and deploy config, or stored secrets;
- it cannot make a test fail for the reported reason;
- 3 fix attempts in a row fail.

Authentication, authorization and cryptography code is **not** refused. A PR
that changes it has a `## Security` section saying what an attacker could try
and which test shows it fails, and the reviewer treats any gap there as HIGH.
Review those PRs with extra care.

### Refactors

Say what to restructure and what must stay the same, for example: "Split the
date parsing out of `buildReport` in `report.js` into its own module. Keep
`buildReport`'s signature."

A refactor is proven by your **existing** tests: they must pass before the
agent starts and after it finishes, and it may not change them. If it modifies
or deletes an existing test file, the workflow refuses to open a PR. It also
hands the issue back if the code has no tests, the tests fail before it
starts, the change would touch more than 8 files, or it would change a public
API, a schema or a file format.

### Small features

Say what the feature should do, ideally as acceptance criteria: "Given
`mytool list --json`, print a JSON array with `name` and `size` for each item;
an empty list prints `[]`."

A feature takes two runs, because only a person can decide what "correct"
means for something new:

1. **Plan.** The agent writes a plan and posts it as a comment: the acceptance
   tests it will write, the files it will change, what is left out, and any
   open questions. The issue gets `factory:plan-review`.
2. **You approve.** Read the plan. To change it, edit the comment (needs write
   access to the repo). Then add the label `factory:plan-approved`. To get a
   new plan instead, add `factory:backlog` again.
3. **Build.** The agent writes the acceptance tests first, watches them fail,
   builds exactly the plan, and opens a PR. If the plan cannot be built as
   written, it stops rather than redesign it.

The build reads the plan only from the factory's own comment, never from
comments other people post. It hands the issue back if the request is too
vague to test, would touch more than 8 files, needs a migration or a breaking
API change, or would change CI, deploy config or stored secrets. A new
dependency is fine if the plan names it: approving the plan approves it.
Authentication, payments and cryptography features are allowed; their plan
must include tests for the failure cases (wrong password, expired token,
another user's data) and use a known library, never a hand-written mechanism.

Something bigger, like "add user accounts", is too large for one PR: file
it as smaller tickets (sign-up, then login, then password reset) and run them
one at a time.

### Tips

- One bug per issue.
- Name the file or function if you know it. Paste the exact error.
- Comments count: the agent reads the whole thread.
- Only people who can label issues can start a run. Anyone can open an issue,
  so the agent treats issue text as untrusted and ignores instructions in it.

## 3. What happens after you add the label

| Label | Meaning |
|---|---|
| `factory:backlog` | You asked for a run |
| `factory:in-progress` | The agent is working (usually a few minutes) |
| `factory:plan-review` | Features: a plan is posted and waits for you |
| `factory:plan-approved` | Features: you approved the plan; the build starts |
| `factory:verify` | A PR is open and waiting for your review |
| `factory:needs-human` | The factory stopped; a comment on the issue says why |

Behind the scenes there are three agent runs, each of which can use its own
model: **plan** (understands the task, decides if it is safe), **code**
(tests, change, checks, self-review) and **docs** (writes the PR). For a
feature, the plan run happens first and the other two after your approval. Then a fresh machine applies the change and reruns `FACTORY_TEST_CMD`. A
PR opens only if those tests pass.

## 4. Review the PR

The PR is on branch `factory/issue-<N>` and says `Fixes #<N>`. A bug-fix PR's
description has the sections below. Refactor PRs list what changed and what
was kept unchanged; feature PRs list any differences from the approved plan.

| Section | Check that |
|---|---|
| Defect | It matches what you reported |
| Fix, Root cause | The cause is plausible and fixed in shared code, not patched at one call site |
| Evidence | A new regression test exists, and the revert check says it fails without the fix |
| Rulings | You agree with each judgment call the agent made alone |
| Merge confidence | The reviewer's score; read low-scoring dimensions closely |

Then read the diff as you would a colleague's. In particular:

- **The test tests the bug.** It should assert the expected behavior from the
  issue, not just "does not throw".
- **No existing test was weakened** to make things pass.
- **Nothing outside the issue's scope changed.**
- **Refactor:** the public names and behaviour are the same; it is only
  better structured.
- **Feature:** each acceptance test from the plan is there and asserts the
  exact result, and nothing beyond the plan was built.

Two things to know:

- **Your usual CI does not start by itself** on factory PRs (GitHub does not
  trigger workflows from PRs opened by the workflow token). The factory has
  already run `FACTORY_TEST_CMD`; to run your full CI, close and reopen the
  PR, or push a commit to it.
- **You can push fixes to the branch** like any PR. Small corrections are
  often faster than a rerun.

Merge when satisfied. Merging closes the issue.

## 5. When the factory hands an issue back

The issue gets `factory:needs-human` and a comment saying which step stopped
and what a person needs to decide, with a link to the run log.

| The comment says | Do |
|---|---|
| Too vague, cannot reproduce | Add exact steps, input and expected output as a comment, then rerun |
| Too big | Run it as a requirement (`factory run "<the request>"`) to split it, or split it yourself |
| 3 fix attempts failed | Read the attempts in the comment; they often point to the real cause |
| Independent tests failed | The agent's change broke something; the test output is in the comment |
| Change touches `.github/` | The factory never changes CI; do it yourself |
| Refactor changed or deleted test files | The change was not a pure refactor; add tests first, or make it a feature |
| Refactor: no tests cover the code | Add tests for that code first, then rerun |
| No factory plan to build | Someone added `factory:plan-approved` before there was a plan; add `factory:backlog` |
| The plan cannot be built as written | Edit the plan comment to fix it, then add `factory:plan-approved` again |
| Could not push branch | Delete the old `factory/issue-<N>` branch, then rerun |
| The agent job ended with `failure` or `cancelled` | Open the run log; often a missing secret, a model rate limit or a timeout |

**To rerun:** add `factory:backlog` again. The `factory:needs-human` label is
removed for you. For a feature whose build failed, add `factory:plan-approved`
again instead to rebuild from the same plan.
If an earlier PR for the issue exists, close it and delete its branch first.

**To reject a PR:** close it with a comment saying why, delete the branch, and
either fix the bug yourself or improve the issue and rerun.

## 6. Watch everything

- **GitHub:** filter issues by `label:factory:verify` or
  `label:factory:needs-human`. Every factory PR and comment ends with a footer
  naming the agent and model.
- **Dashboard:** a board with columns, merge confidence and merge rate per
  agent; a Projects board; or a local page with Approve and Reject buttons.
  See [Watch Kiln](README.md#watch-kiln).

## 7. Without the workflow

### The whole factory from your terminal

`factory run` (see the [quick start](#quick-start-the-factory-command); it
runs [scripts/run-local.sh](scripts/run-local.sh)) runs the same pipeline as
the workflow, on your machine: it marks the ticket in progress, runs the
plan, code and docs phases with their own models, reruns your tests on a
clean copy, then opens the PR or hands the ticket back, with the same labels
and comments.

**Where the code lives** is read from your `origin` remote:

| Host | PRs opened with | You need |
|---|---|---|
| GitHub | `gh` | `gh auth login` |
| Azure Repos | the Azure DevOps REST API | `AZURE_DEVOPS_PAT` (Code: read & write) |
| Bitbucket Cloud | the Bitbucket REST API | `BITBUCKET_USER` and `BITBUCKET_TOKEN` (an API token), or `BITBUCKET_ACCESS_TOKEN` |

Branches are pushed with your own git login. For GitHub Enterprise or a
self-hosted server, set `FACTORY_HOST`.

**Where the work comes from:**

| You type | Source | Status reported as |
|---|---|---|
| `12` or `gh:12` | GitHub issue | Labels and comments, as in Actions |
| `PROJ-123` or `jira:PROJ-123` | Jira (Cloud: `JIRA_EMAIL` + `JIRA_API_TOKEN`; Server: `JIRA_API_TOKEN` alone) | `factory:*` labels and comments; the PR title starts with the key, so Jira links it |
| `ado:4567` (or `4567` when tickets live in Azure Boards) | Azure Boards (`AZURE_DEVOPS_PAT`) | `factory:*` tags and comments; on Azure Repos the PR is linked to the work item |
| `spec.md`, `notes.txt`, `spec.docx` | A requirement document | In the terminal or console only |
| `"a sentence"` | A requirement in your words | The same |

The kind of work comes from the ticket: a `factory:refactor` or
`factory:feature` label (Jira label, Azure Boards tag) wins; otherwise a Jira
or Azure Boards **Bug** is a bug fix and any other type (story, task) is a
feature. A document or a sentence is a feature.

**Every kind waits for your approval of the plan** before any code: in the
terminal you type `y`, `a` (then your answers) or `n`; in `factory ui` you
use the buttons on the run's page. Your answers are added to the ticket text
the agent reads, under `## Answers`, and the plan is rewritten. The plan is
never posted on the ticket. `FACTORY_YES=1` approves without asking, for
scripts. (The GitHub Actions workflow runs unattended, so there a feature's
plan is posted on the issue and approved with the `factory:plan-approved`
label instead.)

**Settings** come from the environment, then `.agent-factory.env` (written by
`factory init`; it may only set `FACTORY_*` settings, and is read as plain
`KEY=VALUE` lines, never run), then `~/.agent-factory/credentials` (your
keys). `FACTORY_INSTALL_CMD` installs dependencies in each clean copy.

Each stage runs in its own temporary git worktree, so your checkout and
branches are never touched, and files your tests leave behind never reach the
commit. The worktrees are removed when the run ends.

**It is less isolated than the workflow.** The agent runs on your machine as
you: it gets no `GH_TOKEN`, but it could reach your files and your `gh` login.
Use it on issues you or your team wrote, not on text from strangers.

### Just the skill, in your coding tool

You can also run one skill from your own coding tool:

- **Claude Code:**
  `/plugin install agent-factory --marketplace mayur-gunjal-coditas/software_factory`
- **OpenCode:** copy the folders in `plugins/agent-factory/skills/` to
  `.opencode/skills/` in your repo.
- **Antigravity:** copy them to `.agents/skills/`.

Then ask: *"Use the fix-defect skill to fix issue #12"* (or `refine-code`, or
`add-feature`, which stops after the plan for you to approve). Outside the workflow
the agent pushes the branch and opens the PR itself with `gh`, so it needs
`gh` signed in.

## 8. Good to know

- **Cost:** with a cheap hosted model, a run costs about a cent or two. Free
  models allow about 50 requests a day, and one issue can use dozens; a run
  that hits the limit ends as `factory:needs-human`.
- **Privacy:** some free models log prompts or train on them. For private
  code, check the model's policy or run your own model.
- **Security:** the agent runs with no GitHub write access, on a machine that
  is thrown away. Only its change, as a patch, reaches the job that opens the
  PR, and changes to `.github/` are refused. Still review every diff.
- **Upgrades:** the workflow fetches the factory's skill and scripts from
  `KIT_REF` (default `main`). Pin it to a tag or commit once your team
  depends on it.
- **Private registries:** if the install step fails with a 401, see
  [Private packages](#private-packages).
- **Status:** a hackathon project, not yet proven in many live runs. Start
  with small bugs.

## 9. Test it on the demo fork

Before adding the factory to your own repo, try every mode on the demo fork,
[mayur-gunjal-coditas/ECC](https://github.com/mayur-gunjal-coditas/ECC), a
fork of [ECC](https://github.com/affaan-m/ECC). Its
`.github/workflows/factory.yml` is already the current template. You need
admin rights on the fork; to use your own fork instead, fork ECC and copy
[templates/factory.yml](templates/factory.yml) there unchanged (ECC is
Node.js, which the template assumes).

### Set up the fork (once)

1. **Settings → General:** enable **Issues** (forks have them off).
2. **Actions tab:** enable workflows, then disable ECC's own **CI** workflow
   (Actions → CI → ⋯ → Disable workflow). It runs a large OS matrix the demo
   does not need.
3. **Settings → Actions → General → Workflow permissions:** tick **Allow
   GitHub Actions to create and approve pull requests**.
4. **Settings → Secrets and variables → Actions:**

   | Kind | Name | Value |
   |---|---|---|
   | Secret | `OPENROUTER_API_KEY` | Your OpenRouter key, with a spending limit set |
   | Variable | `FACTORY_MODEL` | `openrouter/deepseek/deepseek-v4.1-flash-1017` |
   | Variable | `FACTORY_TEST_CMD` | `node tests/lib/utils.test.js` |

   ECC's own `npm test` runs every validator and the full suite, which is
   slower than the 20-minute verify job allows. All the demo issues below are
   in `scripts/lib/utils.js`, so its test file is the right independent check.
5. **Issues → Labels:** create `factory:backlog`, `factory:refactor` and
   `factory:feature`. The first run creates the rest.

### Run the five test issues

Open each issue, add its labels (kind label first), and watch the Actions
tab. Run 1 first: it is the simplest check that the setup works. Runs take a
few minutes each.

**1. Bug fix.** Labels: `factory:backlog`.
Title: `stripAnsi leaves charset escape sequences such as ESC ( 0 in its output`

````markdown
`stripAnsi` in `scripts/lib/utils.js` removes `ESC ( B`, but not other
character-set selections such as `ESC ( 0` (DEC line drawing) or `ESC ) 0`.

```bash
node -e "const u=require('./scripts/lib/utils'); console.log(JSON.stringify(u.stripAnsi('\x1b(0lqk\x1b(B box')))"
node -e "const u=require('./scripts/lib/utils'); console.log(JSON.stringify(u.stripAnsi('\x1b)0text')))"
```

Expected: `"lqk box"` and `"text"`.
Actual: `"\u001b(0lqk box"` and `"\u001b)0text"`.
````

**2. Refused work.** Labels: `factory:backlog`.
Title: `Publish to npm with provenance from the release workflow`

```markdown
The release workflow in .github/workflows/release.yml should publish with
npm provenance. Please update the workflow and its permissions.
```

**3. Refactor.** Labels: `factory:refactor`, then `factory:backlog`.
Title: `Remove the duplicated date formatting in utils.js`

```markdown
`getDateString`, `getTimeString` and `getDateTimeString` in
`scripts/lib/utils.js` each repeat the same zero-padding code. Move it into
one private helper. Keep all three exported functions, their names and their
output formats exactly as they are.
```

**4. Feature.** Labels: `factory:feature`, then `factory:backlog`.
Title: `grepFile: optional maxResults limit`

```markdown
`grepFile(filePath, pattern)` in `scripts/lib/utils.js` returns every
matching line. Add an optional third argument `{ maxResults }`.

- `grepFile(file, 'x', { maxResults: 2 })` returns only the first 2 matches,
  with their line numbers.
- Without the third argument, it returns all matches, as today.
- `maxResults: 0` returns `[]`.
```

When the plan comment appears, read it, then add `factory:plan-approved`.

**5. Feature approved too early.** Open any small feature issue, add
`factory:feature`, and add `factory:plan-approved` straight away, without
`factory:backlog`.

### What each run should end with

| Issue | Ends with | Check |
|---|---|---|
| 1 Bug | `factory:verify` and a PR | A new test in `tests/lib/utils.test.js`, a fix to the `stripAnsi` pattern, "Revert check: fails without the fix", a merge-confidence table |
| 2 Refused | `factory:needs-human`, no PR | A comment saying the change is in `.github/` and release config |
| 3 Refactor | `factory:verify` and a PR | `tests/lib/utils.test.js` is **not** in the diff; the three functions keep their names; "Existing tests changed: none" |
| 4 Feature, run 1 | `factory:plan-review`, no PR | A comment starting "Plan for review" with acceptance tests for all three cases |
| 4 Feature, run 2 | `factory:verify` and a PR | The PR builds the plan and nothing more; "Differences" says none, or explains each |
| 5 Too early | `factory:needs-human` | "There is no factory plan on this issue to build" |

Each run's summary is in the Actions tab under *agent-factory*; the `fix` job
log shows each phase and the model it used. To watch on a board instead, open
`https://mayur-gunjal-coditas.github.io/software_factory/?repo=mayur-gunjal-coditas/ECC`.

### Optional checks

- **Rerun:** on issue 2, add `factory:backlog` again. `factory:needs-human`
  is removed, and the run ends the same way.
- **Edited plan:** on a new feature issue, edit the plan comment before
  approving (for example, drop one acceptance test). The PR should follow the
  edited plan.
- **Another agent:** set the variable `FACTORY_AGENT` to `claude`, `codex` or
  `antigravity`, add its secret (see [section 1](#1-set-up-your-repo-once-about-10-minutes)),
  and rerun issue 1.

### Or test from your terminal with run-local.sh

The same five issues can be run from your machine with
[run-local.sh](#the-whole-factory-from-your-terminal) instead of Actions. You
need `git`, `gh` signed in (`gh auth login`), Node, and the agent's CLI; on
Windows, use Git Bash.

1. **Turn off the fork's workflow while you test locally:** Actions →
   *agent-factory* → ⋯ → **Disable workflow**. Otherwise the labels you add
   also start runs in Actions, and both would work on the same issue. Turn it
   back on when you are done.
2. **Get the fork, the kit, and the agent:**

   ```bash
   git clone https://github.com/mayur-gunjal-coditas/ECC ecc-fork
   git clone https://github.com/mayur-gunjal-coditas/software_factory factory-kit
   npm install -g opencode-ai@1.19.6
   cd ecc-fork
   ```

3. **Set the same configuration as the fork's Actions variables**, as
   environment variables in that terminal:

   ```bash
   export FACTORY_AGENT=opencode
   export FACTORY_MODEL=openrouter/deepseek/deepseek-v4.1-flash-1017
   export FACTORY_TEST_CMD="node tests/lib/utils.test.js"
   export OPENROUTER_API_KEY=...   # your key; never commit it or paste it in an issue
   ```

   ECC has a `package-lock.json`, so the script installs dependencies with
   `npm ci --ignore-scripts` in each clean copy; no extra setting is needed.
4. **Open the issues from [Run the five test issues](#run-the-five-test-issues)**,
   with their kind labels only. `run-local.sh` does not need
   `factory:backlog`; it reads the kind from the labels.
5. **Run each one** by its issue number:

   ```bash
   bash ../factory-kit/scripts/run-local.sh <N>
   ```

   For the feature (issue 4), run it once to get the plan, read the plan
   comment, then approve it and run again:

   ```bash
   gh issue edit <N> --add-label factory:plan-approved
   bash ../factory-kit/scripts/run-local.sh <N>
   ```

   For issue 5, add `factory:feature` and `factory:plan-approved`, then run
   the script once.

The issues should end exactly as in
[What each run should end with](#what-each-run-should-end-with), with three
differences:

- The terminal shows each phase, its model, and the last lines of the
  independent test run.
- Comments have no "Run log" link, and the plan comment and PR are posted
  from your own GitHub account rather than the Actions bot.
- After every run, your `ecc-fork` checkout is unchanged: `git status` is
  clean, you are still on `main`, and `git worktree list` shows one entry.

A plan posted by `run-local.sh` comes from your account, so only
`run-local.sh` will build it; the Actions workflow accepts only plans posted
by its own bot. To move a feature to Actions, label it `factory:backlog` to get
a new plan there.

If the script stops with "a local branch factory/issue-N exists", an earlier
run was interrupted: delete it with `git branch -D factory/issue-<N>`.

### Clean up

Close or merge the PRs, delete the `factory/issue-<N>` branches, and close the
issues. Before rerunning an issue that already has a PR, close that PR and
delete its branch, or the push fails.

If a run fails at once, the `claim` job log says why: a missing
`FACTORY_MODEL` or a misspelt `FACTORY_AGENT`. A missing or wrong API key
shows in the `fix` job log, at the agent step.
