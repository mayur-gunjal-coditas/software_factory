#!/usr/bin/env bash
# Runs the factory from your terminal, the same way the GitHub Actions workflow does: claim, agent
# phases, independent test run, then a PR or a hand-off to a human. Usually called as `factory run`.
# Usage: run-local.sh [--plan plan.md] <work>    from inside the target repo, where <work> is one of:
#   12 | gh:12          a GitHub issue (or, when FACTORY_TRACKER is jira/ado, that system's ticket number)
#   PROJ-123 | jira:PROJ-123     a Jira ticket          ado:4567    an Azure Boards work item
#   spec.md | spec.docx  a requirement in a Markdown, text or Word file
#   "add a --json flag"  a requirement in your words
# Every ticket gets a plan first (test cases with edge cases, open questions). You approve it, or
# answer its questions and get a revised plan, before any code is written. The plan stays here.
# --plan FILE (.md, .txt or .docx; or FACTORY_PLAN_FILE) is your own plan: the planner and the
# approval are skipped and the build starts from it. With no <work>, the plan file is the ticket too.
# --from code|review|docs|tests (or FACTORY_FROM) retries a run that stopped: the work saved after
# each step of the last run for this ticket is laid on the latest default branch, and only that
# step and the ones after it run again. The saved work is in .git/factory-retry/, deleted once a PR opens.
# The code host (GitHub, Azure Repos, Bitbucket) is read from the `origin` remote.
# Config: FACTORY_* variables, from the environment, .agent-factory.env in the repo (made by
# `factory init`) and ~/.agent-factory/credentials. See GUIDE.md.
# Each stage runs in its own throwaway git worktree, so your checkout is never touched and test
# leftovers never reach the commit. Unlike the workflow, the agent runs on YOUR machine as you:
# it can reach your files and logins. Only run it on tickets whose text you trust.
set -euo pipefail

kit=$(cd "$(dirname "$0")/.." && pwd)
die() { echo "factory: $*" >&2; exit 1; }
abs() { echo "$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; }
plan_file="${FACTORY_PLAN_FILE:-}"; from="${FACTORY_FROM:-}"
while [ $# -gt 0 ]; do
  case "$1" in
    --plan) plan_file="${2:-}"; shift 2 || shift ;;
    --from) from="${2:-}"; shift 2 || shift ;;
    *) break ;;
  esac
done
case "$from" in ''|code|review|docs|tests) ;; *) die "--from must be code, review, docs or tests" ;; esac
[ -z "$from" ] || [ -z "$plan_file" ] || die "use --plan or --from, not both"
if [ -n "$plan_file" ]; then
  [ -f "$plan_file" ] || die "plan file not found: $plan_file"
  [ -s "$plan_file" ] || die "the plan file is empty: $plan_file"
  [[ "$plan_file" =~ \.(md|txt|docx)$ ]] || die "the plan must be a .md, .txt or .docx file"
  plan_file=$(abs "$plan_file")
fi
ref="${1:-$plan_file}"
[ -n "$ref" ] || die "usage: factory run [--plan plan.md] <issue | PROJ-123 | ado:ID | file.md | file.docx | \"a sentence\">"
# Resolve a file argument before moving to the repo root.
file=""
if [ -f "$ref" ]; then file=$(abs "$ref"); fi
root=$(git rev-parse --show-toplevel 2> /dev/null) || die "run this inside a git repository"
cd "$root"

