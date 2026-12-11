#!/usr/bin/env bash
# Runs the factory from your terminal, the same way the GitHub Actions workflow does: claim, agent
# phases, independent test run, then a PR or a hand-off to a human. Usually called as `factory run`.
# Usage: run-local.sh <work>    from inside the target repo, where <work> is one of:
#   12 | gh:12          a GitHub issue (or, when FACTORY_TRACKER is jira/ado, that system's ticket number)
#   PROJ-123 | jira:PROJ-123     a Jira ticket          ado:4567    an Azure Boards work item
#   spec.md              a requirement document: broken into tickets for you to approve
#   "add a --json flag"  the same, from a sentence
#   factory-tickets/01-x.md      an approved ticket from such a breakdown: built straight away
# The code host (GitHub, Azure Repos, Bitbucket) is read from the `origin` remote.
# Config: FACTORY_* variables, from the environment, .agent-factory.env in the repo (made by
# `factory init`) and ~/.agent-factory/credentials. See GUIDE.md.
# Each stage runs in its own throwaway git worktree, so your checkout is never touched and test
# leftovers never reach the commit. Unlike the workflow, the agent runs on YOUR machine as you:
# it can reach your files and logins. Only run it on tickets whose text you trust.
set -euo pipefail

ref="${1:?usage: factory run <issue | PROJ-123 | ado:ID | file.md | \"a sentence\">}"
kit=$(cd "$(dirname "$0")/.." && pwd)
die() { echo "factory: $*" >&2; exit 1; }
# Resolve a file argument before moving to the repo root.
file=""
if [ -f "$ref" ]; then file="$(cd "$(dirname "$ref")" && pwd)/$(basename "$ref")"; fi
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
    [[ "$k" =~ ^[A-Z][A-Z0-9_]*$ ]] && [[ "$k" =~ $2 ]] || continue
    [ -n "${!k+x}" ] || export "$k=$v"
  done < "$1"
}
load "$root/.agent-factory.env" '^FACTORY_'
load "${FACTORY_CREDENTIALS:-$HOME/.agent-factory/credentials}" '^(FACTORY_|[A-Z0-9_]*(_API_KEY|_TOKEN|_PAT)$|JIRA_EMAIL$|BITBUCKET_USER$|ANTHROPIC_)'

command -v node > /dev/null || die "Node.js 18 or later is needed"
export AGENT="${FACTORY_AGENT:-opencode}"
MODEL_PLAN="${FACTORY_MODEL_BIG:-${FACTORY_MODEL:-}}"
MODEL_CODE="${FACTORY_MODEL_CODE:-${FACTORY_MODEL:-}}"
MODEL_DOCS="${FACTORY_MODEL_SMALL:-${FACTORY_MODEL:-}}"
MODEL_REVIEW="${FACTORY_MODEL_REVIEW:-$MODEL_PLAN}"
TEST_CMD="${FACTORY_TEST_CMD:-npm test}"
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
    if [ -n "$file" ]; then
      if grep -q '^## Ticket:' "$file"; then src=ticket; else src=doc; fi
    elif [[ "$ref" =~ ^[0-9]+$ ]]; then src=$tracker; id=$ref
    elif [[ "$ref" =~ ^[A-Z][A-Z0-9_]+-[0-9]+$ ]]; then src=jira; id=$ref
    elif [[ "$ref" =~ \.(md|txt)$ ]]; then die "file not found: $ref"
    elif [[ "$ref" == *" "* ]]; then src=text
    else die "'$ref' is not a ticket, a file or a sentence"
    fi ;;
esac
[ "$src" != none ] || die "'$ref' looks like a ticket number, but no ticket system is set: set FACTORY_TRACKER to github, jira or ado"
[ "$src" != github ] || [ -n "${GITHUB_REPOSITORY:-}" ] || die "GitHub issues need GITHUB_REPOSITORY (owner/repo)"

