#!/usr/bin/env bash
# Runs on a fresh machine (verify and publish jobs): rebuilds the agent's result from package.sh's output.
# Usage: apply.sh <package-dir>   Run from the root of a clean checkout of the same commit.
# The package is untrusted data: files are copied and the patch applied, nothing in it is run.
# Keep the kit outside this checkout: git apply cannot write outside the repo, so the patch
# cannot reach the scripts that run next.
set -euo pipefail

in="$1"
mkdir -p .factory
# .factory/ holds the hand-off files; it must never be committed.
# --git-path also works in a worktree, where .git is a file (run-local.sh uses worktrees).
exclude=$(git rev-parse --git-path info/exclude)
mkdir -p "$(dirname "$exclude")"
grep -qxF '.factory/' "$exclude" 2>/dev/null || echo '.factory/' >> "$exclude"
for f in stop.md plan.md pr-title.txt pr-body.md; do
  # Regular files only: a symlink could point anywhere on this machine.
  if [ -f "$in/$f" ] && [ ! -L "$in/$f" ]; then cp "$in/$f" ".factory/$f"; fi
done
if [ ! -s .factory/stop.md ] && [ -f "$in/change.patch" ] && [ ! -L "$in/change.patch" ] && [ -s "$in/change.patch" ]; then
  # git apply refuses paths outside the repo, paths inside .git, and writes through symlinks.
  if ! git apply --whitespace=nowarn "$in/change.patch" 2> .factory/apply.log; then
    { echo "The agent's change could not be applied to a clean checkout, so no pull request was opened:"
      echo; sed 's/^/    /' .factory/apply.log | head -n 20; } > .factory/stop.md
  fi
fi
