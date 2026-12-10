#!/usr/bin/env bash
# Claims an issue for the factory and saves its text where the agent reads it.
# Usage: claim.sh <issue-number>   Run from the repo root.
# Needs: GH_TOKEN, GITHUB_REPOSITORY.
set -euo pipefail

issue="$1"
repo="$GITHUB_REPOSITORY"

gh label create factory:in-progress -R "$repo" --color FBCA04 --force >/dev/null
gh label create factory:verify -R "$repo" --color 0E8A16 --force >/dev/null
gh label create factory:needs-human -R "$repo" --color D93F0B --force >/dev/null
gh issue edit "$issue" -R "$repo" --remove-label factory:backlog --add-label factory:in-progress

mkdir -p .factory
# .factory/ holds the kit and the agent's hand-off files; it must never be committed.
grep -qxF '.factory/' .git/info/exclude 2>/dev/null || echo '.factory/' >> .git/info/exclude
gh issue view "$issue" -R "$repo" --comments > .factory/issue.md
bash "$(dirname "$0")/project-sync.sh" "$issue" "In progress"