# `factory approve <ticket>`: approve the plan the factory posted, so the next run builds it.
if [ "${FACTORY_APPROVE_PLAN:-}" = 1 ]; then
  case "$src" in
    github) gh issue edit "$id" -R "$GITHUB_REPOSITORY" --add-label factory:plan-approved --remove-label factory:plan-review > /dev/null ;;
    jira|ado) node "$kit/scripts/lib/tracker.js" report "$src" "$id" plan-approved ;;
    *) die "only a ticket has a plan to approve" ;;
  esac
  echo "factory: plan approved for $src $id. Build it with: factory run $ref"
  exit 0
fi

default=$(git ls-remote --symref origin HEAD | sed -n 's|^ref: refs/heads/\(.*\)\tHEAD$|\1|p')
[ -n "$default" ] || die "cannot find the default branch of origin"
git fetch -q origin "$default"
base=$(git rev-parse FETCH_HEAD)

work=$(mktemp -d)
trees=()
branch=""
cleanup() {
  cd "$root"
  # ${trees[@]+...}: bash 3.2 (macOS) treats an empty array as unset under set -u.
  for t in ${trees[@]+"${trees[@]}"}; do git worktree remove --force "$t" 2> /dev/null || true; done
  if [ -n "$branch" ]; then git branch -D "$branch" > /dev/null 2>&1 || true; fi  # pushed already, or never made
  if [ -s "$work/usage.jsonl" ]; then node "$kit/scripts/lib/usage.js" total "$work/usage.jsonl" || true; fi
  rm -rf "$work"
}
trap cleanup EXIT
fresh() { # a clean worktree of the base commit; leaves the shell inside it
  git -C "$root" worktree add -q --detach "$work/$1" "$base"
  trees+=("$work/$1")
  cd "$work/$1"
}
install() { if [ -n "$INSTALL_CMD" ]; then bash -c "$INSTALL_CMD"; fi; }

kind=bug; stage=""; ref_line=""; prefix=""; work_item=""; report_src=none
case "$src" in
  github)
    labels=$(gh issue view "$id" -R "$GITHUB_REPOSITORY" --json labels -q '.labels[].name')
    has() { printf '%s\n' "$labels" | grep -qxF "$1"; }
    if has factory:feature; then kind=feature; stage=plan; if has factory:plan-approved; then stage=build; fi
    elif has factory:refactor; then kind=refactor; fi
    gh issue view "$id" -R "$GITHUB_REPOSITORY" --comments > "$work/issue.md"
    branch="factory/issue-$id"; ref_line="Fixes #$id"; report_src=github ;;
  jira|ado)
    out=$(node "$kit/scripts/lib/tracker.js" fetch "$src" "$id" "$work/issue.md")
    read -r kind stage <<< "$out"
    [ "$kind" = feature ] || stage=""
    report_src=$src
    if [ "$src" = jira ]; then branch="factory/$id"; ref_line="Jira: $id"; prefix="$id "
    elif [ "$host" = azure ]; then branch="factory/ado-$id"; ref_line="Work item: #$id"; work_item=$id
    else branch="factory/ado-$id"; ref_line="Fixes AB#$id"; fi ;;
  ticket)
    kind=feature; stage=build; id=$(basename "$file" .md)
    cp "$file" "$work/issue.md"; branch="factory/$id"; ref_line="From the approved ticket $id" ;;
  doc) kind=decompose; { echo "# Requirement document: $(basename "$file")"; echo; cat "$file"; } > "$work/issue.md" ;;
  text) kind=decompose; printf '# Requirement\n\n%s\n' "$ref" > "$work/issue.md" ;;
esac
case "$kind" in
  feature) skill=add-feature; phases=plan; if [ "$stage" = build ]; then phases="code review docs"; fi ;;
  refactor) skill=refine-code; phases="plan code review docs" ;;
  decompose) skill=decompose; phases=plan ;;
  *) skill=fix-defect; phases="plan code review docs" ;;
