#!/usr/bin/env bash
# Turns the agent's hand-off files into a pull request, or hands the ticket to a human.
# The agent never touches the code host or the ticket system; this script does all of it.
# Usage: finish.sh <ticket-id>   Run from the repo root, after the agent step.
# Reads: .factory/stop.md, .factory/plan.md, .factory/pr-title.txt, .factory/pr-body.md
# Defaults to a GitHub issue and a GitHub PR, as in the Actions workflow (needs GH_TOKEN or a gh login,
# and GITHUB_REPOSITORY; GITHUB_RUN_ID adds a run-log link). run-local.sh sets the rest:
#   FACTORY_SOURCE  github | jira | ado | none    where status and comments go (none: printed only)
#   FACTORY_HOST    github | azure | bitbucket   where the PR is opened (others: through lib/host.js)
#   FACTORY_BRANCH, FACTORY_REF_LINE, FACTORY_TITLE_PREFIX, FACTORY_BASE_BRANCH, FACTORY_WORK_ITEM
#   FACTORY_STAGE=plan: post .factory/plan.md for approval instead of opening a PR (feature mode).
#   FACTORY_KIND=refactor: refuse changes to existing test files, which must prove behaviour is unchanged.
set -euo pipefail

issue="$1"
source="${FACTORY_SOURCE:-github}"
host="${FACTORY_HOST:-github}"
repo="${GITHUB_REPOSITORY:-}"
branch="${FACTORY_BRANCH:-factory/issue-$issue}"
log=""  # run-local.sh has no Actions run to link to
if [ -n "${GITHUB_RUN_ID:-}" ]; then log="Run log: ${GITHUB_SERVER_URL:-https://github.com}/$repo/actions/runs/$GITHUB_RUN_ID"; fi
here=$(cd "$(dirname "$0")" && pwd)
# Read by the dashboard to compare agents. AGENT and FACTORY_MODEL come from the workflow.
footer="_agent-factory · agent: ${AGENT:-unknown} · model: ${FACTORY_MODEL:-default}_"
mkdir -p .factory

report() { # state [comment-file]: move the ticket to factory:<state>, post the comment
  case "$source" in
    github)
      gh issue edit "$issue" -R "$repo" --remove-label factory:in-progress --add-label "factory:$1"
      # A GitHub issue shows its linked PR by itself, so the verify state needs no comment.
      if [ -n "${2:-}" ] && [ "$1" != verify ]; then gh issue comment "$issue" -R "$repo" --body-file "$2"; fi
      case "$1" in verify) column=Verify ;; *) column="Needs human" ;; esac
      bash "$here/project-sync.sh" "$issue" "$column" ;;
    none) if [ -n "${2:-}" ]; then echo "agent-factory: $1"; cat "$2"; fi ;;
    *) node "$here/lib/tracker.js" report "$source" "$issue" "$1" ${2:+"$2"} ;;
  esac
}
to_human() {
  printf '%s\n\n%s\n\n%s\n' "$1" "$log" "$footer" > .factory/comment.md
  report needs-human .factory/comment.md
  exit 0
}

if [ -s .factory/stop.md ]; then
  to_human "$(cat .factory/stop.md)"
fi
# Feature mode, first run: a human approves the plan before any code is written.
if [ "${FACTORY_STAGE:-}" = plan ]; then
  [ -s .factory/plan.md ] || to_human "agent-factory finished planning without writing a plan."
  # The marker lets the build run find this comment; only comments by the workflow's bot (or, from
  # run-local.sh, by you) are trusted. Jira and Azure Boards get a visible marker: they drop HTML comments.
  mark='<!-- factory:plan -->'; [ "$source" = github ] || mark='(agent-factory plan)'
  { printf '%s\n## Plan for review\n\n' "$mark"
    head -c 60000 .factory/plan.md  # GitHub comments are limited to 65,536 characters
    printf '\n\n---\nTo build this, add the label `factory:plan-approved`. To change the plan first, edit this comment (needs write access) and then add the label. To plan again, label the issue `factory:backlog`.\n\n%s\n' "$footer"
  } > .factory/comment.md
  report plan-review .factory/comment.md
  exit 0
fi
if [ ! -s .factory/pr-title.txt ] || [ ! -s .factory/pr-body.md ]; then
  to_human "agent-factory finished without a PR title and description, so no pull request was opened."
fi
changed=$(git status --porcelain --untracked-files=all | cut -c4-)
if [ -z "$changed" ]; then
  to_human "agent-factory made no code changes for this issue."
fi
# Enforced here, not just asked of the agent: workflows and CI config are off limits.
if printf '%s\n' "$changed" | grep -qE '^\.github/|^\.azure-pipelines/|^azure-pipelines\.ya?ml$|^bitbucket-pipelines\.yml$'; then
  to_human "agent-factory changed CI configuration (.github/, azure-pipelines.yml or bitbucket-pipelines.yml), which it is not allowed to do. No pull request was opened."
fi
if [ "${FACTORY_KIND:-}" = refactor ]; then
  # shortcut: test files are found by common naming conventions; extend the pattern for other layouts.
  tests=$(git diff --name-only --diff-filter=MDR HEAD |
    grep -E '(^|/)(tests?|__tests__|specs?)/|[._-](test|spec)s?\.[^/]+$|(^|/)test_[^/]+$|Tests?\.[a-z]+$' || true)
  if [ -n "$tests" ]; then
    to_human "This is a refactor, so the existing tests must stay as they are to prove behaviour did not change. agent-factory changed or deleted these test files, so no pull request was opened:

$(printf '%s\n' "$tests" | sed 's/^/    /')"
  fi
fi

title="${FACTORY_TITLE_PREFIX:-}$(head -n 1 .factory/pr-title.txt)"
{ printf '%s\n\n' "${FACTORY_REF_LINE:-Fixes #$issue}"; cat .factory/pr-body.md; printf '\n\n%s\n' "$footer"; } > .factory/pr.md

git switch -q -c "$branch"
git add -A
git -c user.name="agent-factory" -c user.email="41898282+github-actions[bot]@users.noreply.github.com" \
  commit -q -m "$title"
# The token is given to this push only; the checkout keeps no credentials the agent could use.
auth=()
if [ -n "${GH_TOKEN:-}" ] && [ "$host" = github ]; then
  auth=(-c "http.https://github.com/.extraheader=AUTHORIZATION: basic $(printf 'x-access-token:%s' "$GH_TOKEN" | base64 | tr -d '\n')")
fi
git ${auth[@]+"${auth[@]}"} push -q origin "$branch" ||
  to_human "Could not push branch $branch. If it is left over from an earlier run, delete it and run the factory again."
if [ "$host" = github ]; then
  url=$(gh pr create -R "$repo" --head "$branch" --title "$title" --body-file .factory/pr.md)
else
  base="${FACTORY_BASE_BRANCH:-$(git ls-remote --symref origin HEAD | sed -n 's|^ref: refs/heads/\(.*\)\tHEAD$|\1|p')}"
  url=$(node "$here/lib/host.js" open-pr "$(git remote get-url origin)" "$branch" "$base" "$title" .factory/pr.md ${FACTORY_WORK_ITEM:+"$FACTORY_WORK_ITEM"})
fi
echo "agent-factory: pull request ${url:-opened}"
printf 'Pull request: %s\n\n%s\n' "${url:-opened}" "$footer" > .factory/comment.md
report verify .factory/comment.md
