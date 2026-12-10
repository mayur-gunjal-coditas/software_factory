# agent-factory

A software factory you add to your own repo. Label a GitHub issue, and a
coding agent turns it into a tested, reviewed pull request. A human always
merges. It works with Claude Code, OpenAI Codex, or OpenCode with any model,
including open-source ones.

## Status

Hackathon project. Everything below is written and checked locally, but has
not had a live GitHub Actions run yet.

| Tool | Status |
|---|---|
| Claude Code | Ready for the first live run |
| OpenAI Codex | Beta: written to the documented `openai/codex-action` inputs, not yet run |
| OpenCode (open-source and other models) | Beta: not yet run. Quality depends on the model's tool calling |

## How it works

1. **Intake:** you add the label `factory:backlog` to an issue. Only people
   who can label issues can start a run.
2. **Claim:** the workflow moves the issue to `factory:in-progress` and saves
   its text to `.factory/issue.md`.
3. **Fix:** the agent follows the [fix-defect skill](plugins/agent-factory/skills/fix-defect/SKILL.md).
   It reproduces the bug as a failing test, fixes it, runs the repo's own
   checks, and reviews its diff with the [merge-reviewer](plugins/agent-factory/agents/merge-reviewer.md).
   If the task is too big, too vague, or security-sensitive, it stops and
   explains why.
4. **Hand-off:** the agent never touches GitHub. It leaves its changes in the
   working tree and writes a PR title and description.
   [scripts/finish.sh](scripts/finish.sh) then commits, pushes
   `factory/issue-<N>`, opens the PR, and moves the issue to `factory:verify`.
   If there is no usable result, or the change touches `.github/`, it moves
   the issue to `factory:needs-human` and comments why.
5. **Human gate:** a person reviews and merges. The factory never merges.

Because GitHub work happens only in the scripts, all three tools behave the
same way, and the agent needs no GitHub token.

## Set up in your repo

1. Copy one template to `.github/workflows/factory.yml`, and change its
   setup and install steps to match your stack:

   | Tool | Template | Needs |
   |---|---|---|
   | Claude Code | [templates/factory.yml](templates/factory.yml) | Secret `ANTHROPIC_API_KEY`, and the Claude GitHub App (run `/install-github-app` in Claude Code) |
   | OpenAI Codex | [templates/factory-codex.yml](templates/factory-codex.yml) | Secret `OPENAI_API_KEY` |
   | OpenCode | [templates/factory-opencode.yml](templates/factory-opencode.yml) | Variable `FACTORY_MODEL` (for example an OpenRouter model, in `provider/model` form) and the matching key, `OPENROUTER_API_KEY` by default |

2. Protect your default branch so only reviewed PRs can be merged.
3. Make sure your `CLAUDE.md` or `AGENTS.md` lists your test and lint
   commands. The agent reads them.

Then label an issue `factory:backlog`.

The templates fetch this repo's `main` branch for the skill and scripts. Pin
`ref:` to a tag or commit SHA once you rely on it, so an update here cannot
change your pipeline without you knowing.

**Security:** the agent reads issue text, which anyone who can open an issue
can write. The skill treats it as untrusted, the agent has no GitHub access,
and `finish.sh` refuses changes under `.github/`.

## Use it in your coding tool directly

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

Then ask the agent to use the `fix-defect` skill on an issue number. Outside
the workflow, the skill pushes and opens the PR itself with `gh`.

## Demo

[demo/ecc](demo/ecc/README.md) runs the factory on a fork of
[ECC](https://github.com/affaan-m/ECC): one real bug it fixes, and one change
it should refuse.

## What's inside

| Path | What it is |
|---|---|
| [plugins/agent-factory/skills/fix-defect](plugins/agent-factory/skills/fix-defect/SKILL.md) | The procedure the agent follows |
| [plugins/agent-factory/agents/merge-reviewer.md](plugins/agent-factory/agents/merge-reviewer.md) | The reviewer that scores merge confidence |
| [scripts/claim.sh](scripts/claim.sh), [scripts/finish.sh](scripts/finish.sh) | The workflow's GitHub steps, shared by every template |
| [templates/](templates) | The GitHub Actions workflows, one per tool |
| [.claude-plugin/](.claude-plugin/marketplace.json) | Claude Code plugin marketplace |
| [.codex-plugin/](.codex-plugin/plugin.json), [.agents/plugins/](.agents/plugins/marketplace.json) | Codex plugin and marketplace |
| [tests/finish.test.sh](tests/finish.test.sh) | Tests for `finish.sh`, run with `bash tests/finish.test.sh` |

## Credits

Built on patterns and code from [ECC](https://github.com/affaan-m/ECC)
(MIT licence). See [NOTICE](NOTICE).