# Settings are read as KEY=VALUE lines, never run as shell: a cloned repo cannot run code through them.
# The repo's file may only set FACTORY_* settings; your credentials file may also set keys and tokens.
# Variables already in the environment win.
load() { # file allowed-pattern
  [ -f "$1" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    case "$line" in ''|'#'*) continue ;; esac
    k=${line%%=*}; v=${line#*=}
    [[ "$k" =~ ^[A-Z][A-Z0-9_]*$ ]] && [[ "$k" =~ $2 ]] && [ -n "$v" ] || continue  # empty means not set
    [ -n "${!k+x}" ] || export "$k=$v"
  done < "$1"
}
key_src="your saved keys (~/.agent-factory/credentials)"
[ -z "${ANTHROPIC_API_KEY:-}" ] || key_src="your environment variables"
load "$root/.agent-factory.env" '^FACTORY_'
load "${FACTORY_CREDENTIALS:-$HOME/.agent-factory/credentials}" '^(FACTORY_|[A-Z0-9_]*(_API_KEY|_TOKEN|_PAT)$|JIRA_EMAIL$|BITBUCKET_USER$|ANTHROPIC_)'

# An empty key is no key: the agent CLI then uses its own login (claude login, codex login, ...).
for k in ANTHROPIC_API_KEY OPENAI_API_KEY GEMINI_API_KEY OPENROUTER_API_KEY; do [ -n "${!k:-}" ] || unset "$k"; done
command -v node > /dev/null || die "Node.js 18 or later is needed"

# From here on every line of output has credentials masked, and is added to this repo's log trail.
run_id="${FACTORY_RUN_ID:-$(date +%Y%m%d%H%M%S)-$$}"
trail="${FACTORY_HOME:-$HOME/.agent-factory}/logs/$(basename "$root").log"
exec > >(node "$kit/scripts/lib/mask.js" "$trail" "$run_id") 2>&1
echo "factory: run $run_id for $ref (log trail: $trail)"

# Heartbeat: if FACTORY_HEARTBEAT_URL is set, the run reports to a Factory Floor style server: its stages when
# it starts, a heartbeat every 30 seconds, each stage change, your approvals, the pull request, and the end
# (done, or blocked when it is handed back). Every post prints one line with the server's answer, so a
# rejected message shows in the run log. A failed post never stops the run. Format: scripts/lib/heartbeat.js.
hb_state=$(mktemp); hb_log=$(mktemp)
beat() { # type [--stage S] [--status ST] [--now TEXT] [--message TEXT] [--human 1]
  [ -n "${FACTORY_HEARTBEAT_URL:-}" ] || return 0
  HB_STATE="$hb_state" node "$kit/scripts/lib/heartbeat.js" "$@" || true
  # lines the background timer collected (failures only): shown here, in the run's own output
  if [ -s "$hb_log" ]; then cat "$hb_log"; : > "$hb_log"; fi
}
pr_url=""; hb_pid=""
export AGENT="${FACTORY_AGENT:-opencode}"
MODEL_PLAN="${FACTORY_MODEL_BIG:-${FACTORY_MODEL:-}}"
MODEL_CODE="${FACTORY_MODEL_CODE:-${FACTORY_MODEL:-}}"
MODEL_DOCS="${FACTORY_MODEL_SMALL:-${FACTORY_MODEL:-}}"
MODEL_REVIEW="${FACTORY_MODEL_REVIEW:-$MODEL_PLAN}"
TEST_CMD="${FACTORY_TEST_CMD:-npm test}"
# Optional, empty means skipped. Run in this order on a clean copy: setup (start the database and
# apply migrations), check (types, build), test, e2e (real browser, e.g. `npx playwright test`).
SETUP_CMD="${FACTORY_SETUP_CMD:-}"; CHECK_CMD="${FACTORY_CHECK_CMD:-}"; E2E_CMD="${FACTORY_E2E_CMD:-}"
INSTALL_CMD="${FACTORY_INSTALL_CMD-}"
if [ -z "${FACTORY_INSTALL_CMD+x}" ] && [ -f package-lock.json ]; then INSTALL_CMD="npm ci --ignore-scripts"; fi
case "$AGENT" in opencode|claude|codex|antigravity) ;; *) die "FACTORY_AGENT must be opencode, claude, codex or antigravity, not '$AGENT'" ;; esac
cli="$AGENT"; [ "$AGENT" = antigravity ] && cli=agy
command -v "$cli" > /dev/null || die "the $cli CLI is not installed (factory init shows how)"
if [ "$AGENT" = opencode ] && { [ -z "$MODEL_PLAN" ] || [ -z "$MODEL_CODE" ] || [ -z "$MODEL_DOCS" ]; }; then
  die "OpenCode needs FACTORY_MODEL, e.g. openrouter/deepseek/deepseek-v4.1-flash-1017 (or run factory init)"
fi

# --- Where the code lives ---
remote=$(git remote get-url origin 2> /dev/null) || die "this repo has no 'origin' remote"
IFS=$'\t' read -r host h1 h2 _ <<< "$(node "$kit/scripts/lib/host.js" parse "$remote")"
host="${FACTORY_HOST:-$host}"
if [ "$host" = unknown ] && [ -n "${GITHUB_REPOSITORY:-}" ]; then host=github; fi  # GitHub Enterprise
case "$host" in
  github) export GITHUB_REPOSITORY="${GITHUB_REPOSITORY:-$h1}" ;;
  azure) export FACTORY_ADO_ORG="${FACTORY_ADO_ORG:-$h1}" FACTORY_ADO_PROJECT="${FACTORY_ADO_PROJECT:-$h2}" ;;
  bitbucket) ;;
  *) die "cannot tell the code host from origin ($remote): set FACTORY_HOST to github, azure or bitbucket" ;;
esac
export FACTORY_HOST="$host"
tracker="${FACTORY_TRACKER:-}"
if [ -z "$tracker" ]; then
  case "$host" in github) tracker=github ;; azure) tracker=ado ;; *) tracker=none; [ -n "${FACTORY_JIRA_URL:-}" ] && tracker=jira ;; esac
fi

# --- What to work on ---
id=""
case "$ref" in
  gh:*|github:*) src=github; id=${ref#*:} ;;
  jira:*) src=jira; id=${ref#jira:} ;;
  ado:*) src=ado; id=${ref#ado:} ;;
  *)
    if [ -n "$file" ]; then src=doc
    elif [[ "$ref" =~ ^[0-9]+$ ]]; then src=$tracker; id=$ref
    elif [[ "$ref" =~ ^[A-Z][A-Z0-9_]+-[0-9]+$ ]]; then src=jira; id=$ref
    elif [[ "$ref" =~ \.(md|txt|docx)$ ]]; then die "file not found: $ref"
    elif [[ "$ref" == *" "* ]]; then src=text
    else die "'$ref' is not a ticket, a file or a sentence"
    fi ;;
