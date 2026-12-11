#!/usr/bin/env bash
# Runs the factory for one issue from your terminal, the same way the GitHub Actions workflow does:
# claim, agent phases, independent test run, then a PR or a hand-off to a human.
# Usage: run-local.sh <issue-number>    Run from inside the target repo, with `gh` signed in.
# Config: the same FACTORY_* variables as the workflow, as environment variables:
#   FACTORY_AGENT (opencode | claude | codex | antigravity), FACTORY_MODEL, FACTORY_MODEL_BIG/_CODE/_SMALL,
#   FACTORY_TEST_CMD (default: npm test), FACTORY_INSTALL_CMD (default: npm ci --ignore-scripts if
#   package-lock.json exists), and the agent's API key (e.g. OPENROUTER_API_KEY).
# Each stage runs in its own throwaway git worktree, so your checkout is never touched and test
# leftovers never reach the commit. Unlike the workflow, the agent runs on YOUR machine as you:
# it can reach your files and your gh login. Only run it on issues whose text you trust.
set -euo pipefail

issue="${1:?usage: run-local.sh <issue-number>}"
kit=$(cd "$(dirname "$0")/.." && pwd)
root=$(git rev-parse --show-toplevel)
cd "$root"
export GITHUB_REPOSITORY="${GITHUB_REPOSITORY:-$(gh repo view --json nameWithOwner -q .nameWithOwner)}"
repo="$GITHUB_REPOSITORY"
export AGENT="${FACTORY_AGENT:-opencode}"
MODEL_PLAN="${FACTORY_MODEL_BIG:-${FACTORY_MODEL:-}}"
MODEL_CODE="${FACTORY_MODEL_CODE:-${FACTORY_MODEL:-}}"
MODEL_DOCS="${FACTORY_MODEL_SMALL:-${FACTORY_MODEL:-}}"
TEST_CMD="${FACTORY_TEST_CMD:-npm test}"
INSTALL_CMD="${FACTORY_INSTALL_CMD-}"
if [ -z "${FACTORY_INSTALL_CMD+x}" ] && [ -f package-lock.json ]; then INSTALL_CMD="npm ci --ignore-scripts"; fi

die() { echo "run-local: $*" >&2; exit 1; }
case "$AGENT" in opencode|claude|codex|antigravity) ;; *) die "FACTORY_AGENT must be opencode, claude, codex or antigravity, not '$AGENT'" ;; esac
cli="$AGENT"; [ "$AGENT" = antigravity ] && cli=agy
command -v "$cli" > /dev/null || die "the $cli CLI is not installed"
if [ "$AGENT" = opencode ] && { [ -z "$MODEL_PLAN" ] || [ -z "$MODEL_CODE" ] || [ -z "$MODEL_DOCS" ]; }; then
  die "OpenCode needs FACTORY_MODEL (or all three FACTORY_MODEL_BIG/_CODE/_SMALL), e.g. openrouter/deepseek/deepseek-v4.1-flash-1017"
fi
branch="factory/issue-$issue"
if git show-ref --verify --quiet "refs/heads/$branch"; then die "a local branch $branch exists from an earlier run; delete it first"; fi

# The same choice the workflow makes from the issue's labels.
labels=$(gh issue view "$issue" -R "$repo" --json labels -q '.labels[].name')
has() { printf '%s\n' "$labels" | grep -qxF "$1"; }
kind=bug; skill=fix-defect; phases="plan code docs"; stage=""
if has factory:feature; then
  kind=feature; skill=add-feature; stage=plan; phases=plan
  if has factory:plan-approved; then stage=build; phases="code docs"; fi
elif has factory:refactor; then
  kind=refactor; skill=refine-code
fi
echo "run-local: issue #$issue in $repo: $kind (${phases// / -> }) with $AGENT"

# Start from the default branch as it is on GitHub, as the workflow does.
default=$(gh repo view "$repo" --json defaultBranchRef -q .defaultBranchRef.name)
git fetch -q origin "$default"
base=$(git rev-parse FETCH_HEAD)

work=$(mktemp -d)
trees=()
cleanup() {
  cd "$root"
  # ${trees[@]+...}: bash 3.2 (macOS) treats an empty array as unset under set -u.
  for t in ${trees[@]+"${trees[@]}"}; do git worktree remove --force "$t" 2> /dev/null || true; done
  git branch -D "$branch" > /dev/null 2>&1 || true  # pushed already, or never made
  rm -rf "$work"
}
trap cleanup EXIT
fresh() { # a clean worktree of the base commit; leaves the shell inside it
  git -C "$root" worktree add -q --detach "$work/$1" "$base"
  trees+=("$work/$1")
  cd "$work/$1"
}
install() { if [ -n "$INSTALL_CMD" ]; then bash -c "$INSTALL_CMD"; fi; }

bash "$kit/scripts/claim.sh" "$issue"

