#!/usr/bin/env bash
# Tests scripts/run-local.sh end to end with a fake `gh`, a fake agent and a local bare remote.
# Never calls GitHub or a model. Usage: bash tests/run-local.test.sh
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
runlocal="$root/scripts/run-local.sh"
fails=0
check() { # name, condition
  if eval "$2"; then echo "  ok   $1"; else echo "  FAIL $1"; fails=$((fails + 1)); fi
}

stub=$(mktemp -d)
# Fake gh: logs every call; answers the queries run-local.sh makes.
cat > "$stub/gh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
case "$*" in
  "issue view "*"--json labels"*) printf '%s\n' $STUB_LABELS ;;
  "issue view "*"--comments"*) echo "issue text" ;;
  "repo view "*defaultBranchRef*) echo main ;;
  "api user"*) echo me ;;
  "api --paginate"*) [ -n "${STUB_PLAN_ID:-}" ] && echo "$STUB_PLAN_ID" ;;
  "api repos/"*"/comments/"*) printf '<!-- factory:plan -->\nApproved plan text\n' ;;
esac
exit 0
EOF
# Fake OpenCode: does what each phase of a good agent would, and records what it saw.
cat > "$stub/opencode" <<'EOF'
#!/usr/bin/env bash
prompt="${@: -1}"
phase=$(printf '%s' "$prompt" | sed -n 's/.*Run only the \([a-z]*\) phase.*/\1/p')
echo "$phase token=${GH_TOKEN:-none} skill=$(printf '%s' "$prompt" | sed -n 's|.*skills/\([a-z-]*\)/SKILL.md.*|\1|p') plan=$(tail -n 1 .factory/plan.md 2>/dev/null)" >> "$AGENT_LOG"
case "$phase" in
  plan) echo "Plan: change app.txt" > .factory/plan.md ;;
  code) echo two > app.txt ;;
  docs) echo "fix: two" > .factory/pr-title.txt; echo "## Defect" > .factory/pr-body.md ;;
esac
EOF
chmod +x "$stub/gh" "$stub/opencode"
export PATH="$stub:$PATH" GITHUB_REPOSITORY=me/repo FACTORY_MODEL=openrouter/x/y GH_TOKEN=dummy-token
unset GITHUB_RUN_ID

# A repo with a bare origin, as the developer's checkout; leaves the shell inside it.
new_repo() {
  t=$(mktemp -d)
  git init -q -b main --bare "$t/origin.git"
  git init -q -b main "$t/work"; cd "$t/work"
  git config user.name t; git config user.email t@t; git config core.autocrlf false
  echo one > app.txt; git add app.txt; git commit -q -m init
  git remote add origin "$t/origin.git"; git push -q origin main
  export GH_LOG="$t/gh.log" AGENT_LOG="$t/agent.log" STUB_LABELS="" STUB_PLAN_ID=""
  : > "$GH_LOG"; : > "$AGENT_LOG"
}
pushed() { git ls-remote --exit-code origin factory/issue-5 > /dev/null; }
remote() { git --git-dir="$t/origin.git" "$@"; }

echo "run-local.sh"

new_repo
FACTORY_TEST_CMD='grep -q two app.txt && touch leftover.log' bash "$runlocal" 5 > /dev/null 2>&1
check "bug -> three phases with fix-defect, PR opened, labelled verify" \
  '[ "$(cut -d" " -f1 "$AGENT_LOG" | tr "\n" " ")" = "plan code docs " ] && grep -q "skill=fix-defect" "$AGENT_LOG" &&
   pushed && grep -q "pr create" "$GH_LOG" && grep -q "add-label factory:verify" "$GH_LOG"'
check "bug -> pushed commit has the change but not the test leftovers" \
  '[ "$(remote show factory/issue-5:app.txt)" = two ] && ! remote ls-tree -r --name-only factory/issue-5 | grep -q leftover'
check "bug -> your checkout untouched, no worktree or local branch left" \
  '[ "$(cat app.txt)" = one ] && [ -z "$(git status --porcelain)" ] && [ "$(git worktree list | wc -l)" -eq 1 ] &&
   ! git show-ref --verify --quiet refs/heads/factory/issue-5'
check "agent never sees GH_TOKEN" '! grep -q "token=dummy" "$AGENT_LOG"'

new_repo
FACTORY_TEST_CMD='false' bash "$runlocal" 5 > /dev/null 2>&1
check "tests fail on the clean worktree -> needs-human, nothing pushed" \
  'grep -q "add-label factory:needs-human" "$GH_LOG" && ! pushed'

new_repo
STUB_LABELS="factory:refactor" FACTORY_TEST_CMD=true bash "$runlocal" 5 > /dev/null 2>&1
check "refactor label -> refine-code skill" 'grep -q "skill=refine-code" "$AGENT_LOG" && pushed'

new_repo
STUB_LABELS="factory:feature" bash "$runlocal" 5 > /dev/null 2>&1
check "feature -> plan phase only, plan posted, plan-review, nothing pushed" \
  '[ "$(cut -d" " -f1 "$AGENT_LOG")" = plan ] && grep -q "skill=add-feature" "$AGENT_LOG" &&
   grep -q "add-label factory:plan-review" "$GH_LOG" && ! pushed'

new_repo
STUB_LABELS="factory:feature factory:plan-approved" STUB_PLAN_ID=42 FACTORY_TEST_CMD=true bash "$runlocal" 5 > /dev/null 2>&1
check "approved feature -> code and docs from the approved plan, PR opened" \
  '[ "$(cut -d" " -f1 "$AGENT_LOG" | tr "\n" " ")" = "code docs " ] && grep -q "plan=Approved plan text" "$AGENT_LOG" && pushed'

new_repo
STUB_LABELS="factory:feature factory:plan-approved" bash "$runlocal" 5 > /dev/null 2>&1
check "approved feature without a plan comment -> no agent run, needs-human" \
  '[ ! -s "$AGENT_LOG" ] && grep -q "add-label factory:needs-human" "$GH_LOG" && ! pushed'

new_repo
git branch factory/issue-5
if bash "$runlocal" 5 > /dev/null 2>&1; then status=0; else status=$?; fi
check "leftover local branch -> refuses before claiming" '[ "$status" != 0 ] && [ ! -s "$GH_LOG" ]'

[ "$fails" -eq 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
