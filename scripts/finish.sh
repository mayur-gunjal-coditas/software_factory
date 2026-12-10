#!/usr/bin/env bash
# Turns the agent's hand-off files into a pull request, or hands the issue to a human.
# The agent never touches GitHub; this script does all of it, so every tool behaves the same.
# Usage: finish.sh <issue-number>   Run from the repo root, after the agent step.
# Needs: GH_TOKEN, GITHUB_REPOSITORY. Uses GITHUB_SERVER_URL and GITHUB_RUN_ID for the log link.
# Reads: .factory/stop.md, .factory/pr-title.txt, .factory/pr-body.md
set -euo pipefail

issue="$1"
repo="$GITHUB_REPOSITORY"
branch="factory/issue-$issue"
log="${GITHUB_SERVER_URL:-https://github.com}/$repo/actions/runs/${GITHUB_RUN_ID:-unknown}"
here=$(cd "$(dirname "$0")" && pwd)
# Read by the dashboard to compare agents. AGENT and FACTORY_MODEL come from the workflow.
footer="_agent-factory · agent: ${AGENT:-unknown} · model: ${FACTORY_MODEL:-default}_"
mkdir -p .factory

to_human() {
  printf '%s\n\nRun log: %s\n\n%s\n' "$1" "$log" "$footer" > .factory/comment.md
  gh issue edit "$issue" -R "$repo" --remove-label factory:in-progress --add-label factory:needs-human
  gh issue comment "$issue" -R "$repo" --body-file .factory/comment.md
  bash "$here/project-sync.sh" "$issue" "Needs human"
  exit 0
}

if [ -s .factory/stop.md ]; then
  to_human "$(cat .factory/stop.md)"
fi
if [ ! -s .factory/pr-title.txt ] || [ ! -s .factory/pr-body.md ]; then
  to_human "agent-factory finished without a PR title and description, so no pull request was opened."
fi
changed=$(git status --porcelain --untracked-files=all | cut -c4-)
if [ -z "$changed" ]; then
  to_human "agent-factory made no code changes for this issue."
fi
# Enforced here, not just asked of the agent: workflows and CI config are off limits.
if printf '%s\n' "$changed" | grep -q '^\.github/'; then
  to_human "agent-factory changed files under .github/, which it is not allowed to do. No pull request was opened."
fi

title=$(head -n 1 .factory/pr-title.txt)
{ printf 'Fixes #%s\n\n' "$issue"; cat .factory/pr-body.md; printf '\n\n%s\n' "$footer"; } > .factory/pr.md

git switch -q -c "$branch"
git add -A
git -c user.name="agent-factory" -c user.email="41898282+github-actions[bot]@users.noreply.github.com" \
  commit -q -m "$title"
# The token is given to this push only; the checkout keeps no credentials the agent could use.
auth=()
if [ -n "${GH_TOKEN:-}" ]; then
  auth=(-c "http.https://github.com/.extraheader=AUTHORIZATION: basic $(printf 'x-access-token:%s' "$GH_TOKEN" | base64 | tr -d '\n')")
fi
git "${auth[@]}" push -q origin "$branch" ||
  to_human "Could not push branch $branch. If it is left over from an earlier run, delete it and label the issue factory:backlog again."
gh pr create -R "$repo" --head "$branch" --title "$title" --body-file .factory/pr.md
gh issue edit "$issue" -R "$repo" --remove-label factory:in-progress --add-label factory:verify
bash "$here/project-sync.sh" "$issue" "Verify"