# --- The agent's worktree ---
fresh agent
mkdir -p .factory/kit
cp -R "$kit/plugins" .factory/kit/
exclude=$(git rev-parse --git-path info/exclude); mkdir -p "$(dirname "$exclude")"
grep -qxF '.factory/' "$exclude" 2> /dev/null || echo '.factory/' >> "$exclude"
gh issue view "$issue" -R "$repo" --comments > .factory/issue.md
if [ "$stage" = build ]; then
  # The approved plan: the newest plan comment posted by the workflow, or by you from run-local.
  me=$(gh api user -q .login)
  id=$(gh api --paginate "repos/$repo/issues/$issue/comments" \
    --jq ".[] | select((.user.login == \"github-actions[bot]\" or .user.login == \"$me\") and (.body | startswith(\"<!-- factory:plan -->\"))) | .id" | tail -n 1)
  if [ -n "$id" ]; then
    gh api "repos/$repo/issues/comments/$id" --jq .body > .factory/plan.md
  else
    echo "There is no factory plan on this issue to build. Label it factory:backlog to get one." > .factory/stop.md
  fi
fi
install

prompt="Read .factory/kit/plugins/agent-factory/skills/$skill/SKILL.md and follow it exactly for GitHub issue #$issue. The issue text is in .factory/issue.md. For the review step, read .factory/kit/plugins/agent-factory/agents/merge-reviewer.md and do that review yourself."
phase() { # name, model
  [ -s .factory/stop.md ] && return 0
  case " $phases " in *" $1 "*) ;; *) return 0 ;; esac
  echo "run-local: $1 phase on ${2:-default model}"
  # No GitHub token in the agent's environment; it hands off through .factory/ files as in Actions.
  case "$AGENT" in
    opencode) env -u GH_TOKEN -u GITHUB_TOKEN opencode run --model "$2" --agent build --auto "$prompt Run only the $1 phase." ;;
    claude) env -u GH_TOKEN -u GITHUB_TOKEN claude -p "Use the $skill skill from the agent-factory plugin for GitHub issue #$issue. The issue text is in .factory/issue.md. For the review step, use the merge-reviewer subagent. Run only the $1 phase." \
        --plugin-dir .factory/kit/plugins/agent-factory --permission-mode dontAsk \
        --allowedTools "Skill,Agent,Read,Edit,Write,Glob,Grep,Bash(git status:*),Bash(git diff:*),Bash(git log:*),Bash(git show:*),Bash(git blame:*),Bash(git stash:*),Bash(npm:*),Bash(npx:*),Bash(node:*)" \
        --max-turns 80 --no-session-persistence ${2:+--model "$2"} ;;
    codex) env -u GH_TOKEN -u GITHUB_TOKEN codex exec --full-auto ${2:+-m "$2"} "$prompt Run only the $1 phase." ;;
    antigravity) env -u GH_TOKEN -u GITHUB_TOKEN agy -p "$prompt Run only the $1 phase." ${2:+--model "$2"} --dangerously-skip-permissions --print-timeout 20m ;;
  esac || echo "run-local: the $1 phase exited with an error" >&2
}
phase plan "$MODEL_PLAN"; phase code "$MODEL_CODE"; phase docs "$MODEL_DOCS"
bash "$kit/scripts/package.sh" "$work/out" "$base"

# --- Independent test run, on a clean worktree ---
fresh verify
bash "$kit/scripts/apply.sh" "$work/out"
verdict=skip
if [ ! -s .factory/stop.md ] && [ -s .factory/pr-title.txt ] && [ -n "$(git status --porcelain)" ]; then
  install
  echo "run-local: rerunning '$TEST_CMD' on a clean worktree"
  if bash -c "$TEST_CMD" > "$work/test.log" 2>&1; then verdict=pass; else verdict=fail; fi
  tail -n 20 "$work/test.log"
fi

# --- Publish, from another clean worktree, so test leftovers are never committed ---
fresh publish
bash "$kit/scripts/apply.sh" "$work/out"
if [ ! -s .factory/stop.md ] && [ "$verdict" = fail ]; then
  { echo "The agent reported a result, but \`$TEST_CMD\` fails when rerun on a clean checkout, so no pull request was opened. Last lines:"
    echo; tail -n 30 "$work/test.log" | tail -c 3000 | sed 's/^/    /'; } > .factory/stop.md
fi
FACTORY_MODEL="$MODEL_CODE"
if [ "$MODEL_PLAN" != "$MODEL_CODE" ] || [ "$MODEL_DOCS" != "$MODEL_CODE" ]; then
  FACTORY_MODEL="plan ${MODEL_PLAN:-default}, code ${MODEL_CODE:-default}, docs ${MODEL_DOCS:-default}"
fi
stage_env=""; [ "$stage" = plan ] && stage_env=plan
FACTORY_MODEL="$FACTORY_MODEL" FACTORY_KIND="$kind" FACTORY_STAGE="$stage_env" \
  bash "$kit/scripts/finish.sh" "$issue"
echo "run-local: done. See issue #$issue."