esac
[ "$src" != none ] || die "'$ref' looks like a ticket number, but no ticket system is set: set FACTORY_TRACKER to github, jira or ado"
[ "$src" != github ] || [ -n "${GITHUB_REPOSITORY:-}" ] || die "GitHub issues need GITHUB_REPOSITORY (owner/repo)"

default=$(git ls-remote --symref origin HEAD | sed -n 's|^ref: refs/heads/\(.*\)\tHEAD$|\1|p')
[ -n "$default" ] || die "cannot find the default branch of origin"
git fetch -q origin "$default"
base=$(git rev-parse FETCH_HEAD)

work=$(mktemp -d)
trees=(); dbs=()
branch=""
cleanup() {
  rc=$?
  cd "$root"
  # ${trees[@]+...}: bash 3.2 (macOS) treats an empty array as unset under set -u.
  for t in ${trees[@]+"${trees[@]}"}; do git worktree remove --force "$t" 2> /dev/null || true; done
  for d in ${dbs[@]+"${dbs[@]}"}; do bash "$kit/scripts/db.sh" stop "$d" || true; done
  if [ -n "$branch" ]; then git branch -D "$branch" > /dev/null 2>&1 || true; fi  # pushed already, or never made
  if [ -s "$work/usage.jsonl" ]; then node "$kit/scripts/lib/usage.js" total "$work/usage.jsonl" || true; fi
  if [ -n "${ck:-}" ] && [ -s "$ck/done" ]; then echo "factory: kept for retry: $(tr '\n' ' ' < "$ck/done" | sed 's/ $//')"; fi
  rm -rf "$work"
  [ -z "$hb_pid" ] || kill "$hb_pid" 2> /dev/null || true
  if [ -z "$hb_pid" ]; then :  # never started reporting: nothing to close
  elif [ "$rc" = 0 ] && [ -n "$pr_url" ]; then beat done --message "Pull request opened: $pr_url"
  elif [ "$rc" = 0 ]; then beat heartbeat --status blocked --now "Handed back to a person: no pull request was opened"
  else beat heartbeat --status blocked --now "The run stopped with an error (exit $rc)"; fi
  rm -f "$hb_state" "$hb_log"
}
trap cleanup EXIT
fresh() { # a clean worktree of the base commit; leaves the shell inside it
  git -C "$root" worktree add -q --detach "$work/$1" "$base"
  trees+=("$work/$1")
  cd "$work/$1"
}
install() {
  [ -z "$INSTALL_CMD" ] || bash -c "$INSTALL_CMD" ||
    die "the install command failed: $INSTALL_CMD (its output above says why). Fix it in Settings or with factory init"
}

db_up() { # name. With FACTORY_DB=postgres: a fresh PostgreSQL in docker or podman; DATABASE_URL points at it
  [ "${FACTORY_DB:-}" = postgres ] || return 0
  DATABASE_URL=$(bash "$kit/scripts/db.sh" start "$run_id-$1") || die "could not start the database: docker or podman must be installed and running"
  export DATABASE_URL; dbs+=("$run_id-$1")
  echo "factory: database for $1 is up"
}
checks() { # setup, check, test, e2e in order; stops at the first failure
  local c
  for c in "$SETUP_CMD" "$CHECK_CMD" "$TEST_CMD" "$E2E_CMD"; do
    [ -z "$c" ] || { echo "factory: running '$c'"; bash -c "$c" || return 1; }
  done
}

kind=bug; ref_line=""; prefix=""; work_item=""; report_src=none
case "$src" in
  github)
    labels=$(gh issue view "$id" -R "$GITHUB_REPOSITORY" --json labels -q '.labels[].name')
    has() { printf '%s\n' "$labels" | grep -qxF "$1"; }
    if has factory:feature; then kind=feature; elif has factory:refactor; then kind=refactor; fi
    gh issue view "$id" -R "$GITHUB_REPOSITORY" --comments > "$work/issue.md"
    branch="factory/issue-$id"; ref_line="Fixes #$id"; report_src=github ;;
  jira|ado)
    out=$(node "$kit/scripts/lib/tracker.js" fetch "$src" "$id" "$work/issue.md")
    kind=${out%% *}
    report_src=$src
    if [ "$src" = jira ]; then branch="factory/$id"; ref_line="Jira: $id"; prefix="$id "
    elif [ "$host" = azure ]; then branch="factory/ado-$id"; ref_line="Work item: #$id"; work_item=$id
    else branch="factory/ado-$id"; ref_line="Fixes AB#$id"; fi ;;
  doc|text)
    # A requirement from a file or a sentence: planned and built like a feature ticket.
    kind=feature
    if [ "$src" = doc ]; then
      id=$(basename "$file"); id=${id%.*}
      case "$file" in
        *.docx) { echo "# $(basename "$file")"; echo; node "$kit/scripts/lib/docx.js" "$file"; } > "$work/issue.md" ;;
        *) { echo "# $(basename "$file")"; echo; cat "$file"; } > "$work/issue.md" ;;
      esac
    else
      id=$(printf '%s' "$ref" | tr 'A-Z' 'a-z' | tr -cs 'a-z0-9' '-' | sed 's/^-*//; s/-*$//' | cut -c1-40)
      printf '# Requirement\n\n%s\n' "$ref" > "$work/issue.md"
    fi
    id=$(printf '%s' "$id" | tr -cs 'A-Za-z0-9._-' '-')
    branch="factory/$id"; ref_line="Requirement: $ref" ;;
