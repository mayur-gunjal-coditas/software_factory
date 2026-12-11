#!/usr/bin/env bash
# Tests scripts/finish.sh against a fake `gh` and a local bare remote. Never calls GitHub.
# Usage: bash tests/finish.test.sh
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
finish="$root/scripts/finish.sh"
fails=0

# Fake gh: records each call, one per line, in $GH_LOG.
stub=$(mktemp -d)
cat > "$stub/gh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
# GH_FAIL_PROJECT=1 simulates a broken Projects board.
if [ "${GH_FAIL_PROJECT:-}" = 1 ] && [ "$1" = project ]; then exit 1; fi
exit 0
EOF
chmod +x "$stub/gh"
# A dummy GH_TOKEN exercises the auth-header push path; a local origin ignores the header.
export PATH="$stub:$PATH" GITHUB_REPOSITORY="me/repo" GITHUB_RUN_ID=7 GH_TOKEN=dummy-token

# Fresh repo with one commit and a bare "origin"; leaves the shell inside it.
new_repo() {
  local dir; dir=$(mktemp -d)
  git init -q --bare "$dir/origin.git"
  git init -q -b main "$dir/work"
  cd "$dir/work"
  git config user.name t; git config user.email t@t; git config core.autocrlf false
  echo "one" > app.txt; git add app.txt; git commit -q -m init
  git remote add origin "$dir/origin.git"; git push -q origin main
  mkdir .factory; echo '.factory/' >> .git/info/exclude
  export GH_LOG="$dir/gh.log"; : > "$GH_LOG"
}

check() { # name, condition
  if eval "$2"; then echo "  ok   $1"; else echo "  FAIL $1"; fails=$((fails + 1)); fi
}

echo "finish.sh"

new_repo
echo "Issue is too vague." > .factory/stop.md
bash "$finish" 5 > /dev/null
check "stop.md -> needs-human with the agent's reason" \
  'grep -q "add-label factory:needs-human" "$GH_LOG" && grep -q "Issue is too vague" .factory/comment.md'
check "in Actions -> comment links the run log" 'grep -q "Run log: https://github.com/me/repo/actions/runs/7" .factory/comment.md'

new_repo
echo "Issue is too vague." > .factory/stop.md
GITHUB_RUN_ID="" bash "$finish" 5 > /dev/null
check "outside Actions (run-local) -> no run-log link" '! grep -q "Run log" .factory/comment.md'

new_repo
echo "fix: x" > .factory/pr-title.txt; echo "body" > .factory/pr-body.md
bash "$finish" 5 > /dev/null
check "no code changes -> needs-human, nothing pushed" \
  'grep -q "needs-human" "$GH_LOG" && ! git ls-remote --exit-code origin factory/issue-5 > /dev/null'

new_repo
echo "two" > app.txt; mkdir -p .github; echo "x" > .github/ci.yml
echo "fix: x" > .factory/pr-title.txt; echo "body" > .factory/pr-body.md
bash "$finish" 5 > /dev/null
check "change under .github/ -> needs-human, nothing pushed" \
  'grep -q "needs-human" "$GH_LOG" && ! git ls-remote --exit-code origin factory/issue-5 > /dev/null'

new_repo
echo "two" > app.txt
bash "$finish" 5 > /dev/null
check "missing PR files -> needs-human" 'grep -q "needs-human" "$GH_LOG"'

new_repo
echo "two" > app.txt
echo "fix: handle two" > .factory/pr-title.txt; echo "## Defect" > .factory/pr-body.md
bash "$finish" 5 > /dev/null
check "good run -> branch pushed with the fix" \
  'git ls-remote --exit-code origin factory/issue-5 > /dev/null && [ "$(git log -1 --format=%s)" = "fix: handle two" ]'
check "good run -> PR opened, labelled verify" \
  'grep -q "pr create .*--head factory/issue-5" "$GH_LOG" && grep -q "add-label factory:verify" "$GH_LOG"'
check "good run -> PR body starts with Fixes #5" '[ "$(head -n 1 .factory/pr.md)" = "Fixes #5" ]'
check "good run -> .factory/ not committed" '! git show --stat HEAD | grep -q "\.factory"'

check "no project configured -> board never touched" '! grep -q "^project" "$GH_LOG"'

