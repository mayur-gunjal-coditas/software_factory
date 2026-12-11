#!/usr/bin/env bash
# Runs in the agent's job, after the agent: packs its result as plain data for the later jobs.
# Usage: package.sh <out-dir> [base-commit]   Run from the repo root.
# Writes: <out-dir>/change.patch and copies of the .factory/ hand-off files that exist.
# Once the agent has run, this machine is untrusted, so no write token is ever used here.
set -euo pipefail

out="$1"
base="${2:-HEAD}"
mkdir -p "$out"
for f in stop.md plan.md pr-title.txt pr-body.md; do
  if [ -f ".factory/$f" ]; then cp ".factory/$f" "$out/$f"; fi
done
# Diff against the checkout commit, so changes the agent committed are included too.
git add -A
git diff --cached --binary "$base" > "$out/change.patch"
