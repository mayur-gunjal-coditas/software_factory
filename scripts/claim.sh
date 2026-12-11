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
gh label create factory:feature -R "$repo" --color 1D76DB --force --description "agent-factory: build a small feature, after plan approval" >/dev/null
gh label create factory:refactor -R "$repo" --color 5319E7 --force --description "agent-factory: restructure code without changing behaviour" >/dev/null
gh label create factory:plan-review -R "$repo" --color FBCA04 --force --description "agent-factory: a plan waits for approval" >/dev/null
gh label create factory:plan-approved -R "$repo" --color 0E8A16 --force --description "agent-factory: build the approved plan" >/dev/null
gh issue edit "$issue" -R "$repo" --add-label factory:in-progress \
  --remove-label factory:backlog,factory:needs-human,factory:plan-review,factory:plan-approved
bash "$(dirname "$0")/project-sync.sh" "$issue" "In progress"
