#!/usr/bin/env bash
# Moves an issue's card on a GitHub Projects board to match its factory stage.
# Optional and never fatal: a board problem must not fail a factory run.
# Usage: project-sync.sh <issue-number> <status-name>
# Runs only when FACTORY_PROJECT (the project number) and FACTORY_PROJECT_TOKEN are set.
# FACTORY_PROJECT_OWNER defaults to the repo owner. The project's Status field needs an
# option with exactly this status name.
set -uo pipefail

issue="$1"
status="$2"
if [ -z "${FACTORY_PROJECT:-}" ] || [ -z "${FACTORY_PROJECT_TOKEN:-}" ]; then
  exit 0
fi

owner="${FACTORY_PROJECT_OWNER:-${GITHUB_REPOSITORY%%/*}}"
url="${GITHUB_SERVER_URL:-https://github.com}/$GITHUB_REPOSITORY/issues/$issue"
# The default Actions token cannot edit Projects, so this script uses its own token.
export GH_TOKEN="$FACTORY_PROJECT_TOKEN"

if gh project item-add "$FACTORY_PROJECT" --owner "$owner" --url "$url" >/dev/null &&
  gh project item-edit "$FACTORY_PROJECT" --owner "$owner" --url "$url" --field Status --value "$status" >/dev/null; then
  echo "Project board: issue #$issue -> $status"
else
  echo "::warning::Could not move issue #$issue to \"$status\" on project $FACTORY_PROJECT. Check FACTORY_PROJECT, FACTORY_PROJECT_TOKEN, and that Status has a \"$status\" option."
fi
exit 0
