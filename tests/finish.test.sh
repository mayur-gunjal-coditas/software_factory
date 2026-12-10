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

[ "$fails" -eq 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