esac
case "$kind" in
  feature) skill=add-feature ;;
  refactor) skill=refine-code ;;
  *) skill=fix-defect ;;
esac
phases="plan code review docs"
[ -z "$plan_file" ] || phases="code review docs"  # your plan: no planner, no approval
if [ -n "$branch" ] && git show-ref --verify --quiet "refs/heads/$branch"; then
  branch_left="$branch"; branch=""; die "a local branch $branch_left exists from an earlier run; delete it first"
fi
# Work saved after each step, for --from. Kept in the git folder, never in your files.
ck="$(cd "$(git rev-parse --git-common-dir)" && pwd)/factory-retry/${branch//\//_}"
if [ -n "$from" ]; then
  need=$(case "$from" in code) echo plan ;; review) echo code ;; docs) echo review ;; tests) echo docs ;; esac)
  grep -qx "$need" "$ck/done" 2> /dev/null || die "nothing kept to retry from $from for this ticket: the last run did not finish its $need step. Start a new run."
  phases=$(case "$from" in code) echo "code review docs" ;; review) echo "review docs" ;; docs) echo docs ;; tests) echo "" ;; esac)
  sed -i "/^$from$/,\$d" "$ck/done"  # the steps from here on are done again
else
  rm -rf "$ck"  # a new run starts clean
fi
echo "factory: ${src}${id:+ $id}: $kind (${phases// / -> }) with $AGENT; code on $host"
if [ -n "${FACTORY_HEARTBEAT_URL:-}" ]; then
  export HB_REMOTE="$remote"
  HB_STAGES="$phases tests pr" beat pipeline --stage "$(echo "$phases tests" | awk '{print $1}')" --status working --now "Starting: $kind"
  # The timer writes to a file, not to the run's output: a leftover child must not hold that output open.
  ( while sleep 30 && kill -0 $$ 2> /dev/null; do HB_QUIET=1 beat heartbeat; done ) >> "$hb_log" 2>&1 &
  hb_pid=$!
fi
[ -z "$from" ] || echo "factory: retry from $from, with the work kept from the last run ($(tr '\n' ' ' < "$ck/done" | sed 's/ $//'))"

case "$report_src" in
  github) bash "$kit/scripts/claim.sh" "$id" ;;
  jira|ado) node "$kit/scripts/lib/tracker.js" report "$src" "$id" in-progress ;;
esac

# --- The agent's worktree ---
fresh agent
mkdir -p .factory/kit
cp -R "$kit/plugins" .factory/kit/
exclude=$(git rev-parse --git-path info/exclude); mkdir -p "$(dirname "$exclude")"
grep -qxF '.factory/' "$exclude" 2> /dev/null || echo '.factory/' >> "$exclude"
cp "$work/issue.md" .factory/issue.md
if [ -n "$from" ]; then  # lay the kept work on the latest default branch
  cp "$ck"/factory/* .factory/; rm -f .factory/stop.md
  if [ "$from" != code ] && [ -s "$ck/change.patch" ]; then
    git apply --3way --whitespace=nowarn "$ck/change.patch" > /dev/null 2>&1 || git apply --whitespace=nowarn "$ck/change.patch" ||
      die "the kept work does not apply to the latest $default any more (the same lines changed there). Start a new run."
    git reset -q
  fi
fi
checkpoint() { # step: saves the work so far, so a later run can retry from the next step
  [ ! -s .factory/stop.md ] || return 0
  mkdir -p "$ck/factory"
  git add -A; git diff --cached --binary "$base" > "$ck/change.patch"; git reset -q
  for f in .factory/*.md .factory/*.txt; do [ -f "$f" ] && cp "$f" "$ck/factory/"; done
  grep -qx "$1" "$ck/done" 2> /dev/null || echo "$1" >> "$ck/done"
}
install
# Tell the agent which checks exist, and bring the database up so it can run them itself.
{ echo "# Checks for this repo (run from the repo root)"
  echo "- Setup (starts the database, applies migrations; run first, and again after adding a migration): ${SETUP_CMD:-none}"
  echo "- Types and build: ${CHECK_CMD:-none}"
  echo "- Tests: $TEST_CMD"
  echo "- Browser tests (real browser): ${E2E_CMD:-none}"
  [ -z "$SETUP_CMD" ] || echo "- Migrations: allowed. This repo has a setup command, so you may add one."
} > .factory/checks.md
db_up agent
[ -z "$SETUP_CMD" ] || bash -c "$SETUP_CMD" ||
  die "the setup command failed: $SETUP_CMD (its output above says why). Fix it in Settings or with factory init"

# --- Optional UI kit: a design system's docs and lint rules, kept outside this repo ---
# FACTORY_UI_KIT is the kit's package folder (it has agents/rules.md); with it unset, a copy installed
# in this repo's node_modules is used. Agents follow its docs for any user-facing part of a ticket.
ui_kit=""
if [ -n "${FACTORY_UI_KIT:-}" ]; then
  ui_kit="$FACTORY_UI_KIT"
  if command -v cygpath > /dev/null; then ui_kit=$(cygpath -u "$ui_kit" 2> /dev/null || echo "$ui_kit"); fi
  [ -f "$ui_kit/agents/rules.md" ] || die "FACTORY_UI_KIT=$FACTORY_UI_KIT has no agents/rules.md: point it at the UI kit's package folder"
else
  for d in node_modules/@*/sunset-ui node_modules/sunset-ui; do
    if [ -f "$d/agents/rules.md" ]; then ui_kit="$PWD/$d"; break; fi
  done