esac
if [ -n "$branch" ] && git show-ref --verify --quiet "refs/heads/$branch"; then
  branch_left="$branch"; branch=""; die "a local branch $branch_left exists from an earlier run; delete it first"
fi
echo "factory: ${src}${id:+ $id}: $kind (${phases// / -> }) with $AGENT; code on $host"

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
# Answers to the agent's questions from an earlier run: part of the ticket now, and kept on it.
if [ -n "${FACTORY_ANSWERS:-}" ]; then
  printf '\n## Answers\n\n%s\n' "$FACTORY_ANSWERS" >> "$work/issue.md"
  printf "Answers to the factory's questions:\n\n%s\n" "$FACTORY_ANSWERS" > "$work/answers.md"
  case "$report_src" in
    github) gh issue comment "$id" -R "$GITHUB_REPOSITORY" --body-file "$work/answers.md" > /dev/null ;;
    jira|ado) node "$kit/scripts/lib/tracker.js" comment "$src" "$id" "$work/answers.md" ;;
  esac
  echo "factory: added your answers to the ticket"
fi
cp "$work/issue.md" .factory/issue.md
if [ "$stage" = build ]; then
  # The approved plan. Only a plan you or the workflow posted counts: anyone can comment on a ticket.
  case "$src" in
    github)
      me=$(gh api user -q .login)
      cid=$(gh api --paginate "repos/$GITHUB_REPOSITORY/issues/$id/comments" \
        --jq ".[] | select((.user.login == \"github-actions[bot]\" or .user.login == \"$me\") and (.body | startswith(\"<!-- factory:plan -->\"))) | .id" | tail -n 1)
      if [ -n "$cid" ]; then gh api "repos/$GITHUB_REPOSITORY/issues/comments/$cid" --jq .body > .factory/plan.md; fi ;;
    jira|ado) node "$kit/scripts/lib/tracker.js" plan "$src" "$id" .factory/plan.md || true ;;
    ticket) cp "$file" .factory/plan.md ;;
  esac
  [ -s .factory/plan.md ] || echo "There is no approved factory plan for this ticket to build. Run the factory on it without factory:plan-approved to get one." > .factory/stop.md
fi
[ "$kind" = decompose ] || install

# Claude may run git reads, the JS tools, Python test runners and the program of your test command.
test_prog=${TEST_CMD%% *}
claude_tools="Skill,Agent,Read,Edit,Write,Glob,Grep,Bash(git status:*),Bash(git diff:*),Bash(git log:*),Bash(git show:*),Bash(git blame:*),Bash(git stash:*),Bash(npm:*),Bash(npx:*),Bash(node:*),Bash(python:*),Bash(python3:*),Bash(pytest:*),Bash($test_prog:*)"
phase() { # name, model, [extra instructions]
  [ -s .factory/stop.md ] && return 0
  case " $phases " in *" $1 "*) ;; *) return 0 ;; esac
  local s="$skill" run="Run only the $1 phase. ${3:-}"
  [ "$1" = review ] && s=review  # the review is its own skill, run by a fresh agent session
  local prompt="Read .factory/kit/plugins/agent-factory/skills/$s/SKILL.md and follow it exactly. The ticket text is in .factory/issue.md. Agent files (merge-reviewer, security-reviewer, ux-reviewer) are in .factory/kit/plugins/agent-factory/agents/: when a step names one, read it and do that review yourself. $run"
  echo "factory: $1 phase on ${2:-default model}"
  # No GitHub token in the agent's environment; it hands off through .factory/ files as in Actions.
  case "$AGENT" in
    opencode) env -u GH_TOKEN -u GITHUB_TOKEN opencode run --model "$2" --agent build --auto "$prompt" ;;
    claude)
      local st=0
      env -u GH_TOKEN -u GITHUB_TOKEN claude -p "Use the $s skill from the agent-factory plugin. The ticket text is in .factory/issue.md. Use the plugin's reviewer subagents where a step names them. $run" \
        --plugin-dir .factory/kit/plugins/agent-factory --permission-mode dontAsk --allowedTools "$claude_tools" \
        --max-turns 80 --no-session-persistence --output-format json ${2:+--model "$2"} > "$work/phase.json" || st=$?
      node "$kit/scripts/lib/usage.js" record "$1" "$work/usage.jsonl" < "$work/phase.json"
      (exit "$st") ;;
    codex) env -u GH_TOKEN -u GITHUB_TOKEN codex exec --full-auto ${2:+-m "$2"} "$prompt" ;;
    antigravity) env -u GH_TOKEN -u GITHUB_TOKEN agy -p "$prompt" ${2:+--model "$2"} --dangerously-skip-permissions --print-timeout 20m ;;
  esac || echo "factory: the $1 phase exited with an error" >&2
  [ "$AGENT" = claude ] || echo "factory: usage $1: not measured for this agent"
}
phase plan "$MODEL_PLAN"
phase code "$MODEL_CODE"
# Independent review; CRITICAL or HIGH findings go back to the builder, a bounded number of times.
if [[ " $phases " == *" review "* ]] && [ ! -s .factory/stop.md ]; then
  max="${FACTORY_MAX_FIX_ROUNDS:-2}"; [[ "$max" =~ ^[0-9]+$ ]] || max=2
  round=0; prev=""
  while :; do
    rm -f .factory/findings.md
    phase review "$MODEL_REVIEW"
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
  done
