#!/usr/bin/env bash
# Sets up the factory for the repo you are in. Usually called as `factory init`.
# Asks a few questions (Enter keeps the default shown), then writes:
#   .agent-factory.env            the team's settings: commit it; it holds no secrets
#   ~/.agent-factory/credentials  your API keys and tokens, readable only by you
# With FACTORY_YES=1 it asks nothing: answers come from environment variables or the defaults.
set -euo pipefail

kit=$(cd "$(dirname "$0")/.." && pwd)
die() { echo "factory init: $*" >&2; exit 1; }
root=$(git rev-parse --show-toplevel 2> /dev/null) || die "run this inside a git repository"
cd "$root"
command -v node > /dev/null || die "Node.js 18 or later is needed"
remote=$(git remote get-url origin 2> /dev/null || true)
IFS=$'\t' read -r host h1 h2 _ <<< "$(node "$kit/scripts/lib/host.js" parse "$remote")"
creds="${FACTORY_CREDENTIALS:-$HOME/.agent-factory/credentials}"
quiet() { [ "${FACTORY_YES:-}" = 1 ] || ! { [ -r /dev/tty ] && [ -w /dev/tty ]; }; }

# Earlier answers are the new defaults, so `factory init` can be run again to change one thing.
saved() { if [ -f "$2" ]; then sed -n "s/^$1=//p" "$2" | tail -n 1; fi; }
ask() { # variable, question, default, [secret]
  local def val
  def="${!1:-$(saved "$1" .agent-factory.env)}"; [ -n "$def" ] || def="$(saved "$1" "$creds")"; [ -n "$def" ] || def="$3"
  if quiet; then val="$def"
  elif [ "${4:-}" = secret ]; then
    printf '%s%s: ' "$2" "$([ -n "$def" ] && echo ' (Enter keeps the current one)')" > /dev/tty
    read -rs val < /dev/tty; echo > /dev/tty
  else
    printf '%s [%s]: ' "$2" "$def" > /dev/tty
    read -r val < /dev/tty
  fi
  printf -v "$1" '%s' "${val:-$def}"
}

guess_test() {
  if [ -f package.json ]; then echo "npm test"
  elif [ -f pyproject.toml ] || [ -f pytest.ini ] || [ -f setup.py ]; then echo "pytest"
  elif [ -f go.mod ]; then echo "go test ./..."
  elif [ -f Cargo.toml ]; then echo "cargo test"
  elif [ -f pom.xml ]; then echo "mvn -q test"
  elif [ -f build.gradle ] || [ -f build.gradle.kts ]; then echo "./gradlew test"
  else echo "npm test"; fi
}
guess_install() {
  if [ -f package-lock.json ]; then echo "npm ci --ignore-scripts"
  elif [ -f pnpm-lock.yaml ]; then echo "pnpm install --frozen-lockfile --ignore-scripts"
  elif [ -f yarn.lock ]; then echo "yarn install --frozen-lockfile --ignore-scripts"
  elif [ -f requirements.txt ]; then echo "pip install -r requirements.txt"
  elif [ -f go.mod ]; then echo "go mod download"
  else echo ""; fi
}

echo "agent-factory setup for $root"
echo "Code host: ${host}$([ "$host" = unknown ] && echo " (set FACTORY_HOST later if it is GitHub Enterprise or a self-hosted server)")"
quiet || echo "Press Enter to keep the value in [brackets]."

ask FACTORY_AGENT "Coding agent: opencode, claude, codex or antigravity" opencode
case "$FACTORY_AGENT" in opencode|claude|codex|antigravity) ;; *) die "unknown agent '$FACTORY_AGENT'" ;; esac
default_model=""; [ "$FACTORY_AGENT" = opencode ] && default_model="openrouter/deepseek/deepseek-v4.1-flash-1017"
ask FACTORY_MODEL "Model (empty: the agent's default)" "$default_model"
ask FACTORY_TEST_CMD "Test command, rerun on a clean copy before any PR" "$(guess_test)"
ask FACTORY_INSTALL_CMD "Install command for dependencies (empty: none)" "$(guess_install)"
case "$host" in github) t=github ;; azure) t=ado ;; *) t=none ;; esac
ask FACTORY_TRACKER "Where tickets live: github, jira, ado or none" "$t"

settings=(FACTORY_AGENT FACTORY_MODEL FACTORY_TEST_CMD FACTORY_INSTALL_CMD FACTORY_TRACKER)
# Advanced, not asked: a model per agent and the review fix rounds, from the environment
# (`factory ui` settings) or kept from the saved file.
for k in FACTORY_DB FACTORY_DB_IMAGE FACTORY_SETUP_CMD FACTORY_CHECK_CMD FACTORY_E2E_CMD FACTORY_MODEL_BIG FACTORY_MODEL_CODE FACTORY_MODEL_REVIEW FACTORY_MODEL_SMALL FACTORY_MAX_FIX_ROUNDS FACTORY_HEARTBEAT_URL; do
  v="${!k:-$(saved "$k" .agent-factory.env)}"
  if [ -n "$v" ]; then printf -v "$k" '%s' "$v"; settings+=("$k"); fi