fi
if [ -n "$ui_kit" ]; then
  mkdir -p "$work/ui-kit/eslint"
  cp -R "$ui_kit/agents" "$work/ui-kit/agents"
  # The one-file copy of every doc is far too big for a model's context.
  find "$work/ui-kit/agents" -maxdepth 1 -type f -size +200k -delete
  for f in package.json README.md tokens.md; do if [ -f "$ui_kit/$f" ]; then cp "$ui_kit/$f" "$work/ui-kit/$f"; fi; done
  if [ -f "$ui_kit/eslint/index.js" ]; then cp "$ui_kit/eslint/index.js" "$work/ui-kit/eslint/index.js"; fi
  cp -R "$work/ui-kit" .factory/ui-kit
  echo "factory: UI kit: $ui_kit (used for the user-facing part of a ticket)"
fi
ui_files() { git status --porcelain --untracked-files=all | cut -c4- | grep -E '\.(jsx|tsx)$' || true; }
ui_lint_blocks() { # 0: blocking UI lint errors, written to .factory/findings.md; 1: none, nothing to lint, or lint unavailable
  [ -n "$ui_kit" ] || return 1
  local files=() f rc=0 n
  while IFS= read -r f; do [ -z "$f" ] || files+=("$f"); done < <(ui_files)
  [ "${#files[@]}" -gt 0 ] || return 1
  node "$kit/scripts/lib/ui-lint.js" "$work/ui-kit" "$PWD" "${files[@]}" > "$work/ui-lint.out" 2>&1 || rc=$?
  sed 's/^/  | /' "$work/ui-lint.out"
  [ "$rc" -eq 1 ] || return 1
  n=$(grep -c '^- \[HIGH\]' "$work/ui-lint.out" || true)
  mkdir -p .factory
  { echo "Blocking: $n"; echo; grep '^- \[' "$work/ui-lint.out"; } > .factory/findings.md
  echo "factory: UI lint: $n blocking"
}

