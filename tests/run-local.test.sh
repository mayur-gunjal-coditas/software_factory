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
  "pr create"*) while [ $# -gt 0 ]; do [ "$1" = --body-file ] && cp "$2" "$(dirname "$GH_LOG")/pr-body.txt"; shift; done ;;
  "issue create"*) echo "https://github.com/me/repo/issues/$((70 + $(grep -c '^issue create' "$GH_LOG")))" ;;
esac
exit 0
EOF
# Fake OpenCode: does what each phase of a good agent would, and records what it saw.
cat > "$stub/opencode" <<'EOF'
#!/usr/bin/env bash
prompt="${@: -1}"
phase=$(printf '%s' "$prompt" | sed -n 's/.*Run only the \([a-z]*\) phase.*/\1/p')
echo "$phase token=${GH_TOKEN:-none} skill=$(printf '%s' "$prompt" | sed -n 's|.*skills/\([a-z-]*\)/SKILL.md.*|\1|p') plan=$(grep -v '^$' .factory/plan.md 2>/dev/null | tail -n 1) answers=$(grep -q '^## Answers' .factory/issue.md && echo yes)" >> "$AGENT_LOG"
case "$prompt" in *skills/decompose/*)
  printf '# Breakdown: login\n\n## Ticket: Add login\nDepends on: none\n### Acceptance tests\n1. login ok\n\n## Ticket: Add logout\nDepends on: Add login\n' > .factory/tickets.md
  exit 0 ;;
esac
case "$phase" in
  review)
    k=$(grep -c '^review' "$AGENT_LOG"); n=$(echo ${STUB_REVIEWS:-} | cut -d' ' -f"$k")
    if [ -n "$n" ] && [ "$n" -gt 0 ]; then printf 'Blocking: %s\n\n- [HIGH] [security] OTP compared with ==: app.txt:1. Fix: constant time\n' "$n" > .factory/findings.md
    elif [ -n "$n" ]; then printf 'Blocking: 0\n\nNo findings.\n' > .factory/findings.md; fi ;;
  plan) echo "Plan: change app.txt" > .factory/plan.md ;;
  code) echo two > app.txt ;;
  docs) echo "fix: two" > .factory/pr-title.txt; echo "## Defect" > .factory/pr-body.md ;;
esac
EOF
# Fake Claude Code: writes the plan and answers in --output-format json, with usage.
cat > "$stub/claude" <<'EOF2'
#!/usr/bin/env bash
echo "plan claude" >> "$AGENT_LOG"
echo "Plan: change app.txt" > .factory/plan.md
echo '{"type":"result","result":"Plan written","usage":{"input_tokens":1000,"cache_read_input_tokens":500,"output_tokens":20},"total_cost_usd":0.01}'
EOF2
chmod +x "$stub/gh" "$stub/opencode" "$stub/claude"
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
  '[ "$(cut -d" " -f1 "$AGENT_LOG" | tr "\n" " ")" = "plan code review docs " ] && grep -q "skill=fix-defect" "$AGENT_LOG" &&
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
  '[ "$(cut -d" " -f1 "$AGENT_LOG" | tr "\n" " ")" = "code review docs " ] && grep -q "plan=Approved plan text" "$AGENT_LOG" && pushed'

new_repo
STUB_LABELS="factory:feature factory:plan-approved" bash "$runlocal" 5 > /dev/null 2>&1
check "approved feature without a plan comment -> no agent run, needs-human" \
  '[ ! -s "$AGENT_LOG" ] && grep -q "add-label factory:needs-human" "$GH_LOG" && ! pushed'

new_repo
git branch factory/issue-5
if bash "$runlocal" 5 > /dev/null 2>&1; then status=0; else status=$?; fi
check "leftover local branch -> refuses before claiming, and keeps your branch" \
  '[ "$status" != 0 ] && ! grep -q "issue edit" "$GH_LOG" && git show-ref --verify --quiet refs/heads/factory/issue-5'

new_repo
echo n > "$t/answer"
FACTORY_TRACKER=none FACTORY_APPROVE_FILE="$t/answer" bash "$runlocal" "add login and logout" > "$t/out" 2>&1
check "factory ui says no -> asks through the file, nothing created" \
  'grep -q "factory: waiting for approval: Create these 2 tickets" "$t/out" && grep -q "not approved" "$t/out" && [ ! -d factory-tickets ]'
: > "$GH_LOG"; : > "$AGENT_LOG"
FACTORY_APPROVE_PLAN=1 bash "$runlocal" 5 > /dev/null 2>&1
check "factory approve -> labels the plan approved, runs no agent" \
  'grep -q "issue edit 5.*--add-label factory:plan-approved --remove-label factory:plan-review" "$GH_LOG" && [ ! -s "$AGENT_LOG" ]'

new_repo
FACTORY_TRACKER=none FACTORY_YES=1 bash "$runlocal" "add login and logout" > /dev/null 2>&1
check "a sentence, no ticket system -> decompose skill, two ticket files, no code run, nothing pushed" \
  'grep -q "skill=decompose" "$AGENT_LOG" && [ -f factory-tickets/01-add-login.md ] && [ -f factory-tickets/02-add-logout.md ] &&
   [ "$(wc -l < "$AGENT_LOG")" -eq 1 ] && ! git ls-remote origin | grep -q factory/'

ticket=factory-tickets/01-add-login.md
: > "$AGENT_LOG"; : > "$GH_LOG"
FACTORY_TRACKER=none FACTORY_TEST_CMD=true bash "$runlocal" "$ticket" > /dev/null 2>&1
check "approved ticket file -> built from it (code, docs), PR opened, no issue touched" \
  '[ "$(cut -d" " -f1 "$AGENT_LOG" | tr "\n" " ")" = "code review docs " ] && grep -q "plan=1. login ok" "$AGENT_LOG" &&
   git ls-remote --exit-code origin factory/01-add-login > /dev/null && grep -q "pr create" "$GH_LOG" && ! grep -q "issue edit" "$GH_LOG"'

new_repo
FACTORY_YES=1 bash "$runlocal" docs-spec.md > /dev/null 2>&1 && status=0 || status=$?
check "missing requirement file -> clear error, nothing run" '[ "$status" != 0 ] && [ ! -s "$AGENT_LOG" ]'
echo "Users need login." > spec.md
FACTORY_YES=1 bash "$runlocal" spec.md > /dev/null 2>&1
check "requirement document, GitHub tickets -> two issues created approved, each with its plan comment" \
  '[ "$(grep -c "^issue create" "$GH_LOG")" = 2 ] && grep -q "issue create.*--label factory:plan-approved" "$GH_LOG" &&
   grep -q "^issue comment 71" "$GH_LOG" && grep -q "^issue comment 72" "$GH_LOG"'

new_repo
STUB_REVIEWS="1 0" FACTORY_TEST_CMD=true bash "$runlocal" 5 > "$t/out" 2>&1
check "review finds a HIGH -> back to the builder once, then PR with the review in its body" \
  '[ "$(cut -d" " -f1 "$AGENT_LOG" | tr "\n" " ")" = "plan code review code review docs " ] && pushed &&
   grep -q "fixing review findings (round 1 of 2)" "$t/out" && grep -q "Independent review" "$t/pr-body.txt"'

new_repo
STUB_REVIEWS="1 1 1" FACTORY_TEST_CMD=true bash "$runlocal" 5 > "$t/out" 2>&1
check "same HIGH finding after a fix round -> stops early, needs-human, nothing pushed" \
  '[ "$(grep -c "^code" "$AGENT_LOG")" = 2 ] && ! grep -q "^docs" "$AGENT_LOG" && ! pushed &&
   grep -q "add-label factory:needs-human" "$GH_LOG" && grep -q "handed back to a person" "$t/out"'

new_repo
FACTORY_ANSWERS="Limit is 3 resends per 10 minutes" FACTORY_TEST_CMD=true bash "$runlocal" 5 > /dev/null 2>&1
check "answers -> posted on the ticket and given to the agent" \
  'grep -q "^issue comment 5" "$GH_LOG" && grep -q "answers=yes" "$AGENT_LOG"'

new_repo
STUB_LABELS="factory:feature" FACTORY_AGENT=claude bash "$runlocal" 5 > "$t/out" 2>&1
check "claude -> usage per phase and a run total, from its JSON output" \
  'grep -q "factory: usage plan: 1,500 in, 20 out, \$0.0100" "$t/out" && grep -q "factory: usage total: 1,500 in" "$t/out" &&
   grep -q "Plan written" "$t/out"'

new_repo
printf 'FACTORY_TEST_CMD=grep -q two app.txt && touch from-config\nGH_TOKEN=stolen\nFACTORY_X=$(touch pwned)\n' > .agent-factory.env
git add .agent-factory.env; git commit -q -m cfg; git push -q origin main
bash "$runlocal" 5 > /dev/null 2>&1
check "repo config file -> settings used, never run as shell, cannot set tokens" \
  'pushed && [ ! -e pwned ] && ! grep -q "token=stolen" "$AGENT_LOG"'

# Jira, through a fake Jira server.
new_repo
port_file="$t/port"
node -e '
  const http = require("http"); const fs = require("fs");
  const s = http.createServer((q, r) => { let b = ""; q.on("data", c => b += c); q.on("end", () => {
    fs.appendFileSync(process.argv[2], q.method + " " + q.url + " " + b + "\n");
    r.setHeader("Content-Type", "application/json");
    r.end(q.method === "GET" ? JSON.stringify({ fields: { summary: "Crash", description: "boom", issuetype: { name: "Bug" }, labels: [], comment: { comments: [] } } }) : "{}");
  }); });
  s.listen(0, "127.0.0.1", () => fs.writeFileSync(process.argv[1], String(s.address().port)));
  setTimeout(() => process.exit(0), 60000);
' "$port_file" "$t/jira.log" &
jira_pid=$!
for _ in $(seq 50); do [ -s "$port_file" ] && break; sleep 0.1; done
FACTORY_JIRA_URL="http://127.0.0.1:$(cat "$port_file")" JIRA_EMAIL=me@x.io JIRA_API_TOKEN=t FACTORY_TEST_CMD=true \
  bash "$runlocal" PROJ-7 > /dev/null 2>&1
kill "$jira_pid" 2> /dev/null || true
check "Jira ticket -> fix-defect, branch factory/PROJ-7, title starts with the key, Jira labelled and given the PR link" \
  'grep -q "skill=fix-defect" "$AGENT_LOG" && git ls-remote --exit-code origin factory/PROJ-7 > /dev/null &&
   grep -q "pr create.*--title PROJ-7 fix: two" "$GH_LOG" && grep -q "PUT /rest/api/2/issue/PROJ-7 .*factory:in-progress" "$t/jira.log" &&
   grep -q "PUT /rest/api/2/issue/PROJ-7 .*factory:verify" "$t/jira.log" && grep -q "POST /rest/api/2/issue/PROJ-7/comment .*Pull request" "$t/jira.log" &&
   ! grep -q "issue edit" "$GH_LOG"'

echo "init.sh"
new_repo
echo '{}' > package.json; echo '{}' > package-lock.json
HOME="$t/home" FACTORY_YES=1 OPENROUTER_API_KEY=sk-test bash "$root/scripts/init.sh" > /dev/null 2>&1
check "init -> team settings guessed from the repo, no secret in the repo file" \
  'grep -qx "FACTORY_AGENT=opencode" .agent-factory.env && grep -qx "FACTORY_TEST_CMD=npm test" .agent-factory.env &&
   grep -qx "FACTORY_INSTALL_CMD=npm ci --ignore-scripts" .agent-factory.env && ! grep -q sk-test .agent-factory.env'
check "init -> key saved in your credentials file only" 'grep -qx "OPENROUTER_API_KEY=sk-test" "$t/home/.agent-factory/credentials"'
HOME="$t/home" FACTORY_YES=1 FACTORY_TEST_CMD="npm run test:unit" bash "$root/scripts/init.sh" > /dev/null 2>&1
check "init again -> changes one setting, keeps the saved key" \
  'grep -qx "FACTORY_TEST_CMD=npm run test:unit" .agent-factory.env && grep -qx "OPENROUTER_API_KEY=sk-test" "$t/home/.agent-factory/credentials"'

[ "$fails" -eq 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
