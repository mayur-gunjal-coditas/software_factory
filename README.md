# Kiln

An AI software factory you add to your own repo. Like clay in a kiln, raw
tickets go in and come out finished: label a GitHub issue, and a coding agent
turns it into a tested, reviewed pull request. A human always merges. It works
with Claude Code, OpenAI Codex, or OpenCode with any model, including
open-source ones. The command line tool is called `factory`.

It also takes work from **Jira**, **Azure Boards**, a requirement document or
a plain sentence, and opens the pull request on **GitHub**, **Azure Repos** or
**Bitbucket**, whichever your `origin` remote points at:

The easiest way: run `factory ui` inside your repo. The Kiln console opens
in your browser: set up each project once, type a ticket or a request, click
**Run**, and watch it move through Planner, Builder, Reviewers (code,
security, UX), Tests and Pull request. Approve tickets and plans, answer the
agent's questions, and see review findings and cost per agent, all with
buttons. Every run is kept. The same from the terminal:

```bash
factory init                                  # answer a few questions, once
factory run PROJ-123                          # a Jira ticket
factory run ado:4521                          # an Azure Boards work item
factory run 42                                # a GitHub issue
factory run docs/spec.md                      # a requirement doc (.md, .txt or Word .docx)
factory run "add rate limiting to resend"     # a sentence: same as a doc
```

Every run writes a plan first (with test cases, edge cases and open
questions) and waits: approve it, answer the questions to get a revised plan,
or reject it. Only then does it build, review, test and open the PR.
Building screens? Point Kiln at your design system's folder (Settings,
**UI kit folder**): agents then build UI from its docs, and its lint rules
are checked on every run. See the guide, "UI work with your design system".

Already have a plan? `factory run --plan plan.md 42` (or choose the file in
`factory ui`) skips the planner and builds from your plan.