# Claude may run git reads, the JS tools, Python test runners and the program of your test command.
claude_tools="Skill,Agent,Read,Edit,Write,Glob,Grep,Bash(git status:*),Bash(git diff:*),Bash(git log:*),Bash(git show:*),Bash(git blame:*),Bash(git stash:*),Bash(npm:*),Bash(npx:*),Bash(node:*),Bash(python:*),Bash(python3:*),Bash(pytest:*)"
for c in "$TEST_CMD" "$SETUP_CMD" "$CHECK_CMD" "$E2E_CMD"; do [ -z "$c" ] || claude_tools="$claude_tools,Bash(${c%% *}:*)"; done
phase() { # name, model, [extra instructions]
  [ -s .factory/stop.md ] && return 0
  case " $phases " in *" $1 "*) ;; *) return 0 ;; esac
  local s="$skill" run="Run only the $1 phase. ${3:-}"
  if [ -d .factory/ui-kit ]; then run="A UI kit is at .factory/ui-kit. If this ticket adds or changes anything a user sees (a screen, component, form or message), also read .factory/kit/plugins/agent-factory/skills/design-ui/SKILL.md and follow it; a ticket that changes only back-end code ignores the UI kit. $run"; fi
  [ "$1" = review ] && s=review  # the review is its own skill, run by a fresh agent session
  local prompt="Read .factory/kit/plugins/agent-factory/skills/$s/SKILL.md and follow it exactly. The ticket text is in .factory/issue.md. Agent files (merge-reviewer, security-reviewer, ux-reviewer) are in .factory/kit/plugins/agent-factory/agents/: when a step names one, read it and do that review yourself. Never report a result you did not see in command output. $run"
  # A model set up under Settings > LLM configuration (llm:<provider>/<model>) brings its own address
  # and key: they are set for this agent only, so nothing has to be exported by hand.
  local mdl="$2" llm_env=()
  if [[ "$2" == llm:* ]]; then
    if ! mdl=$(node "$kit/scripts/lib/llm.js" model "$AGENT" "$2" 2>&1); then
      echo "factory: $mdl"; mkdir -p .factory; echo "$mdl" > .factory/stop.md; return 0
    fi
    mapfile -d '' -t llm_env < <(node "$kit/scripts/lib/llm.js" env "$AGENT" "$2")
  fi
  echo "factory: $1 phase on ${mdl:-default model}"
  case "$1" in plan) hb_now="Planning: reading the ticket and your code" ;; code) hb_now="Building: tests first, then the code" ;;
    review) hb_now="Reviewing: code, security and UX" ;; docs) hb_now="Writing the pull request description" ;; *) hb_now="$1" ;; esac
  beat stage_change --stage "$1" --status working --now "$hb_now"
  # No GitHub token in the agent's environment; it hands off through .factory/ files as in Actions.
  case "$AGENT" in
    opencode) env -u GH_TOKEN -u GITHUB_TOKEN ${llm_env[@]+"${llm_env[@]}"} opencode run --model "$mdl" --agent build --auto "$prompt" ;;
    claude)
      local st=0
      env -u GH_TOKEN -u GITHUB_TOKEN ${llm_env[@]+"${llm_env[@]}"} claude -p "Use the $s skill from the agent-factory plugin. The ticket text is in .factory/issue.md. Use the plugin's reviewer subagents where a step names them. $run" \
        --plugin-dir .factory/kit/plugins/agent-factory --permission-mode dontAsk --allowedTools "$claude_tools" \
        --max-turns 80 --no-session-persistence --output-format json ${mdl:+--model "$mdl"} > "$work/phase.json" || st=$?
      node "$kit/scripts/lib/usage.js" record "$1" "$work/usage.jsonl" < "$work/phase.json"
      if [ "$st" != 0 ] && grep -qiE 'invalid api key|authentication_error|not logged in|please run /login' "$work/phase.json"; then
        if [ -n "${ANTHROPIC_API_KEY:-}" ]; then
          msg="Claude Code rejected the ANTHROPIC_API_KEY from $key_src. Remove it to use your Claude Code login (factory ui > Settings > Remove saved key), or save a valid key."
        else
          msg="Claude Code is not signed in. Run claude once in a terminal and log in, or save an ANTHROPIC_API_KEY."
        fi
        echo "factory: $msg"; echo "$msg" > .factory/stop.md
      fi
      (exit "$st") ;;
    codex) env -u GH_TOKEN -u GITHUB_TOKEN ${llm_env[@]+"${llm_env[@]}"} codex exec --full-auto ${mdl:+-m "$mdl"} "$prompt" ;;
    antigravity) env -u GH_TOKEN -u GITHUB_TOKEN agy -p "$prompt" ${mdl:+--model "$mdl"} --dangerously-skip-permissions --print-timeout 20m ;;
  esac || echo "factory: the $1 phase exited with an error" >&2
  [ "$AGENT" = claude ] || echo "factory: usage $1: not measured for this agent"
}
# --- Your approval: approve the plan, or answer its open questions and get a revised plan ---
ask() { # writes $work/answer: approve | reject | answer, then your answers on the next lines
  if [ -n "${FACTORY_APPROVE_FILE:-}" ]; then
    echo "factory: waiting for approval: plan"  # `factory ui` answers through this file
    beat heartbeat --stage plan --status waiting_on_human --now "Waiting for you to approve the plan or answer its questions"
    until [ -s "$FACTORY_APPROVE_FILE" ]; do sleep 1; done
    cat "$FACTORY_APPROVE_FILE" > "$work/answer"; rm -f "$FACTORY_APPROVE_FILE"
  else
    { [ -r /dev/tty ] && [ -w /dev/tty ]; } || die "no terminal to ask for approval; use factory ui, or set FACTORY_YES=1 to approve without asking"
    printf '\nApprove this plan? [y] approve and build  [a] answer the open questions  [n] stop: ' > /dev/tty
    read -r a < /dev/tty
    case "$a" in
      y|Y|yes) echo approve > "$work/answer" ;;
      a|A) printf 'Your answers (one line): ' > /dev/tty; read -r t < /dev/tty; printf 'answer\n%s\n' "$t" > "$work/answer" ;;
      *) echo reject > "$work/answer" ;;
    esac
  fi
  beat human_intervention --stage plan --status working --now "A person answered the plan: $(head -n 1 "$work/answer")" --human 1
}
# --- A change to the ticket sent during the run (factory ui writes it to FACTORY_CHANGE_FILE) ---
# Taken when the current step ends: the plan is revised from it, then build, review and docs run again
# on the work so far. A step already running is not interrupted.
changed() { [ -n "${FACTORY_CHANGE_FILE:-}" ] && [ -s "$FACTORY_CHANGE_FILE" ] && [ ! -s .factory/stop.md ]; }
rev=0; code_note=""
while :; do
if [ "$rev" -gt 0 ]; then
  mv "$FACTORY_CHANGE_FILE" "$work/change"  # a change sent from now on waits for the next step
  { printf '\n## Change request %s (sent during the run; where it conflicts with the text above, it wins)\n\n' "$rev"; cat "$work/change"; } >> .factory/issue.md
  phases="plan code review docs"; rm -f .factory/findings.md
  [ ! -f "$ck/done" ] || : > "$ck/done"  # steps kept for retry were for the old ticket
  echo "factory: revising the plan with change request $rev:"; sed 's/^/  | /' "$work/change"
  phase plan "$MODEL_PLAN" "The human changed the ticket during the run: see the Change request sections at the end of .factory/issue.md. Rewrite .factory/plan.md to cover the change; keep the parts that still hold."
  code_note="The ticket changed during the run: see the Change request sections at the end of .factory/issue.md and the revised .factory/plan.md. Your earlier changes are in the working tree: update them and their tests to the revised plan, do not start over, and update .factory/evidence.md."