done
secrets=()
[ -z "${HEARTBEAT_TOKEN:-}" ] || secrets+=(HEARTBEAT_TOKEN)  # from `factory ui` settings
case "$FACTORY_TRACKER" in
  github|none) ;;
  jira)
    ask FACTORY_JIRA_URL "Jira address, e.g. https://yourcompany.atlassian.net" ""
    ask FACTORY_JIRA_PROJECT "Jira project key for new tickets, e.g. PROJ" ""
    ask JIRA_EMAIL "Your Jira login email (empty for Jira Server with a personal token)" ""
    ask JIRA_API_TOKEN "Jira API token (id.atlassian.com > Security > API tokens)" "" secret
    settings+=(FACTORY_JIRA_URL FACTORY_JIRA_PROJECT); secrets+=(JIRA_EMAIL JIRA_API_TOKEN) ;;
  ado)
    ask FACTORY_ADO_ORG "Azure DevOps organization" "$([ "$host" = azure ] && echo "$h1")"
    ask FACTORY_ADO_PROJECT "Azure DevOps project" "$([ "$host" = azure ] && echo "$h2")"
    settings+=(FACTORY_ADO_ORG FACTORY_ADO_PROJECT) ;;
  *) die "unknown ticket system '$FACTORY_TRACKER'" ;;
esac
if [ "$host" = azure ] || [ "$FACTORY_TRACKER" = ado ]; then
  ask AZURE_DEVOPS_PAT "Azure DevOps personal access token (Work Items and Code: read & write)" "" secret
  secrets+=(AZURE_DEVOPS_PAT)
fi
if [ "$host" = bitbucket ]; then
  ask BITBUCKET_USER "Bitbucket login (your Atlassian email for an API token)" ""
  ask BITBUCKET_TOKEN "Bitbucket API token with pull request write access" "" secret
  secrets+=(BITBUCKET_USER BITBUCKET_TOKEN)
fi
key=""
case "$FACTORY_AGENT" in
  opencode) case "$FACTORY_MODEL" in openrouter/*) key=OPENROUTER_API_KEY ;; esac ;;
  claude) key=ANTHROPIC_API_KEY ;;
  codex) key=OPENAI_API_KEY ;;
  antigravity) key=GEMINI_API_KEY ;;
esac
if [ -n "$key" ]; then
  ask "$key" "$key (empty if you are signed in to the agent already)" "" secret
  secrets+=("$key")
fi

{ echo "# agent-factory settings for this repo, written by \`factory init\`. Commit this file: it has no secrets."
  for k in "${settings[@]}"; do echo "$k=${!k}"; done; } > .agent-factory.env
# Secrets go to your home folder, readable only by you; other keys in the file are kept.
mkdir -p "$(dirname "$creds")"; chmod 700 "$(dirname "$creds")" 2> /dev/null || true
touch "$creds"; chmod 600 "$creds" 2> /dev/null || true
saved_any=""
for k in ${secrets[@]+"${secrets[@]}"}; do
  [ -n "${!k}" ] || continue
  grep -v "^$k=" "$creds" > "$creds.new" || true
  echo "$k=${!k}" >> "$creds.new"
  mv "$creds.new" "$creds"; chmod 600 "$creds" 2> /dev/null || true
  saved_any=1
done

echo
echo "Wrote .agent-factory.env (commit it, so your team shares these settings)."
[ -z "$saved_any" ] || echo "Saved your keys in $creds (only you can read it)."
cli="$FACTORY_AGENT"; [ "$cli" = antigravity ] && cli=agy
if ! command -v "$cli" > /dev/null; then
  case "$FACTORY_AGENT" in
    opencode) hint="npm install -g opencode-ai@1.19.6" ;;
    claude) hint="npm install -g @anthropic-ai/claude-code" ;;
    codex) hint="npm install -g @openai/codex" ;;
    *) hint="see https://antigravity.google for the installer" ;;
  esac
  echo "Install the agent: $hint"
fi
if { [ "$host" = github ] || [ "$FACTORY_TRACKER" = github ]; } && ! gh auth status > /dev/null 2>&1; then
  echo "Sign in to GitHub: gh auth login"
fi

# Optional: also run the factory in GitHub Actions, started by labelling issues.
if [ "$host" = github ] && ! quiet; then
  printf '\nAlso set up GitHub Actions, so labelling an issue starts the factory? [y/N] ' > /dev/tty
  read -r answer < /dev/tty
  if [ "$answer" = y ] || [ "$answer" = Y ]; then
    repo="$h1"
    mkdir -p .github/workflows
    if [ -f .github/workflows/factory.yml ]; then echo "Kept the existing .github/workflows/factory.yml."
    else cp "$kit/templates/factory.yml" .github/workflows/factory.yml; echo "Added .github/workflows/factory.yml: adjust its setup steps to your stack."; fi
    gh variable set FACTORY_AGENT -R "$repo" --body "$FACTORY_AGENT"
    # An llm: model is set up on this computer only; Actions needs the agent's own model name.
    case "$FACTORY_MODEL" in llm:*) echo "Skipped FACTORY_MODEL for Actions: $FACTORY_MODEL exists only on this computer. Set the variable by hand." ;; '') ;; *) gh variable set FACTORY_MODEL -R "$repo" --body "$FACTORY_MODEL" ;; esac
    gh variable set FACTORY_TEST_CMD -R "$repo" --body "$FACTORY_TEST_CMD"
    # Through stdin, so the key never appears in a command line.
    if [ -n "$key" ] && [ -n "${!key}" ]; then printf '%s' "${!key}" | gh secret set "$key" -R "$repo"; fi
    gh api -X PUT "repos/$repo/actions/permissions/workflow" -f default_workflow_permissions=read -F can_approve_pull_request_reviews=true > /dev/null &&
      echo "Allowed GitHub Actions to open pull requests."
    for l in backlog refactor feature; do gh label create "factory:$l" -R "$repo" --force > /dev/null; done
    echo "Commit and push .github/workflows/factory.yml, then label an issue factory:backlog."
  fi
fi

echo
echo "Ready. Try:"
echo "  factory run 12                     # a ticket"
echo "  factory run \"add a --json flag\"    # a requirement in your words"
