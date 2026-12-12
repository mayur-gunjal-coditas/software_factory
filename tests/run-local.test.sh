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
  "pr create"*) while [ $# -gt 0 ]; do [ "$1" = --body-file ] && cp "$2" "$(dirname "$GH_LOG")/pr-body.txt"; shift; done
    echo "https://github.com/me/repo/pull/7" ;;
esac
exit 0
EOF
# Fake OpenCode: does what each phase of a good agent would, and records what it saw.
cat > "$stub/opencode" <<'EOF'
#!/usr/bin/env bash
prompt="${@: -1}"
phase=$(printf '%s' "$prompt" | sed -n 's/.*Run only the \([a-z]*\) phase.*/\1/p')
echo "model=$3 cfg=${OPENCODE_CONFIG_CONTENT-unset} key=${FACTORY_LLM_API_KEY-unset}" >> "$AGENT_LOG.oc"
echo "$phase token=${GH_TOKEN:-none} skill=$(printf '%s' "$prompt" | grep -o 'skills/[a-z-]*/SKILL.md' | head -n 1 | sed 's|skills/\(.*\)/SKILL.md|\1|') ui=$(printf '%s' "$prompt" | grep -q 'UI kit is at' && [ -f .factory/ui-kit/agents/rules.md ] && echo yes)$([ -e .factory/ui-kit/agents/huge.md ] && echo BIG) plan=$(grep -v '^$' .factory/plan.md 2>/dev/null | tail -n 1) answers=$(grep -q '^## Answers' .factory/issue.md && echo yes) change=$(grep -q '^## Change request' .factory/issue.md && echo yes)" >> "$AGENT_LOG"
# STUB_CHANGE_AT=code: a person changes the ticket from factory ui while that phase runs (once).
if [ "$phase" = "${STUB_CHANGE_AT:-}" ] && [ ! -e "$AGENT_LOG.changed" ]; then echo "Also cap resends at 5" > "$FACTORY_CHANGE_FILE"; touch "$AGENT_LOG.changed"; fi
grep -q "rate limit" .factory/issue.md && echo "saw-requirement" >> "$AGENT_LOG"
case "$phase" in
  review)
    k=$(grep -c '^review' "$AGENT_LOG"); n=$(echo ${STUB_REVIEWS:-} | cut -d' ' -f"$k")
    if [ -n "$n" ] && [ "$n" -gt 0 ]; then printf 'Blocking: %s\n\n- [HIGH] [security] OTP compared with ==: app.txt:1. Fix: constant time\n' "$n" > .factory/findings.md
    elif [ -n "$n" ]; then printf 'Blocking: 0\n\nNo findings.\n' > .factory/findings.md; fi ;;
  plan) echo "Plan: change app.txt" > .factory/plan.md ;;
  code) echo two > app.txt
    if [ -n "${STUB_UI:-}" ]; then  # a screen file: the first code run breaks a kit rule, the fix round repairs it
      mkdir -p src; if [ "$(grep -c '^code' "$AGENT_LOG")" -le 1 ]; then echo '<Button className="x" />' > src/App.tsx; else echo '<Button />' > src/App.tsx; fi
    fi ;;
  docs) echo "fix: two" > .factory/pr-title.txt; echo "## Defect" > .factory/pr-body.md ;;
esac
EOF
# Fake Claude Code: writes the plan and answers in --output-format json, with usage.
cat > "$stub/claude" <<'EOF2'
#!/usr/bin/env bash
if [ "${ANTHROPIC_API_KEY-unset}" = bad ]; then echo '{"type":"result","is_error":true,"result":"Invalid API key · Fix external API key"}'; exit 1; fi
echo "plan claude key=${ANTHROPIC_API_KEY-unset} base=${ANTHROPIC_BASE_URL-unset} model=$(printf '%s\n' "$@" | grep -A1 '^--model$' | tail -n 1)" >> "$AGENT_LOG"
echo "Plan: change app.txt" > .factory/plan.md
echo '{"type":"result","result":"Plan written","usage":{"input_tokens":1000,"cache_read_input_tokens":500,"output_tokens":20},"total_cost_usd":0.01}'
EOF2
# Fake container tools: docker is installed but its daemon is down; podman works and logs its calls.
printf '#!/usr/bin/env bash\nexit 1\n' > "$stub/docker"
cat > "$stub/podman" <<'EOF3'
#!/usr/bin/env bash
echo "$1 $2" >> "$CT_LOG"
exit 0
EOF3
chmod +x "$stub/gh" "$stub/opencode" "$stub/claude" "$stub/docker" "$stub/podman"
# No terminal here: plans are approved automatically unless a test answers through FACTORY_APPROVE_FILE.
export PATH="$stub:$PATH" GITHUB_REPOSITORY=me/repo FACTORY_MODEL=openrouter/x/y GH_TOKEN=dummy-token FACTORY_YES=1
export FACTORY_HOME="$(mktemp -d)"  # the log trail goes here, not to your own ~/.agent-factory
unset GITHUB_RUN_ID

