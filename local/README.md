# Run the factory board on your own machine

One Node script, no dependencies. It shows the factory board, refreshed every
minute, and lets you **approve** or **reject** each pull request the factory
opens. Your GitHub token stays on your machine, in the server process.

Needs: Node 18+.

## Start it

From this repo:

```bash
GITHUB_TOKEN=<token> node local/server.js
```

PowerShell:

```powershell
$env:GITHUB_TOKEN = '<token>'; node local/server.js
```

Open <http://localhost:8080/?repo=owner/name>. Change the port with `PORT=9000`.

## The token

Create a fine-grained token limited to the factory repo:

| To | Permissions |
|---|---|
| Only watch the board | Read: *Issues*, *Pull requests*, *Actions* |
| Also approve and reject | Add write: *Contents*, *Pull requests*, *Issues* |

With a read-only token, or none at all, the page is read-only. Without a
token, GitHub allows 60 reads an hour, and each refresh uses 3.

## Approve and reject

Cards in **Verify** with an open PR get two buttons:

- **Approve & merge** squash-merges the PR, but only the commit you were
  shown. If anything was pushed since the page loaded, the server refuses,
  and GitHub refuses too. The PR's `Fixes #N` line closes the issue, so the
  card moves to Done.
- **Reject** comments on the PR, leaves it open, and moves the issue from
  `factory:verify` to `factory:needs-human`.

Each asks you to confirm first.

## What the server allows

- It listens on `127.0.0.1` only.
- It serves the dashboard's own files, and nothing else.
- It passes on three GitHub reads: issues, pulls and `factory.yml` runs.
- It runs the two actions only for the open `factory/issue-N` PR of the given
  issue, and only when asked by its own page. It checks the `Host` and
  `Origin` headers and a custom header, so other websites open in your
  browser can't trigger them.
- Branch protection still applies. If the repo requires reviews or passing
  checks, the merge fails until they are met.

## Tests

```bash
node tests/local.test.js
```

These run the server against a fake GitHub.
