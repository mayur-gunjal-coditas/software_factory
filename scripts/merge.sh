#!/usr/bin/env bash
# Merges a pull request the factory opened, once a person says yes: factory merge <pr-url>.
# GitHub, through gh (signed in with `gh auth login`, or GH_TOKEN). Azure Repos and Bitbucket: merge on
# the pull request's page.
set -euo pipefail
url="${1:-}"
if [[ ! "$url" =~ ^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/pull/[0-9]+$ ]]; then
  echo "factory: only GitHub pull requests can be merged from here; merge it on its page: ${url:-no URL given}" >&2
  exit 1
fi
command -v gh > /dev/null || { echo "factory: install the GitHub CLI (gh) to merge from here, or merge on the pull request's page" >&2; exit 1; }
# Outside your repo, so gh never switches or deletes your local branches.
tmp=$(mktemp -d); trap 'rmdir "$tmp" 2> /dev/null || true' EXIT; cd "$tmp"
echo "factory: merging $url"
if gh pr merge "$url" --squash; then
  echo "factory: merged $url"
else
  echo "factory: merge failed: the pull request may have failing checks, need a review, or have conflicts; see it on GitHub" >&2
  exit 1
fi