fi
phase docs "$MODEL_DOCS"
if [ -s .factory/findings.md ] && [ -s .factory/pr-body.md ]; then
  { echo; echo "## Independent review"; echo; cat .factory/findings.md; } >> .factory/pr-body.md
fi

# --- A requirement: approve the breakdown, then create the tickets ---
if [ "$kind" = decompose ]; then
  if [ -s .factory/stop.md ]; then echo "factory: handed back to a person:"; sed 's/^/  | /' .factory/stop.md; exit 0; fi
  [ -s .factory/tickets.md ] || die "the agent wrote no breakdown (.factory/tickets.md)"
  cp .factory/tickets.md "$work/tickets.md"
  mkdir "$work/t"
  awk -v d="$work/t" '/^## Ticket: /{n++; f=sprintf("%s/%02d.md", d, n)} n{print > f}' "$work/tickets.md"
  ls "$work"/t/*.md > /dev/null 2>&1 || die "the breakdown has no '## Ticket:' sections"
  cat "$work/tickets.md"
  if [ "${FACTORY_YES:-}" != 1 ]; then
    question="Create these $(ls "$work"/t/*.md | wc -l | tr -d ' ') tickets$( [ "$tracker" = none ] && echo " as files in factory-tickets/" || echo " in $tracker")?"
    if [ -n "${FACTORY_APPROVE_FILE:-}" ]; then
      # `factory ui`: the page writes y or n into this file when you click.
      echo "factory: waiting for approval: $question"
      until [ -s "$FACTORY_APPROVE_FILE" ]; do sleep 1; done
      answer=$(cat "$FACTORY_APPROVE_FILE")
    else
      { [ -r /dev/tty ] && [ -w /dev/tty ]; } || die "no terminal to ask for approval; set FACTORY_YES=1 to approve without asking"
      printf '\n%s [y/N] ' "$question" > /dev/tty
      read -r answer < /dev/tty
    fi
    case "$answer" in y|Y|yes) ;; *) echo "factory: not approved; nothing was created."; exit 0 ;; esac
  fi
  cd "$root"
  refs=()
  if [ "$tracker" = github ]; then
    gh label create factory:feature -R "$GITHUB_REPOSITORY" --color 1D76DB --force > /dev/null
    gh label create factory:plan-approved -R "$GITHUB_REPOSITORY" --color 0E8A16 --force > /dev/null
  fi
  for t in "$work"/t/*.md; do
    title=$(head -n 1 "$t" | sed 's/^## Ticket: *//')
    # Each ticket is created already approved, with its plan as a comment, so `factory run` builds it.
    case "$tracker" in
      github)
        url=$(gh issue create -R "$GITHUB_REPOSITORY" --title "$title" --body-file "$t" --label factory:feature --label factory:plan-approved)
        n=${url##*/}
        { echo '<!-- factory:plan -->'; cat "$t"; } > "$work/c.md"
        gh issue comment "$n" -R "$GITHUB_REPOSITORY" --body-file "$work/c.md" > /dev/null
        refs+=("$n") ;;
      jira|ado)
        n=$(node "$kit/scripts/lib/tracker.js" create "$tracker" "$title" "$t" factory:feature,factory:plan-approved)
        { echo '(agent-factory plan)'; cat "$t"; } > "$work/c.md"
        node "$kit/scripts/lib/tracker.js" comment "$tracker" "$n" "$work/c.md"
        refs+=("$tracker:$n") ;;
      *)
        slug=$(printf '%s' "$title" | tr 'A-Z' 'a-z' | tr -cs 'a-z0-9' '-' | sed 's/^-*//; s/-*$//' | cut -c1-40)
        mkdir -p factory-tickets
        dest="factory-tickets/$(basename "$t" .md)-$slug.md"
        cp "$t" "$dest"; refs+=("$dest") ;;
    esac
  done
  echo "factory: approved. Build the tickets in order; if one depends on another, merge its PR first:"
  for r in "${refs[@]}"; do echo "  factory run $r"; done
  exit 0