elif [ -n "$plan_file" ]; then
  case "$plan_file" in *.docx) node "$kit/scripts/lib/docx.js" "$plan_file" > .factory/plan.md ;; *) cp "$plan_file" .factory/plan.md ;; esac
  [ -s .factory/plan.md ] || die "the plan file is empty"
  echo "factory: plan given ($(basename "$plan_file")), planner skipped:"; sed 's/^/  | /' .factory/plan.md
else phase plan "$MODEL_PLAN"; fi
round=0
while [[ " $phases " == *" plan "* ]] && [ ! -s .factory/stop.md ]; do
  [ -s .factory/plan.md ] || { echo "The agent wrote no plan." > .factory/stop.md; break; }
  if changed; then rev=$((rev + 1)); continue 2; fi
  echo "factory: plan ready:"; sed 's/^/  | /' .factory/plan.md
  if [ "${FACTORY_YES:-}" = 1 ]; then echo "factory: plan approved (FACTORY_YES)"; break; fi
  ask
  case "$(head -n 1 "$work/answer" | tr -d '\r')" in
    approve) echo "factory: plan approved"; break ;;
    answer)
      round=$((round + 1))
      { printf '\n## Answers (round %s)\n\n' "$round"; tail -n +2 "$work/answer"; } >> .factory/issue.md
      echo "factory: revising the plan with your answers"
      phase plan "$MODEL_PLAN" "The human answered your open questions: see the Answers sections at the end of .factory/issue.md. Rewrite .factory/plan.md to follow them." ;;
    *) echo "The plan was not approved, so nothing was built." > .factory/stop.md ;;
  esac
done
if [[ " $phases " == *" plan "* ]] || [ -n "$plan_file" ]; then checkpoint plan; fi
if changed; then rev=$((rev + 1)); continue; fi
phase code "$MODEL_CODE" "$code_note"
[[ " $phases " != *" code "* ]] || checkpoint code
if changed; then rev=$((rev + 1)); continue; fi
# Independent review; CRITICAL or HIGH findings go back to the builder, a bounded number of times.
if [[ " $phases " == *" review "* ]] && [ ! -s .factory/stop.md ]; then
  max="${FACTORY_MAX_FIX_ROUNDS:-2}"; [[ "$max" =~ ^[0-9]+$ ]] || max=2
  round=0; prev=""
  while :; do
    rm -f .factory/findings.md
    if ui_lint_blocks; then echo "factory: review: the UI kit's lint found blocking problems, so the reviewers wait until the builder has fixed them"
    else phase review "$MODEL_REVIEW"; fi
    if changed; then rev=$((rev + 1)); continue 2; fi
    if [ ! -s .factory/findings.md ]; then echo "factory: review: the reviewer wrote no findings file; continuing without it"; break; fi
    blocking=$(sed -n 's/^Blocking: *\([0-9][0-9]*\).*/\1/p' .factory/findings.md | head -n 1)
    blocking=${blocking:-0}
    echo "factory: review: $blocking blocking"
    sed 's/^/  | /' .factory/findings.md
    [ "$blocking" -gt 0 ] || break
    now=$(grep -E '^- \[(CRITICAL|HIGH)\]' .factory/findings.md | sort || true)
    if [ "$round" -ge "$max" ] || [ "$now" = "$prev" ]; then
      { echo "An independent review still found $blocking blocking problem(s) after $round fix round(s), so no pull request was opened."
        echo; cat .factory/findings.md; } > .factory/stop.md
      break
    fi
    prev="$now"; round=$((round + 1))
    echo "factory: fixing review findings (round $round of $max)"
    phase code "$MODEL_CODE" "Remediation round $round: your earlier changes are already in the working tree, so do not start over. Fix only the blocking findings in .factory/findings.md, rerun the tests, and update .factory/evidence.md."
    checkpoint code  # keep the fixed code, so a retry reviews it
    if changed; then rev=$((rev + 1)); continue 2; fi
  done