See [GUIDE.md](GUIDE.md#quick-start-the-factory-command). The `factory` CLI
runs on your machine; the scheduled Actions workflow below is GitHub only for
now (Azure Pipelines and Bitbucket Pipelines templates are planned).

## Status

Hackathon project. Everything below is written and checked locally, but has
not had a live GitHub Actions run yet.

| Agent (`FACTORY_AGENT`) | Status |
|---|---|
| `opencode`: open-source models (default) | Main focus. Flags checked against OpenCode 1.19.6 source; not yet run live |
| `claude`: Claude Code | Runs the `claude` CLI headless (v2.1.341). The exact command was run end to end on a test repo: skill, merge-reviewer subagent and hand-off files all worked. Not yet run in Actions |
| `codex`: OpenAI Codex | Beta: written to the documented `openai/codex-action` inputs; not yet run |
| `antigravity`: Google Antigravity | Beta: written to the documented `agy -p` headless mode; not yet run. Its installer is not version-pinned |

## How it works

```mermaid
flowchart LR
  subgraph You
    A["File an issue<br/>label factory:backlog"]
    G["Review the PR<br/>board or GitHub"]
    H["Approve and merge<br/>pinned commit, Done"]
  end
  subgraph Workflow["Workflow: factory.yml (write token only in Claim and Hand off)"]
    B["Check config"]
    C["Claim<br/>claim.sh, in-progress"]
    V["Verify, fresh machine<br/>apply patch, rerun tests"]
    F["Hand off, fresh machine<br/>finish.sh: push, open PR"]
    N["Needs human<br/>comment says why"]
  end
  subgraph Agent["Agent: no GitHub token, one run per phase"]
    D["Plan · big model<br/>too big or risky: stop"]
    E["Code · coding model<br/>test, fix, verify, review"]
    M["Docs · small model<br/>PR title and body"]
  end
  A -- label event --> B --> C -- "issue.md (text only)" --> D -- plan.md --> E -- "diff, evidence.md" --> M
  M -- "patch + PR text (data only)" --> V -- tests pass --> F -- "PR, factory:verify" --> G -- approve --> H
  V -- tests fail --> N
  F -- "stop, no diff, .github change" --> N
  G -. reject .-> N
  classDef human stroke:#d01e12,color:#d01e12
  class N human
```

Labels move `factory:backlog` → `factory:in-progress` → `factory:verify`
(or `factory:needs-human`) → closed.

The diagram shows a bug fix. A second label picks other kinds of work:

| Label with `factory:backlog` | Skill | How it is proven |
|---|---|---|
| none | [fix-defect](plugins/agent-factory/skills/fix-defect/SKILL.md) | A regression test that fails without the fix |
| `factory:refactor` | [refine-code](plugins/agent-factory/skills/refine-code/SKILL.md) | The existing tests pass before and after; `finish.sh` refuses changes to existing test files |
| `factory:feature` | [add-feature](plugins/agent-factory/skills/add-feature/SKILL.md) | Two runs: the plan is posted for a human (`factory:plan-review`), who approves it with `factory:plan-approved`; the build then writes the plan's acceptance tests first |

The feature build reads the plan only from the workflow bot's own comment, so
other people's comments cannot replace it. See [GUIDE.md](GUIDE.md#2-write-issues-the-factory-can-handle).

1. **Intake:** you add the label `factory:backlog` to an issue. Only people
   who can label issues can start a run.
2. **Claim:** the workflow moves the issue to `factory:in-progress`. The agent
   job then saves the issue text to `.factory/issue.md`.
3. **Fix:** the agent follows the [fix-defect skill](plugins/agent-factory/skills/fix-defect/SKILL.md).
   It names the root cause before changing code, reproduces the bug as a
   failing test, fixes it, and proves the test catches the bug by stashing the
   fix and watching the test fail. It runs the repo's own checks and reviews
   its diff with the [merge-reviewer](plugins/agent-factory/agents/merge-reviewer.md).
   After 3 failed fix attempts it stops. Judgment calls made without a human
   are listed as rulings in the PR.
   If the task is too big, too vague, or would change CI or deploy config, it stops and
   explains why. This runs as three separate agent runs, **plan**, **code**
   and **docs**, each of which can use its own model (see
   [Different models per phase](#different-models-per-phase)).
4. **Hand-off:** the agent never touches GitHub. It leaves its changes in the
   working tree and writes a PR title and description. The workflow then
   reruns the tests itself (`FACTORY_TEST_CMD`) instead of trusting the
   agent's report; if they fail, no PR is opened.
   [scripts/finish.sh](scripts/finish.sh) then commits, pushes
   `factory/issue-<N>`, opens the PR, and moves the issue to `factory:verify`.
   If there is no usable result, or the change touches `.github/`, it moves
   the issue to `factory:needs-human` and comments why.
5. **Human gate:** a person reviews and merges. Kiln never merges.

Because GitHub work happens only in the scripts, every agent behaves the same
way, and none of them gets a GitHub token.

## Set up in your repo

For a step-by-step guide for developers (setup, writing issues, reviewing
factory PRs, handling hand-backs), see [GUIDE.md](GUIDE.md).

1. Copy [templates/factory.yml](templates/factory.yml) to
   `.github/workflows/factory.yml`. It is one workflow for every agent. Change
   its `setup-node` and `npm ci` steps to match your stack **in both the `fix`
   and `verify` jobs**: `verify` rebuilds your project on a clean machine
   rather than trusting the agent's. For Python, for example:

   ```yaml
   - uses: actions/setup-python@v5
     with: { python-version: '3.12' }
   - run: pip install -r requirements.txt
   ```

2. Choose the agent with repository variables (Settings → Secrets and
   variables → Actions → **Variables**), and add its secret:

   | `FACTORY_AGENT` | `FACTORY_MODEL` | Secret |
   |---|---|---|
   | `opencode` (default) | Required, `provider/model`, e.g. `openrouter/deepseek/deepseek-v4.1-flash-1017` | `OPENROUTER_API_KEY` (or your provider's key) |
   | `claude` | Optional, e.g. `claude-sonnet-5-5` | `ANTHROPIC_API_KEY`, or `CLAUDE_CODE_OAUTH_TOKEN` from `claude setup-token` (uses your Claude subscription) |
   | `codex` | Optional, an OpenAI model id | `OPENAI_API_KEY` |
   | `antigravity` | Optional, a slug from `agy models` | `GEMINI_API_KEY` |

   Optional: `FACTORY_RUNNER` sets the runner label (default
   `ubuntu-latest`), for example `self-hosted` for your own GPU machine.
   `FACTORY_TEST_CMD` is the test command the workflow reruns itself after the
   agent (default `npm test`).
3. Let the workflow open PRs: Settings → Actions → General → Workflow
   permissions → tick **Allow GitHub Actions to create and approve pull
   requests**. Without it the `publish` job fails. In an organization, an
   owner may have to allow this first in the organization's settings.
4. Protect your default branch so only reviewed PRs can be merged.
5. Make sure your `CLAUDE.md` or `AGENTS.md` lists your test and lint
   commands. The agent reads them.

Then label an issue `factory:backlog`. The workflow creates the other
`factory:*` labels itself. To switch agents later, change the variables; the
workflow file stays the same.

Two things to know:

- GitHub does not start other workflows for a PR opened with the built-in
  `GITHUB_TOKEN`, so your usual CI does not run on factory PRs by itself. The
  `verify` job has already rerun `FACTORY_TEST_CMD` on a fresh machine; to run
  your full CI too, close and reopen the PR, or push to its branch.
- The workflow fetches the skill and scripts from this repository without a
  token, so it must stay public. If you fork it to make changes, keep your fork
  public and point the four `repository: mayur-gunjal-coditas/software_factory`
  lines in the workflow at it.

### Different models per phase

Each issue is handled in three agent runs that hand work to each other through
files in `.factory/`. Give each its own model with these optional variables,
in the same format as `FACTORY_MODEL`. Any you leave unset uses
`FACTORY_MODEL`. This works the same for every agent.

| Variable | Phase | Does | Pick |
|---|---|---|---|
| `FACTORY_MODEL_BIG` | plan | Reads the issue, decides if it is small and clear enough, writes `plan.md` | A strong reasoning model |
| `FACTORY_MODEL_CODE` | code | Failing test, fix, checks, merge-reviewer review | A good coding model |
| `FACTORY_MODEL_SMALL` | docs | PR title and description from the plan, diff and evidence; changes no code | A small, cheap model |

Examples:

| Agent | `FACTORY_MODEL_BIG` | `FACTORY_MODEL_CODE` | `FACTORY_MODEL_SMALL` |
|---|---|---|---|
| `opencode` | `openrouter/z-ai/glm-5.4` | `openrouter/deepseek/deepseek-v4.1-flash-1017` | `openrouter/qwen/qwen4-35b-a3b` |
| `claude` | `opus` | `sonnet` | `haiku` |

If the plan phase stops the issue, the code and docs phases do not run, so the
expensive coding work never starts on an issue a human must handle. The PR
footer, and the dashboard badge, name all three models when they differ.
Three runs send more requests than one: mind the daily limit of free models.

The template fetches this repo's `main` branch for the skill and scripts. Pin
`KIT_REF` at the top of the workflow to a tag or commit SHA once you rely on
it, so an update here cannot change your pipeline without you knowing.

**Security:** the agent reads issue text, which anyone who can open an issue
can write, and it runs with auto-approval, so assume a misled agent can do
anything on its machine (hosted runners even allow `sudo`). The workflow is
built for that. Each of its four jobs runs on a fresh machine:

| Job | Token | Does |
|---|---|---|
| `claim` | issues: write | Checks the config, labels the issue in-progress |
| `fix` | **read-only** | Runs the agent, then [package.sh](scripts/package.sh) turns its result into plain data: a patch and the hand-off text |
| `verify` | read-only | [apply.sh](scripts/apply.sh) applies the patch to a clean checkout; reruns your tests |
| `publish` | write | Applies the patch to a clean checkout, then `finish.sh` opens the PR or hands the issue to a human |

Nothing from the agent's machine is ever run with a write token: the publish
job uses its own fresh copy of the kit and treats the patch as data. `git
apply` refuses paths outside the repo, inside `.git/`, or through symlinks,
and `finish.sh` refuses changes under `.github/`. The skill also treats issue
text as untrusted.

## Open-source models

Kiln runs open-weight models through [OpenCode](https://opencode.ai),
its default agent (`FACTORY_AGENT` unset or `opencode`). There are three ways
to host the model. A fourth option runs open models inside the Claude Code
harness instead.

### 1. Hosted open-weight model (recommended for GitHub Actions)

A provider such as [OpenRouter](https://openrouter.ai) serves the model; the
standard GitHub runner only runs OpenCode. Nothing to host.

1. Add the repository secret `OPENROUTER_API_KEY`. Set a spending limit on the
   key: it is the one secret the agent can see.
2. Add the repository variable `FACTORY_MODEL` (Settings → Secrets and
   variables → Actions → Variables), in `openrouter/<model id>` form.

Open-weight models on OpenRouter with tool calling, as listed on 2026-12-10
(price per million input / output tokens). Prices and the list change; check
before you choose. Coding quality is not measured here: try two or three on
the same issue and compare the PRs.

| `FACTORY_MODEL` | Price | Note |
|---|---|---|
| `openrouter/deepseek/deepseek-v4.1-flash-1017` | $0.04 / $0.25 | Very cheap; a good first try |
| `openrouter/qwen/qwen4-35b-a3b` | $0.02 / $0.14 | Small and cheapest; may struggle on harder fixes |
| `openrouter/minimax/minimax-m3.1-flash` | $0.15 / $0.60 | Mid-price |
| `openrouter/z-ai/glm-5.4` | $1.40 / $4.40 | Large; try when cheaper models fail |
| `openrouter/moonshotai/kimi-k3.1-pro` | $0.25 / $8.10 | Large; output-heavy runs get expensive |

### Free models

Free models work with the same template: only `FACTORY_MODEL` changes. Every
hosted option still needs an API key, which is how the provider identifies
you; a free key needs no payment details.

| Option | Key | Limits | Use with Kiln |
|---|---|---|---|
| OpenRouter `:free` models | Free OpenRouter account key, as `OPENROUTER_API_KEY` | 20 requests a minute; 50 a day, or 1,000 a day once you have bought $10 of credits at any time | Works as is |
| OpenCode Zen free models, e.g. `opencode/deepseek-v4.1-flash-free` | OpenCode account, signed in with `/connect` | Mostly not published; offered for a limited time | Unverified in CI: the sign-in is interactive |
| Your own model, see [option 2](#2-your-own-gpu-server) | None | Your hardware | Works, with a self-hosted runner |

GitHub Models, which once gave free access with the built-in GitHub token, was
retired on 30 July 2026.

Free open-weight models on OpenRouter with tool calling, as listed on
2026-12-10:

| `FACTORY_MODEL` |
|---|
| `openrouter/nvidia/nemotron-3-ultra-550b-a55b:free` |
| `openrouter/nvidia/nemotron-3.5-super-vl:free` |
| `openrouter/google/gemma-4-31b-it:free` |
| `openrouter/google/gemma-4-26b-a4b-it:free` |

**Mind the daily limit.** An agent sends one request per step (reading files,
running tests, editing, reviewing), so one issue can take dozens of requests.
At 50 a day, a run may stop partway; the issue then moves to
`factory:needs-human`. Buying $10 of OpenRouter credits once raises free
models to 1,000 requests a day, or a cheap paid model such as
`deepseek-v4.1-flash` costs about a cent or two per run with no daily cap.

**Mind the data policy.** Some free models log prompts or may use them for
training; for example, NVIDIA's free Nemotron models are offered as a trial
and may use your data. Fine for public code. For private code, check the
model's policy, or run your own model.

### 2. Your own GPU server

Run the model with vLLM, Ollama or LM Studio on your own machine, and register
that machine as a [self-hosted GitHub Actions runner](https://docs.github.com/actions/hosting-your-own-runners).
Then set the repository variable `FACTORY_RUNNER` to `self-hosted` (or your
runner's label).

OpenCode finds local servers by itself: Ollama at `127.0.0.1:11434`, LM Studio
at `127.0.0.1:1234/v1`, vLLM at `127.0.0.1:8000/v1`. Set `FACTORY_MODEL` to
the model as OpenCode lists it (run `opencode` and type `/models`), and remove
the `OPENROUTER_API_KEY` line. Code never leaves your network.

Standard GitHub runners have no GPU, so running a capable model on them is
too slow for this.

### 3. On your laptop, without Actions

Copy `plugins/agent-factory/skills/fix-defect` into your repo's
`.opencode/skills/`, start Ollama (or any provider), then:

```bash
opencode run --model <provider/model> "Use the fix-defect skill to fix issue #12"
```

Outside the workflow the skill opens the PR itself with `gh`.

### 4. Open models in the Claude Code harness

Claude Code can talk to any Anthropic-compatible API, so you can keep
Claude Code as the agent and swap the model. Set `FACTORY_AGENT=claude`, then:

| Provider | Variable `FACTORY_ANTHROPIC_BASE_URL` | Secret `FACTORY_ANTHROPIC_AUTH_TOKEN` | `FACTORY_MODEL` |
|---|---|---|---|
| [OpenRouter](https://openrouter.ai/docs/guides/coding-agents/claude-code-integration) | `https://openrouter.ai/api` | your OpenRouter key | an OpenRouter model id |
| [DeepSeek](https://api-docs.deepseek.com/guides/anthropic_api) | `https://api.deepseek.com/anthropic` | your DeepSeek key | e.g. `deepseek-v4-flash` |

Don't add `/v1` to the address: Claude Code adds `/v1/messages` itself.
Claude Code is tuned for Claude models, so other models may stop more often.

### What to expect

The skill is the same for every model. What changes is how reliably the model
calls tools, follows a long procedure, and writes a test that fails for the
right reason. Smaller models are more likely to stop with
`factory:needs-human`. That is the safe failure: `finish.sh` never opens a
PR without a code change and a description, and never one touching `.github/`.

## Watch Kiln

There are four views. Use whichever you like; all but the first are optional.

**1. GitHub itself (no setup).** Filter issues by `label:factory:needs-human`
or `label:factory:verify`. Each run is in the Actions tab under *Agent factory*.
Every factory PR and comment ends with a footer naming the agent and model.

**2. A GitHub Projects board.** Kiln moves each issue's card as it
works.

1. Create a Project (Board layout). Give its *Status* field these options:
   `Backlog`, `In progress`, `Verify`, `Needs human`, `Done`.
2. In the Project's *Workflows*, turn on *Item closed* → `Done`.
3. Create a classic personal access token with the `project` scope. Add it as
   the secret `FACTORY_PROJECT_TOKEN`. The built-in `GITHUB_TOKEN` cannot edit
   Projects.
4. Set the variable `FACTORY_PROJECT` to the Project's number (from its URL).
   If the Project belongs to another user or org, also set
   `FACTORY_PROJECT_OWNER`.

If the board can't be updated, the run logs a warning and carries on.

**3. The dashboard page.** [docs/index.html](docs/index.html) is a static
page that reads the public GitHub API and shows the five columns, each PR's
merge confidence and run result, and a merge rate per agent. Turn on GitHub
Pages for this repo (Settings → Pages → `main`, folder `/docs`), then open:

```text
https://mayur-gunjal-coditas.github.io/software_factory/?repo=<owner>/<repo>
```

It works without a token, but GitHub allows 60 calls an hour. Each load makes
3 calls. A read-only fine-grained token raises the limit and turns on refresh
every minute. The page keeps the token in that browser tab only and sends it
nowhere but `api.github.com`.

**4. On your own machine.** `node local/server.js` runs the same dashboard
with your token kept on a local server, and adds **Approve & merge** and
**Reject** buttons to each factory PR. It needs only Node. See
[local/](local/README.md).

## Use it in your coding tool directly

To run the whole pipeline (claim, phases, independent test run, PR) from your
terminal instead of Actions, use `factory run <ticket>` from inside your
repo; see [GUIDE.md](GUIDE.md#the-whole-factory-from-your-terminal).
It runs the agent on your own machine, so use it only on issues you trust. Or
install just the skills:

**Claude Code:**

```text
/plugin install agent-factory --marketplace mayur-gunjal-coditas/software_factory
```

**Codex** (not yet tested):

```bash
codex plugin marketplace add mayur-gunjal-coditas/software_factory
codex plugin add agent-factory@agent-factory
```

**OpenCode:** copy `plugins/agent-factory/skills/fix-defect` into your
repo's `.opencode/skills/`.

**Antigravity:** copy `plugins/agent-factory/skills/fix-defect` into your
repo's `.agents/skills/`.

Then ask the agent to use the `fix-defect` skill on an issue number. Outside
the workflow, the skill pushes and opens the PR itself with `gh`.

## Demo

[demo/ecc](demo/ecc/README.md) runs Kiln on a fork of
[ECC](https://github.com/affaan-m/ECC) with one issue per mode: a real bug it
fixes, a change it should refuse, a refactor, and a small feature built from
an approved plan.

## What's inside

| Path | What it is |
|---|---|
| [bin/factory](bin/factory) | The `factory` command: `ui`, `init`, `run`, `approve`, `update` |
| [local/studio.js](local/studio.js), [local/studio.html](local/studio.html) | `factory ui`: the Kiln console (projects, runs with live stages, approvals, answers, review findings, cost); tested by [tests/studio.test.js](tests/studio.test.js) |
| [plugins/agent-factory/skills/review/](plugins/agent-factory/skills/review/SKILL.md), [agents/security-reviewer.md](plugins/agent-factory/agents/security-reviewer.md), [agents/ux-reviewer.md](plugins/agent-factory/agents/ux-reviewer.md) | The independent review phase: code, security and UX reviewers; blocking findings go back to the builder |
| [scripts/lib/usage.js](scripts/lib/usage.js) | Tokens and cost per agent, from Claude Code's JSON output |
| [scripts/lib/docx.js](scripts/lib/docx.js) | Reads the text of a Word (.docx) requirement, with no dependencies |
| [scripts/init.sh](scripts/init.sh) | `factory init`: asks the questions, writes `.agent-factory.env` and `~/.agent-factory/credentials` |
| [scripts/lib/tracker.js](scripts/lib/tracker.js) | Jira and Azure Boards: read a ticket, its approved plan, set status labels, comment, create tickets |
| [scripts/lib/host.js](scripts/lib/host.js) | Reads the `origin` remote and opens the PR on Azure Repos or Bitbucket |
| [plugins/agent-factory/skills/](plugins/agent-factory/skills/) | The procedures the agent follows: `fix-defect`, `refine-code`, `add-feature`, `review` |
| [plugins/agent-factory/agents/merge-reviewer.md](plugins/agent-factory/agents/merge-reviewer.md) | The reviewer that scores merge confidence |
| [scripts/claim.sh](scripts/claim.sh), [scripts/finish.sh](scripts/finish.sh) | The workflow's GitHub steps, shared by every template |
| [scripts/run-local.sh](scripts/run-local.sh) | The whole pipeline from your terminal, in throwaway worktrees; see [GUIDE.md](GUIDE.md#7-without-the-workflow) |
| [scripts/package.sh](scripts/package.sh), [scripts/apply.sh](scripts/apply.sh) | Carry the agent's result to a fresh machine as data: a patch and the hand-off text |
| [templates/factory.yml](templates/factory.yml) | The GitHub Actions workflow, for every agent |
| [.claude-plugin/](.claude-plugin/marketplace.json) | Claude Code plugin marketplace |
| [.codex-plugin/](.codex-plugin/plugin.json), [.agents/plugins/](.agents/plugins/marketplace.json) | Codex plugin and marketplace |
| [scripts/project-sync.sh](scripts/project-sync.sh) | Optional: moves the issue's card on a GitHub Projects board |
| [docs/](docs/index.html) | The dashboard page, for GitHub Pages |
| [local/](local/README.md) | The dashboard on your own machine, with approve and reject |
| [tests/finish.test.sh](tests/finish.test.sh) | Tests for `finish.sh`, run with `bash tests/finish.test.sh` |
| [tests/apply.test.sh](tests/apply.test.sh) | Tests for `package.sh` and `apply.sh`, including refused malicious patches |
| [tests/board.test.js](tests/board.test.js) | Tests for the dashboard's logic, run with `node tests/board.test.js` |
| [tests/adapters.test.js](tests/adapters.test.js) | Tests for `tracker.js` and `host.js` against a local fake server |
| [tests/run-local.test.sh](tests/run-local.test.sh) | Tests for `factory run` and `factory init` with stub tools |

## Credits

Built on patterns and code from [ECC](https://github.com/affaan-m/ECC)
(MIT licence). See [NOTICE](NOTICE).