fi

bash "$kit/scripts/package.sh" "$work/out" "$base"

# --- Independent test run, on a clean worktree ---
fresh verify
bash "$kit/scripts/apply.sh" "$work/out"
verdict=skip
if [ ! -s .factory/stop.md ] && [ -s .factory/pr-title.txt ] && [ -n "$(git status --porcelain)" ]; then
  install
  echo "factory: rerunning '$TEST_CMD' on a clean worktree"
  if bash -c "$TEST_CMD" > "$work/test.log" 2>&1; then verdict=pass; else verdict=fail; fi
  tail -n 20 "$work/test.log"
fi
echo "factory: tests: $verdict"

# --- Publish, from another clean worktree, so test leftovers are never committed ---
fresh publish
bash "$kit/scripts/apply.sh" "$work/out"
if [ ! -s .factory/stop.md ] && [ "$verdict" = fail ]; then
  { echo "The agent reported a result, but \`$TEST_CMD\` fails when rerun on a clean checkout, so no pull request was opened. Last lines:"
    echo; tail -n 30 "$work/test.log" | tail -c 3000 | sed 's/^/    /'; } > .factory/stop.md
fi
if [ -s .factory/stop.md ]; then echo "factory: handed back to a person:"; sed 's/^/  | /' .factory/stop.md; fi
FACTORY_MODEL="$MODEL_CODE"
if [ "$MODEL_PLAN" != "$MODEL_CODE" ] || [ "$MODEL_DOCS" != "$MODEL_CODE" ]; then
  FACTORY_MODEL="plan ${MODEL_PLAN:-default}, code ${MODEL_CODE:-default}, docs ${MODEL_DOCS:-default}"
fi
stage_env=""; [ "$stage" = plan ] && stage_env=plan
FACTORY_MODEL="$FACTORY_MODEL" FACTORY_KIND="$kind" FACTORY_STAGE="$stage_env" FACTORY_SOURCE="$report_src" \
  FACTORY_BRANCH="$branch" FACTORY_REF_LINE="$ref_line" FACTORY_TITLE_PREFIX="$prefix" \
  FACTORY_BASE_BRANCH="$default" FACTORY_WORK_ITEM="$work_item" \
  bash "$kit/scripts/finish.sh" "$id"
echo "factory: done."