# A repo with a bare origin, as the developer's checkout; leaves the shell inside it.
new_repo() {
  t=$(mktemp -d)
  git init -q -b main --bare "$t/origin.git"
  git init -q -b main "$t/work"; cd "$t/work"
  git config user.name t; git config user.email t@t; git config core.autocrlf false
  echo one > app.txt; git add app.txt; git commit -q -m init
  git remote add origin "$t/origin.git"; git push -q origin main
  export GH_LOG="$t/gh.log" AGENT_LOG="$t/agent.log" STUB_LABELS=""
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
FACTORY_TEST_CMD='false' bash "$runlocal" 5 > "$t/out" 2>&1
check "tests fail on the clean worktree -> needs-human, nothing pushed, work kept for a retry" \
  'grep -q "add-label factory:needs-human" "$GH_LOG" && ! pushed && grep -q "factory: kept for retry: plan code review docs" "$t/out"'
new_repo
FACTORY_SETUP_CMD="echo s >> $t/steps" FACTORY_CHECK_CMD="echo c >> $t/steps" FACTORY_TEST_CMD="echo t >> $t/steps" FACTORY_E2E_CMD='false' \
  bash "$runlocal" 5 > "$t/out" 2>&1
check "setup runs for the agent and again on the clean copy, then types/build, then tests, then browser tests" \
  '[ "$(tr -d "\n" < "$t/steps")" = ssct ] && grep -q "running .false." "$t/out"'
check "a failing browser test -> needs-human, nothing pushed" 'grep -q "add-label factory:needs-human" "$GH_LOG" && ! pushed'

new_repo
export CT_LOG="$t/ct.log"; : > "$CT_LOG"
FACTORY_DB=postgres FACTORY_TEST_CMD='test -n "$DATABASE_URL"' bash "$runlocal" 5 > "$t/out" 2>&1
check "FACTORY_DB=postgres -> docker is down, so podman runs two databases (agent, verify); DATABASE_URL reaches the tests; both removed; PR opened" \
  'pushed && [ "$(grep -c "^run " "$CT_LOG")" -eq 2 ] && [ "$(grep -c "^rm -f" "$CT_LOG")" -ge 2 ] && ! grep -q "could not start" "$t/out"'
new_repo
FACTORY_HEARTBEAT_URL="http://127.0.0.1:1/beat" FACTORY_TEST_CMD=true bash "$runlocal" 5 > "$t/out" 2>&1
check "heartbeat URL that cannot be reached -> the failure is shown in the log, the run still opens its PR" \
  'pushed && grep -q "factory: heartbeat pipeline plan working -> FAILED" "$t/out"'
# Someone fixes main meanwhile; the retry reruns only the tests, on the latest main.
git clone -q "$t/origin.git" "$t/other" && (cd "$t/other" && git config user.email t@t && git config user.name t && git config core.autocrlf false &&
  echo fixed > main-fix.txt && git add main-fix.txt && git commit -q -m fix && git push -q origin main)
: > "$AGENT_LOG"; : > "$GH_LOG"
FACTORY_TEST_CMD='true' bash "$runlocal" --from tests 5 > "$t/out" 2>&1
check "retry from tests -> no agent run, kept work on the latest main, PR opened, nothing left to retry" \
  '[ ! -s "$AGENT_LOG" ] && pushed && [ "$(remote show factory/issue-5:app.txt)" = two ] && [ "$(remote show factory/issue-5:main-fix.txt)" = fixed ] &&
   grep -q "retry from tests" "$t/out" && ! grep -q "kept for retry" "$t/out" && [ ! -d .git/factory-retry/factory_issue-5 ]'
bash "$runlocal" --from tests 5 > "$t/out" 2>&1 && status=0 || status=$?
check "retry with nothing kept -> clear error" '[ "$status" != 0 ] && grep -q "nothing kept to retry from tests" "$t/out"'

new_repo
STUB_REVIEWS="1 1 1" FACTORY_TEST_CMD=true bash "$runlocal" 5 > "$t/out" 2>&1
: > "$AGENT_LOG"
STUB_REVIEWS="0" FACTORY_TEST_CMD=true bash "$runlocal" --from review 5 > "$t/out" 2>&1
check "review blocked, retry from review -> builder not rerun, plan and code kept, PR opened" \
  '[ "$(cut -d" " -f1 "$AGENT_LOG" | tr "\n" " ")" = "review docs " ] && grep -q "^review.*plan=Plan: change app.txt" "$AGENT_LOG" &&
   pushed && [ "$(remote show factory/issue-5:app.txt)" = two ]'

new_repo
STUB_CHANGE_AT=code FACTORY_CHANGE_FILE="$t/change" FACTORY_TEST_CMD=true bash "$runlocal" 5 > "$t/out" 2>&1
check "change sent mid-run -> taken after the step, plan revised, code updated with it, then review and docs, PR opened" \
  '[ "$(cut -d" " -f1 "$AGENT_LOG" | tr "\n" " ")" = "plan code plan code review docs " ] &&
   [ "$(grep "^code" "$AGENT_LOG" | sed -n 2p | grep -c "change=yes")" = 1 ] && grep -q "revising the plan with change request 1" "$t/out" &&
   grep -q "Also cap resends at 5" "$t/out" && [ ! -e "$t/change" ] && pushed'

new_repo
STUB_LABELS="factory:refactor" FACTORY_TEST_CMD=true bash "$runlocal" 5 > /dev/null 2>&1
check "refactor label -> refine-code skill" 'grep -q "skill=refine-code" "$AGENT_LOG" && pushed'

new_repo
STUB_LABELS="factory:feature" FACTORY_TEST_CMD=true bash "$runlocal" 5 > /dev/null 2>&1
check "feature -> add-feature, all phases in one run, plan never posted on the ticket, PR opened" \
  '[ "$(cut -d" " -f1 "$AGENT_LOG" | tr "\n" " ")" = "plan code review docs " ] && grep -q "skill=add-feature" "$AGENT_LOG" &&
   ! grep -q "^issue comment" "$GH_LOG" && ! grep -q "add-label factory:plan-review" "$GH_LOG" && pushed'

new_repo
echo approve > "$t/answer"
FACTORY_YES= FACTORY_APPROVE_FILE="$t/answer" FACTORY_TEST_CMD=true bash "$runlocal" 5 > "$t/out" 2>&1
check "approval file says approve -> shows the plan, waits, then builds" \
  'grep -q "factory: waiting for approval: plan" "$t/out" && grep -q "  | Plan: change app.txt" "$t/out" &&
   grep -q "factory: plan approved" "$t/out" && pushed && [ ! -e "$t/answer" ]'

new_repo
printf 'answer\nLimit is 3 resends per 10 minutes\n' > "$t/answer"
( for _ in $(seq 300); do [ -e "$t/answer" ] || { echo approve > "$t/answer"; exit 0; }; sleep 0.1; done ) &
FACTORY_YES= FACTORY_APPROVE_FILE="$t/answer" FACTORY_TEST_CMD=true bash "$runlocal" 5 > "$t/out" 2>&1
wait
check "answers -> added to the ticket, plan rewritten and shown again, then approved and built" \
  '[ "$(cut -d" " -f1 "$AGENT_LOG" | tr "\n" " ")" = "plan plan code review docs " ] &&
   [ "$(grep "^plan" "$AGENT_LOG" | sed -n 2p | grep -c "answers=yes")" = 1 ] &&
   [ "$(grep -c "factory: waiting for approval: plan" "$t/out")" = 2 ] && grep -q "revising the plan" "$t/out" &&
   ! grep -q "^issue comment" "$GH_LOG" && pushed'

new_repo
echo reject > "$t/answer"
FACTORY_YES= FACTORY_APPROVE_FILE="$t/answer" bash "$runlocal" 5 > "$t/out" 2>&1 || true
check "reject -> no code written, nothing pushed, handed back with the reason" \
  '[ "$(cut -d" " -f1 "$AGENT_LOG" | tr "\n" " ")" = "plan " ] && ! pushed && grep -q "The plan was not approved" "$t/out"'

new_repo
git branch factory/issue-5
if bash "$runlocal" 5 > /dev/null 2>&1; then status=0; else status=$?; fi
check "leftover local branch -> refuses before claiming, and keeps your branch" \
  '[ "$status" != 0 ] && ! grep -q "issue edit" "$GH_LOG" && git show-ref --verify --quiet refs/heads/factory/issue-5'

new_repo
FACTORY_TRACKER=none FACTORY_TEST_CMD=true bash "$runlocal" "add a rate limit to resend" > /dev/null 2>&1
check "a sentence -> add-feature with the sentence as the ticket, branch from it, PR, no issue created" \
  'grep -q "skill=add-feature" "$AGENT_LOG" && grep -q saw-requirement "$AGENT_LOG" &&
   git ls-remote --exit-code origin factory/add-a-rate-limit-to-resend > /dev/null && ! grep -q "issue create" "$GH_LOG"'

new_repo
bash "$runlocal" docs-spec.md > /dev/null 2>&1 && status=0 || status=$?
check "missing requirement file -> clear error, nothing run" '[ "$status" != 0 ] && [ ! -s "$AGENT_LOG" ]'
node "$root/tests/make-docx.js" spec.docx "OTP resend" "Add a rate limit: 3 per 10 minutes." > /dev/null
FACTORY_TEST_CMD=true bash "$runlocal" spec.docx > /dev/null 2>&1
check "Word document -> its text is the ticket, built on factory/spec, PR opened" \
  'grep -q saw-requirement "$AGENT_LOG" && grep -q "skill=add-feature" "$AGENT_LOG" &&
   git ls-remote --exit-code origin factory/spec > /dev/null && grep -q "pr create" "$GH_LOG"'

new_repo
printf '### Steps
1. change app.txt
### Test cases
1. my own plan
' > "$t/myplan.md"
FACTORY_YES= FACTORY_TEST_CMD=true bash "$runlocal" --plan "$t/myplan.md" 5 > "$t/out" 2>&1
check "--plan with a ticket -> planner and approval skipped, built from your plan, PR opened" \
  '[ "$(cut -d" " -f1 "$AGENT_LOG" | tr "\n" " ")" = "code review docs " ] && grep -q "plan=1. my own plan" "$AGENT_LOG" &&
   grep -q "planner skipped" "$t/out" && ! grep -q "waiting for approval" "$t/out" && pushed'

new_repo
node "$root/tests/make-docx.js" plan.docx "Steps" "Add a rate limit to resend" > /dev/null
FACTORY_TEST_CMD=true bash "$runlocal" --plan plan.docx > /dev/null 2>&1
check "--plan alone, a Word file -> the plan is also the ticket, built on factory/plan" \
  '[ "$(cut -d" " -f1 "$AGENT_LOG" | grep -v saw | tr "\n" " ")" = "code review docs " ] && grep -q "plan=Add a rate limit to resend" "$AGENT_LOG" &&
   git ls-remote --exit-code origin factory/plan > /dev/null'
bash "$runlocal" --plan missing.md > /dev/null 2>&1 && status=0 || status=$?
check "--plan with a missing file -> clear error" '[ "$status" != 0 ]'

new_repo
FACTORY_INSTALL_CMD='echo pip-error; exit 3' bash "$runlocal" 5 > "$t/out" 2>&1 && status=0 || status=$?
check "install command fails -> one clear line naming it, no agent run, nothing pushed" \
  '[ "$status" != 0 ] && grep -q "factory: the install command failed: echo pip-error" "$t/out" && [ ! -s "$AGENT_LOG" ] && ! pushed'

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
FACTORY_AGENT=claude bash "$runlocal" 5 > "$t/out" 2>&1
check "claude -> usage per phase and a run total, from its JSON output" \
  'grep -q "factory: usage plan: 1,500 in, 20 out, \$0.0100" "$t/out" && grep -q "factory: usage total: 6,000 in" "$t/out" &&
   grep -q "Plan written" "$t/out"'

new_repo
printf 'ANTHROPIC_API_KEY=\n' > "$t/creds"
FACTORY_CREDENTIALS="$t/creds" FACTORY_AGENT=claude bash "$runlocal" 5 > /dev/null 2>&1
check "empty saved ANTHROPIC_API_KEY -> not passed to Claude Code, which uses its own login" 'grep -q "key=unset" "$AGENT_LOG"'

new_repo
ANTHROPIC_API_KEY=bad FACTORY_AGENT=claude bash "$runlocal" 5 > "$t/out" 2>&1
check "rejected API key -> says which key and how to use the Claude Code login instead, nothing pushed" \
  'grep -q "factory: Claude Code rejected the ANTHROPIC_API_KEY from your environment variables" "$t/out" &&
   grep -q "handed back" "$t/out" && ! pushed'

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

echo "log trail, masking, heartbeat, merge"
new_repo
hb="$t/hb.jsonl"; port_file="$t/hb.port"
node -e '
  const http = require("http"), fs = require("fs");
  const s = http.createServer((q, r) => { let b = ""; q.on("data", (d) => b += d);
    q.on("end", () => { fs.appendFileSync(process.argv[2], q.headers.authorization + " " + b + "\n"); r.end("ok"); }); });
  s.listen(0, "127.0.0.1", () => fs.writeFileSync(process.argv[1], String(s.address().port)));
  setTimeout(() => process.exit(0), 60000);
' "$port_file" "$hb" &
hb_srv=$!
for _ in $(seq 50); do [ -s "$port_file" ] && break; sleep 0.1; done
FACTORY_HEARTBEAT_URL="http://127.0.0.1:$(cat "$port_file")/beat" HEARTBEAT_TOKEN=hb-secret-123 FACTORY_TEST_CMD='grep -q two app.txt' \
  SAMPLE_API_KEY=key-abc123456789 bash "$runlocal" "make it two key-abc123456789" > "$t/out" 2>&1
kill "$hb_srv" 2> /dev/null || true
trail="$FACTORY_HOME/logs/work.log"
check "run output and log trail mask a key, even when the ticket contains it" \
  '! grep -q key-abc123456789 "$t/out" && grep -q "\*\*\*" "$t/out" && ! grep -q key-abc123456789 "$trail"'
check "log trail: each line stamped with the time and run id, and kept across runs" \
  'grep -qE "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[^ ]+ [0-9]{14}-[0-9]+ factory: done\.$" "$trail" && n=$(wc -l < "$trail") &&
   FACTORY_TEST_CMD=true bash "$runlocal" 5 > /dev/null 2>&1; [ "$(wc -l < "$trail")" -gt "$n" ]'
check "heartbeat: the stages first, then each stage, the PR, and done, in the server's format, with the token as Bearer" \
  'grep -q "^Bearer hb-secret-123 {\"type\":\"pipeline\",\"stages\":\[\"plan\",\"code\",\"review\",\"docs\",\"tests\",\"pr\"\],\"stage\":\"plan\",\"status\":\"working\"" "$hb" &&
   grep -q "\"type\":\"stage_change\",\"stage\":\"code\",\"status\":\"working\"" "$hb" &&
   grep -q "\"type\":\"stage_change\",\"stage\":\"tests\"" "$hb" && grep -q "\"type\":\"artifact\",\"stage\":\"pr\".*pull/7" "$hb" &&
   grep -q "\"type\":\"done\",\"status\":\"done\",\"message\":\"Pull request opened: https://github.com/me/repo/pull/7\"" "$hb"'
check "heartbeat: only types and statuses the server accepts, each stage one it was told about, no old fields" \
  '! grep -qE "\"status\":\"(started|running|waiting|pr-open|finished)\"|\"step\"|\"run\":|\"ticket\"" "$hb" &&
   ! grep -q "hb-secret-123" "$t/out" &&
   ! grep "\"type\":\"stage_change\"" "$hb" | grep -qvE "\"stage\":\"(plan|code|review|docs|tests)\""'
check "heartbeat: every post prints the server's answer in the run log" \
  'grep -q "factory: heartbeat pipeline plan working -> 200" "$t/out" && grep -q "factory: heartbeat done -> 200" "$t/out"'
new_repo
node -e '
  const http = require("http"), fs = require("fs");
  const s = http.createServer((q, r) => { q.resume(); q.on("end", () => { r.writeHead(400, { "content-type": "application/json" });
    r.end(JSON.stringify({ error: "invalid event", problems: ["status must be one of: working, blocked, waiting_on_human, done"] })); }); });
  s.listen(0, "127.0.0.1", () => fs.writeFileSync(process.argv[1], String(s.address().port)));
  setTimeout(() => process.exit(0), 60000);
' "$t/rej.port" &
rej_srv=$!
for _ in $(seq 50); do [ -s "$t/rej.port" ] && break; sleep 0.1; done
FACTORY_HEARTBEAT_URL="http://127.0.0.1:$(cat "$t/rej.port")/beat" HEARTBEAT_TOKEN=hb-secret-123 FACTORY_TEST_CMD=true bash "$runlocal" 5 > "$t/out" 2>&1 || true
kill "$rej_srv" 2> /dev/null || true
check "heartbeat: a server that rejects it -> the answer is in the run log, and the run still opens its PR" \
  'grep -q "factory: heartbeat pipeline plan working -> 400 REJECTED: .*status must be one of" "$t/out" && pushed && grep -q "factory: done\." "$t/out"'
new_repo
FACTORY_HEARTBEAT_URL="http://127.0.0.1:1/beat" HEARTBEAT_TOKEN=hb-secret-123 FACTORY_TEST_CMD=true bash "$runlocal" 5 > "$t/out" 2>&1 || true
check "heartbeat: a server that cannot be reached -> logged as FAILED, run still opens its PR" \
  'grep -q "factory: heartbeat pipeline plan working -> FAILED" "$t/out" && pushed'

check "PR open -> not merged without a yes; says how to merge" \
  'grep -q "factory merge https://github.com/me/repo/pull/7" "$t/out" && ! grep -q "pr merge" "$GH_LOG"'
bash "$root/scripts/merge.sh" https://github.com/me/repo/pull/7 > "$t/m.out" 2>&1
check "factory merge -> squash-merges that GitHub PR" 'grep -q "^pr merge https://github.com/me/repo/pull/7 --squash" "$GH_LOG" && grep -q "factory: merged" "$t/m.out"'
check "factory merge -> refuses anything but a GitHub PR URL" '! bash "$root/scripts/merge.sh" "https://evil.example/x; rm -rf /" > /dev/null 2>&1'

echo "UI kit"
mk_kit() { # a small stand-in for a design system's package folder (the real one is never in this repo)
  kitdir=$(mktemp -d); mkdir -p "$kitdir/agents/components" "$kitdir/eslint"
  echo rules > "$kitdir/agents/rules.md"; echo global > "$kitdir/agents/global.md"; echo index > "$kitdir/agents/components/index.md"
  head -c 300000 /dev/zero | tr '\0' x > "$kitdir/agents/huge.md"
  echo '{"name":"@acme/sunset-ui"}' > "$kitdir/package.json"; echo 'export default { configs: { recommended: {} } }' > "$kitdir/eslint/index.js"
}
# A fake eslint: reports an error for every file that contains className=, in ESLint's JSON format.
fake_eslint=$(mktemp -d)/eslint.js
cat > "$fake_eslint" <<'EOF'
const fs = require("fs"), path = require("path");
const files = process.argv.slice(process.argv.indexOf("--") + 1);
const out = files.map((f) => ({ filePath: path.resolve(f), messages: fs.readFileSync(f, "utf8").includes("className=")
  ? [{ ruleId: "sunset/no-seal-bypass", severity: 2, line: 1, message: "className on Button: Sunset components can't be restyled." }] : [] }));
console.log(JSON.stringify(out)); process.exit(out.some((o) => o.messages.length) ? 1 : 0);
EOF
mk_kit
new_repo
FACTORY_UI_KIT="$kitdir" FACTORY_UI_LINT_ESLINT="$fake_eslint" STUB_UI=1 FACTORY_TEST_CMD=true bash "$runlocal" 5 > "$t/out" 2>&1
check "UI kit set -> its docs reach the agent (the one-file copy of every doc does not), and the prompt points at the design-ui skill" \
  'grep -q "^plan .* ui=yes " "$AGENT_LOG" && ! grep -q "ui=yesBIG" "$AGENT_LOG" && grep -q "factory: UI kit: $kitdir" "$t/out"'
check "UI lint error -> the reviewers wait, the builder fixes it, then review, docs and the PR follow" \
  '[ "$(cut -d" " -f1 "$AGENT_LOG" | tr "\n" " ")" = "plan code code review docs " ] && grep -q "UI lint: 1 blocking" "$t/out" &&
   grep -q "sunset/no-seal-bypass" "$t/out" && pushed && [ "$(remote show factory/issue-5:src/App.tsx)" = "<Button />" ]'
check "UI kit docs never reach the pull request" '! remote ls-tree -r --name-only factory/issue-5 | grep -q "ui-kit"'

new_repo
FACTORY_TEST_CMD=true bash "$runlocal" 5 > "$t/out" 2>&1
check "no UI kit -> the agent is not told about one, and nothing about it is printed" '! grep -q "ui=yes" "$AGENT_LOG" && ! grep -q "UI kit" "$t/out"'

new_repo
FACTORY_UI_KIT="$t/nowhere" FACTORY_TEST_CMD=true bash "$runlocal" 5 > "$t/out" 2>&1 && status=0 || status=$?
check "UI kit folder without agents/rules.md -> clear error, no agent run" \
  '[ "$status" != 0 ] && grep -q "has no agents/rules.md" "$t/out" && [ ! -s "$AGENT_LOG" ]'

new_repo
FACTORY_INSTALL_CMD="mkdir -p node_modules/@acme && cp -R $kitdir node_modules/@acme/sunset-ui" FACTORY_TEST_CMD=true bash "$runlocal" 5 > "$t/out" 2>&1
check "UI kit installed in the repo's node_modules -> found without any setting" 'grep -q "^plan .* ui=yes " "$AGENT_LOG" && grep -q "factory: UI kit: " "$t/out"'

# A model set up under Settings > LLM configuration: its key and address reach the agent without any export.
llm="$(mktemp -d)/llm.json"
cat > "$llm" <<'EOF3'
{"providers":[
 {"id":"anthro","name":"My Anthropic","kind":"anthropic","base_url":"https://proxy.example/anthropic","api_key":"sk-llm-test-key-1234","enabled":true},
 {"id":"local","name":"Local Ollama","kind":"openai_compatible","base_url":"http://127.0.0.1:11434","api_key":"","enabled":true}],
 "models":[{"provider":"anthro","model_name":"claude-x","display_name":"Claude X","enabled":true},
           {"provider":"local","model_name":"qwen2.5-coder:7b","display_name":"Qwen","enabled":true}]}
EOF3
new_repo
FACTORY_LLM_CONFIG="$llm" FACTORY_AGENT=claude FACTORY_MODEL=llm:anthro/claude-x bash "$runlocal" 5 > "$t/out" 2>&1
check "llm: model with claude -> its key, address and model name reach Claude Code; nothing exported by hand" \
  'grep -q "plan claude key=sk-llm-test-key-1234 base=https://proxy.example/anthropic model=claude-x" "$AGENT_LOG" && grep -q "phase on claude-x" "$t/out"'
check "llm: model -> its key is masked in the run output, and the report names the model, not the reference" \
  '! grep -q "sk-llm-test-key" "$t/out" && ! grep -q "llm:anthro" "$t/pr-body.txt" 2> /dev/null'

new_repo
FACTORY_LLM_CONFIG="$llm" FACTORY_AGENT=opencode FACTORY_MODEL=llm:local/qwen2.5-coder:7b FACTORY_TEST_CMD=true bash "$runlocal" 5 > "$t/out" 2>&1
check "llm: model with opencode -> provider defined inline, model is provider/model, base URL gets /v1" \
  'grep -q "^model=local/qwen2.5-coder:7b cfg=.*\"@ai-sdk/openai-compatible\".*\"baseURL\":\"http://127.0.0.1:11434/v1\"" "$AGENT_LOG.oc" && grep -q "key=unset" "$AGENT_LOG.oc"'

new_repo
FACTORY_LLM_CONFIG="$llm" FACTORY_AGENT=claude FACTORY_MODEL=llm:local/qwen2.5-coder:7b bash "$runlocal" 5 > "$t/out" 2>&1
check "llm: OpenAI-compatible model with claude -> clear hand-off naming the agents that can use it, no agent run, nothing pushed" \
  'grep -q "cannot use" "$t/out" && grep -q "opencode or codex" "$t/out" && ! grep -q "^plan claude" "$AGENT_LOG" && ! pushed'

new_repo
FACTORY_LLM_CONFIG="$llm" FACTORY_AGENT=claude FACTORY_MODEL=llm:ghost/none bash "$runlocal" 5 > "$t/out" 2>&1
check "llm: model that is not set up on this computer -> says where to add it, nothing pushed" \
  'grep -q "is not set up on this computer" "$t/out" && ! pushed'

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