new_repo
echo "two" > app.txt
echo "fix: handle two" > .factory/pr-title.txt; echo "## Defect" > .factory/pr-body.md
AGENT=opencode FACTORY_MODEL=openrouter/x/y FACTORY_PROJECT=3 FACTORY_PROJECT_TOKEN=t \
  bash "$finish" 5 > /dev/null
check "PR body ends with the agent and model footer" \
  'tail -n 1 .factory/pr.md | grep -q "agent: opencode · model: openrouter/x/y"'
check "project configured -> card moved to Verify" \
  'grep -q "^project item-edit 3 --owner me --url https://github.com/me/repo/issues/5 --field Status --value Verify" "$GH_LOG"'

new_repo
echo "Too vague." > .factory/stop.md
FACTORY_PROJECT=3 FACTORY_PROJECT_TOKEN=t bash "$finish" 5 > /dev/null
check "stop -> card moved to Needs human, footer in comment" \
  'grep -q "field Status --value Needs human" "$GH_LOG" && grep -q "agent-factory · agent:" .factory/comment.md'

new_repo
echo "two" > app.txt
echo "fix: handle two" > .factory/pr-title.txt; echo "## Defect" > .factory/pr-body.md
if GH_FAIL_PROJECT=1 FACTORY_PROJECT=3 FACTORY_PROJECT_TOKEN=t bash "$finish" 5 > /dev/null 2>&1; then status=0; else status=$?; fi
check "broken board -> run still succeeds and labels verify" \
  '[ "$status" = 0 ] && grep -q "add-label factory:verify" "$GH_LOG"'

new_repo
echo "Add a --json flag to list." > .factory/plan.md
FACTORY_STAGE=plan bash "$finish" 5 > /dev/null
check "feature plan -> plan posted with marker, labelled plan-review, nothing pushed" \
  'head -n 1 .factory/comment.md | grep -qx "<!-- factory:plan -->" && grep -q "Add a --json flag" .factory/comment.md &&
   grep -q "add-label factory:plan-review" "$GH_LOG" && ! git ls-remote --exit-code origin factory/issue-5 > /dev/null'

new_repo
FACTORY_STAGE=plan bash "$finish" 5 > /dev/null
check "feature plan missing -> needs-human" 'grep -q "add-label factory:needs-human" "$GH_LOG"'

new_repo
echo "No safe plan." > .factory/stop.md; echo "half a plan" > .factory/plan.md
FACTORY_STAGE=plan bash "$finish" 5 > /dev/null
check "feature plan with stop.md -> needs-human, plan not posted" \
  'grep -q "needs-human" "$GH_LOG" && ! grep -q "factory:plan" .factory/comment.md'

new_repo
mkdir -p tests; echo "assert 1" > tests/app_test.py; echo "old" > src.test.js
git add .; git commit -q -m tests; git push -q origin main
echo "two" > app.txt; echo "assert 2" > tests/app_test.py; rm src.test.js; echo "new" > tests/extra_test.py
echo "refactor: x" > .factory/pr-title.txt; echo "body" > .factory/pr-body.md
FACTORY_KIND=refactor bash "$finish" 5 > /dev/null
check "refactor changing or deleting tests -> needs-human, files listed, nothing pushed" \
  'grep -q "needs-human" "$GH_LOG" && grep -q "tests/app_test.py" .factory/comment.md && grep -q "src.test.js" .factory/comment.md &&
   ! grep -q "extra_test.py" .factory/comment.md && ! git ls-remote --exit-code origin factory/issue-5 > /dev/null'

new_repo
mkdir -p tests; echo "assert 1" > tests/app_test.py; git add .; git commit -q -m tests; git push -q origin main
echo "two" > app.txt; echo "assert 2" > tests/new_test.py
echo "refactor: x" > .factory/pr-title.txt; echo "body" > .factory/pr-body.md
FACTORY_KIND=refactor bash "$finish" 5 > /dev/null
check "refactor adding a test, existing tests untouched -> PR opened" \
  'git ls-remote --exit-code origin factory/issue-5 > /dev/null && grep -q "add-label factory:verify" "$GH_LOG"'

new_repo
mkdir -p tests; echo "assert 1" > tests/app_test.py; git add .; git commit -q -m tests; git push -q origin main
echo "assert 2" > tests/app_test.py
echo "fix: x" > .factory/pr-title.txt; echo "body" > .factory/pr-body.md
bash "$finish" 5 > /dev/null
check "bug fix may still change an existing test -> PR opened" 'grep -q "add-label factory:verify" "$GH_LOG"'

[ "$fails" -eq 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
