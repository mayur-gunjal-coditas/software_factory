# agent-factory

A software factory you install as a plugin into your own project. It turns a
labelled GitHub issue into a verified pull request, using the coding agent you
already have, and leaves the merge to a human.

## Status

Hackathon project, early stage. The Claude Code plugin and the GitHub Actions
template are written and validated, but have not had a live run yet.

## How it works (planned)

1. **Intake:** you label a GitHub issue `factory:backlog`.
2. **Implement:** the agent reproduces the bug as a failing test, fixes it until
   the test passes, and opens a pull request.
3. **Verify:** the agent runs build, type, lint and test checks, fixes failures,
   and posts a merge-confidence review.
4. **Human gate:** a person reviews and merges. The factory never merges.

GitHub Issues and pull requests are the board. There is no server to run.
Labels show where each issue is: `factory:backlog`, `factory:in-progress`,
`factory:verify` (PR open, waiting for a human), and `factory:needs-human`
(the factory stopped and commented why).

## Set up in your repo

1. Copy [templates/factory.yml](templates/factory.yml) to
   `.github/workflows/factory.yml`, and change its setup and install steps to
   match your stack.
2. Add the repository secret `ANTHROPIC_API_KEY`.
3. Install the Claude GitHub App on the repo. In Claude Code, run
   `/install-github-app`.
4. Protect your default branch so that only reviewed PRs can be merged.
5. Make sure your `CLAUDE.md` or `AGENTS.md` lists your test and lint commands.
   The factory reads them.

Then label an issue `factory:backlog`.

**Security:** the factory reads issue text, which anyone who can open an issue
can write. It is told to treat that text as untrusted. Only people who can add
labels can start a run.

## Use it from Claude Code directly

```text
/plugin install agent-factory --marketplace mayur-gunjal-coditas/software_factory
```

Then ask Claude to use the `fix-defect` skill on an issue number.

## What's inside

| Path | What it is |
|---|---|
| [plugins/agent-factory/skills/fix-defect](plugins/agent-factory/skills/fix-defect/SKILL.md) | The procedure: reproduce, fix, verify, review, open the PR |
| [plugins/agent-factory/agents/merge-reviewer.md](plugins/agent-factory/agents/merge-reviewer.md) | The reviewer that scores merge confidence |
| [templates/factory.yml](templates/factory.yml) | The GitHub Actions workflow |
| [.claude-plugin/marketplace.json](.claude-plugin/marketplace.json) | Makes this repo installable as a plugin marketplace |

## Supported tools (planned)

| Tool | Support |
|---|---|
| Claude Code | Primary |
| Codex | Planned. Hooks need a one-time trust approval in Codex. |
| OpenCode with open-source models (Ollama, LM Studio, OpenRouter) | Beta. Quality depends on the model's tool calling. |

## Credits

Built on patterns and code from [ECC](https://github.com/affaan-m/ECC)
(MIT licence). See [NOTICE](NOTICE).
