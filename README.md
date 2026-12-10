# agent-factory

A software factory you install as a plugin into your own project. It turns a
labelled GitHub issue into a verified pull request, using the coding agent you
already have, and leaves the merge to a human.

## Status

Hackathon project, early stage. Nothing is runnable yet.

## How it works (planned)

1. **Intake:** you label a GitHub issue `factory:backlog`.
2. **Implement:** the agent reproduces the bug as a failing test, fixes it until
   the test passes, and opens a pull request.
3. **Verify:** the agent runs build, type, lint and test checks, fixes failures,
   and posts a merge-confidence review.
4. **Human gate:** a person reviews and merges. The factory never merges.

GitHub Issues and pull requests are the board. There is no server to run.

## Supported tools (planned)

| Tool | Support |
|---|---|
| Claude Code | Primary |
| Codex | Planned. Hooks need a one-time trust approval in Codex. |
| OpenCode with open-source models (Ollama, LM Studio, OpenRouter) | Beta. Quality depends on the model's tool calling. |

## Credits

Built on patterns and code from [ECC](https://github.com/affaan-m/ECC)
(MIT licence). See [NOTICE](NOTICE).
