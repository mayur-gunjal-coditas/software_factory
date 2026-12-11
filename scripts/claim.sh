#!/usr/bin/env bash
# Claims an issue for the factory: labels and board card. Runs in its own job, before the agent.
# Usage: claim.sh <issue-number>
# Needs: GH_TOKEN, GITHUB_REPOSITORY.
set -euo pipefail

issue="$1"
repo="$GITHUB_REPOSITORY"

gh label create factory:in-progress -R "$repo" --color FBCA04 --force >/dev/null
gh label create factory:verify -R "$repo" --color 0E8A16 --force >/dev/null
gh label create factory:needs-human -R "$repo" --color D93F0B --force >/dev/null
gh issue edit "$issue" -R "$repo" --remove-label factory:backlog,factory:needs-human --add-label factory:in-progress
bash "$(dirname "$0")/project-sync.sh" "$issue" "In progress"