fi
[[ " $phases " != *" review "* ]] || checkpoint review
phase docs "$MODEL_DOCS"
if changed; then rev=$((rev + 1)); continue; fi
if [[ " $phases " == *" docs "* ]]; then
  if [ -s .factory/findings.md ] && [ -s .factory/pr-body.md ]; then
    { echo; echo "## Independent review"; echo; cat .factory/findings.md; } >> .factory/pr-body.md
  fi
  checkpoint docs
fi
break
done
if [ -n "${FACTORY_CHANGE_FILE:-}" ]; then
  echo "factory: build finished; a change from now on needs a new run"
  if [ -s "$FACTORY_CHANGE_FILE" ]; then echo "factory: a change request came too late and was not used; start a new run with it"; fi
fi

bash "$kit/scripts/package.sh" "$work/out" "$base"

# --- Independent test run, on a clean worktree ---
fresh verify
bash "$kit/scripts/apply.sh" "$work/out"
verdict=skip
if [ ! -s .factory/stop.md ] && [ -s .factory/pr-title.txt ] && [ -n "$(git status --porcelain)" ]; then
  install
  echo "factory: rerunning '$TEST_CMD' on a clean worktree"
  beat stage_change --stage tests --status working --now "Rerunning the tests on a clean copy"
  db_up verify  # an empty database, so every migration must apply from scratch
  # A fresh checkout: the setup step applies every migration from scratch, so a bad one fails here.
  if checks > "$work/test.log" 2>&1; then verdict=pass; else verdict=fail; fi
  tail -n 20 "$work/test.log"
fi
echo "factory: tests: $verdict"
if [ "$verdict" = pass ] && ui_lint_blocks; then cp .factory/findings.md "$work/ui-fail.md"; fi

# --- Publish, from another clean worktree, so test leftovers are never committed ---
fresh publish
bash "$kit/scripts/apply.sh" "$work/out"
if [ ! -s .factory/stop.md ] && [ "$verdict" = fail ]; then
  { echo "The agent reported a result, but the checks (setup, types and build, \`$TEST_CMD\`, browser tests) fail when rerun on a clean checkout, so no pull request was opened. Last lines:"
    echo; tail -n 30 "$work/test.log" | tail -c 3000 | sed 's/^/    /'; } > .factory/stop.md
fi
if [ ! -s .factory/stop.md ] && [ -s "$work/ui-fail.md" ]; then
  { echo "The agent reported its UI as done, but the UI kit's lint fails on a clean checkout, so no pull request was opened."; echo; cat "$work/ui-fail.md"; } > .factory/stop.md
fi
if [ -s .factory/stop.md ]; then echo "factory: handed back to a person:"; sed 's/^/  | /' .factory/stop.md; fi
mlabel() { if [[ "$1" == llm:* ]]; then node "$kit/scripts/lib/llm.js" label "$1" 2> /dev/null || echo "$1"; else echo "$1"; fi; }
FACTORY_MODEL="$(mlabel "$MODEL_CODE")"
if [ "$MODEL_PLAN" != "$MODEL_CODE" ] || [ "$MODEL_DOCS" != "$MODEL_CODE" ]; then
  FACTORY_MODEL="plan $(mlabel "${MODEL_PLAN:-default}"), code $(mlabel "${MODEL_CODE:-default}"), docs $(mlabel "${MODEL_DOCS:-default}")"
fi
FACTORY_MODEL="$FACTORY_MODEL" FACTORY_KIND="$kind" FACTORY_SOURCE="$report_src" \
  FACTORY_BRANCH="$branch" FACTORY_REF_LINE="$ref_line" FACTORY_TITLE_PREFIX="$prefix" \
  FACTORY_BASE_BRANCH="$default" FACTORY_WORK_ITEM="$work_item" \
  bash "$kit/scripts/finish.sh" "$id"
if [ -n "$branch" ] && git ls-remote --exit-code origin "refs/heads/$branch" > /dev/null 2>&1; then rm -rf "$ck"; fi  # PR open: nothing to retry
# The PR is open: a person decides whether it goes into the default branch. Never merged without a yes.
pr_url=$(sed -n 's/^Pull request: \(http[^ ]*\)$/\1/p' .factory/comment.md 2> /dev/null | head -n 1)
if [ -n "$pr_url" ]; then
  beat artifact --stage pr --status working --now "Pull request opened" --message "Pull request opened: $pr_url"
  if [ -n "${FACTORY_APPROVE_FILE:-}" ]; then
    echo "factory: merge it into $default with Merge into $default on the run page, or on GitHub"
  elif [ -z "${FACTORY_YES:-}" ] && printf '\nMerge this pull request into %s now? [y/N]: ' "$default" 2> /dev/null > /dev/tty &&
    read -r a 2> /dev/null < /dev/tty; then  # no terminal to ask: falls through to the hint below
    case "$a" in
      y|Y|yes) bash "$kit/scripts/merge.sh" "$pr_url" || echo "factory: not merged; see above" ;;
      *) echo "factory: not merged; later: factory merge $pr_url" ;;
    esac
  else
    echo "factory: merge it into $default when you are ready: factory merge $pr_url"
  fi
fi
echo "factory: done."
