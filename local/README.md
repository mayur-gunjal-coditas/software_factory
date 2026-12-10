# Run the factory's UI on your own machine

Two parts. Use either one or both.

| Part | What you get | Needs |
|---|---|---|
| [Dashboard](#1-dashboard) | The factory board, refreshed every minute, with your GitHub token kept on the server | Node 18+ |
| [SuperPlane approvals](#2-superplane-approvals) | A canvas where a person approves each factory PR, and SuperPlane then merges it | Docker, [cloudflared](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/downloads/) |

The factory still runs in GitHub Actions. These run beside it.

## 1. Dashboard

From this repo:

```bash
GITHUB_TOKEN=<read-only token> node local/server.js
```

PowerShell:

```powershell
$env:GITHUB_TOKEN = '<read-only token>'; node local/server.js
```

Open <http://localhost:8080/?repo=owner/name>.

- Use a fine-grained token limited to the factory repo, with read access to
  *Issues*, *Pull requests* and *Actions*. The token is optional; without it,
  GitHub allows 60 reads an hour.
- The server listens on `127.0.0.1` only. It serves the dashboard files and
  passes on just three GitHub reads: issues, pulls and `factory.yml` runs.
  Nothing else can use your token.
- Change the port with `PORT=9000`.

## 2. SuperPlane approvals

[SuperPlane](https://github.com/superplanehq/superplane) (Apache-2.0) runs
on your machine. When the factory opens a `factory/issue-N` pull request, the
canvas waits for a person:

- **Approve:** SuperPlane squash-merges the PR, but only the exact commit that
  was approved. If anything was pushed after that, the merge fails.
- **Reject:** SuperPlane comments on the PR and leaves it open.

This was written against SuperPlane **v1.1.1**.

### Install SuperPlane

Windows needs Docker Desktop with WSL 2. Run these in a WSL terminal.

```bash
curl -fsSLO https://github.com/superplanehq/superplane/releases/download/v1.1.1/superplane-single-host.tar.gz
tar xzf superplane-single-host.tar.gz && cd superplane
SUPERPLANE_DOMAIN=localhost ./install.sh
```

Open <https://localhost>. The certificate is local, so your browser warns
once. Create your account.

### Let GitHub reach it

GitHub sends pull request events to SuperPlane, and it can't reach
`localhost`. A free Cloudflare quick tunnel gives it a public address:

```bash
cloudflared tunnel --url https://localhost --no-tls-verify --http-host-header localhost
```

Copy the `https://<random>.trycloudflare.com` address it prints. In
`superplane/superplane.env`, set `WEBHOOKS_BASE_URL` to that address. Then,
in `superplane/`, run `docker compose up -d`.

Keep the tunnel running. A quick tunnel gets a new address each time it
starts. If it restarts, update `WEBHOOKS_BASE_URL`, run the import again,
and delete the old canvas.

### Connect GitHub and create a token

In SuperPlane:

1. Connect GitHub. Give the connection access to the factory repo, with
   permission to merge pull requests and write comments.
2. Create an API token for your user.

### Import the canvas

The import script must trust SuperPlane's local certificate. Copy it once,
from `superplane/`:

```bash
docker compose cp caddy:/data/caddy/pki/authorities/local/root.crt ./caddy-root.crt
```

Then, from this repo:

```bash
SUPERPLANE_TOKEN=<token> FACTORY_REPO=owner/name \
NODE_EXTRA_CA_CERTS=path/to/superplane/caddy-root.crt \
node local/superplane/import.js
```

If you have more than one GitHub connection, add
`SUPERPLANE_INTEGRATION=<its name>`. The canvas definition is in
[factory-approval.canvas.yaml](superplane/factory-approval.canvas.yaml).

### Good to know

- Branch protection still applies. If the repo requires reviews or passing
  checks, SuperPlane's merge fails until they are met. That is the safe
  outcome.
- SuperPlane's installer publishes ports 80 and 443 on every network
  interface. On a shared network, block them in your firewall, or stop
  SuperPlane with `docker compose down` when you're not using it.
- Uninstall with `./uninstall.sh` in `superplane/`.

## Tests

```bash
node tests/local.test.js
```

These run both scripts against fake GitHub and SuperPlane servers. They don't
run a real SuperPlane.
