#!/usr/bin/env bash
# Tests scripts/package.sh and scripts/apply.sh with local repos only. Never calls GitHub.
# Usage: bash tests/apply.test.sh
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
package="$root/scripts/package.sh"
apply="$root/scripts/apply.sh"
fails=0

check() { # name, condition
  if eval "$2"; then echo "  ok   $1"; else echo "  FAIL $1"; fails=$((fails + 1)); fi
}

# Two clones of one commit: "agent" is where the agent worked, "clean" is the fresh machine.
setup() {
  t=$(mktemp -d)
  git init -q -b main "$t/agent"
  cd "$t/agent"
  git config user.name t; git config user.email t@t; git config core.autocrlf false
  echo one > app.txt; echo gone > old.txt; git add .; git commit -q -m init
  base=$(git rev-parse HEAD)
  mkdir .factory; echo '.factory/' >> .git/info/exclude
  git clone -q -c core.autocrlf=false "$t/agent" "$t/clean"
  pkg="$t/pkg"
}

echo "package.sh + apply.sh"

setup
echo two > app.txt; rm old.txt; echo new > new.txt; printf '\x00\x01\x02' > bin.dat
echo "fix: two" > .factory/pr-title.txt; echo body > .factory/pr-body.md; echo secret > .factory/issue.md
echo plan > .factory/plan.md
bash "$package" "$pkg" "$base"
cd "$t/clean"; bash "$apply" "$pkg"
check "round trip -> changed, deleted, new and binary files rebuilt" \
  '[ "$(cat app.txt)" = two ] && [ ! -e old.txt ] && [ "$(cat new.txt)" = new ] && cmp -s bin.dat "$t/agent/bin.dat"'
check "round trip -> hand-off files copied, other .factory/ files not" \
  '[ "$(cat .factory/pr-title.txt)" = "fix: two" ] && [ "$(cat .factory/plan.md)" = plan ] && [ ! -e .factory/issue.md ] && ! grep -q secret "$pkg/change.patch"'
check "round trip -> .factory/ excluded from git" '! git status --porcelain | grep -q factory'

setup
echo two > app.txt; git add app.txt; git commit -q -m "agent committed anyway"
bash "$package" "$pkg" "$base"
cd "$t/clean"; bash "$apply" "$pkg"
check "agent commit -> still packaged against the base" '[ "$(cat app.txt)" = two ]'

setup
echo two > app.txt; echo "Too vague." > .factory/stop.md
bash "$package" "$pkg" "$base"
cd "$t/clean"; bash "$apply" "$pkg"
check "stop.md -> copied, patch not applied" '[ -s .factory/stop.md ] && [ "$(cat app.txt)" = one ]'

setup
mkdir -p "$pkg"; echo "fix: x" > "$pkg/pr-title.txt"
cat > "$pkg/change.patch" <<'EOF'
diff --git a/.git/hooks/pre-commit b/.git/hooks/pre-commit
new file mode 100755
--- /dev/null
+++ b/.git/hooks/pre-commit
@@ -0,0 +1,2 @@
+#!/bin/sh
+echo pwned
EOF
cd "$t/clean"; bash "$apply" "$pkg"
check "patch into .git/hooks -> refused, stop.md written" '[ ! -e .git/hooks/pre-commit ] && grep -q "could not be applied" .factory/stop.md'

setup
mkdir -p "$pkg"
cat > "$pkg/change.patch" <<'EOF'
diff --git a/../outside.txt b/../outside.txt
new file mode 100644
--- /dev/null
+++ b/../outside.txt
@@ -0,0 +1 @@
+x
EOF
cd "$t/clean"; bash "$apply" "$pkg"
check "patch outside the repo -> refused" '[ ! -e "$t/outside.txt" ] && [ -s .factory/stop.md ]'

setup
mkdir -p "$pkg"
cat > "$pkg/change.patch" <<'EOF'
diff --git a/link b/link
new file mode 120000
--- /dev/null
+++ b/link
@@ -0,0 +1 @@
+..
\ No newline at end of file
diff --git a/link/escaped.txt b/link/escaped.txt
new file mode 100644
--- /dev/null
+++ b/link/escaped.txt
@@ -0,0 +1 @@
+x
EOF
cd "$t/clean"; bash "$apply" "$pkg"
check "write through a symlink in the patch -> refused" '[ ! -e "$t/escaped.txt" ] && [ -s .factory/stop.md ]'

setup
mkdir -p "$pkg"; echo "fix: x" > "$t/elsewhere"; ln -s "$t/elsewhere" "$pkg/pr-title.txt"
if [ -L "$pkg/pr-title.txt" ]; then
  cd "$t/clean"; bash "$apply" "$pkg"
  check "symlinked hand-off file -> not copied" '[ ! -e .factory/pr-title.txt ]'
else
  echo "  skip symlinked hand-off file (this OS made a copy, not a symlink)"
fi

setup
cd "$t/clean"; bash "$apply" "$t/missing"
check "no package (agent job died) -> nothing applied, no error" '[ ! -e .factory/stop.md ] && [ -z "$(git status --porcelain)" ]'

[ "$fails" -eq 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
