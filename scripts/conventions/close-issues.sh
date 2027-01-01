#!/usr/bin/env bash
# Closes the issue that each pull request merged into dev implements. The issue number comes from
# the branch name (<type>/<issue>-<description>), which check-branch.sh enforces.
# Reads REPO (owner/name) and SHA (the commit pushed to dev) from the environment; needs gh.
set -euo pipefail

: "${REPO:?}" "${SHA:?}"

# Only the pull request whose merge produced this commit: the endpoint also lists open pull
# requests that contain it, such as the release one from dev into main.
pulls="$(gh api "repos/$REPO/commits/$SHA/pulls" --jq '.[]
  | select(.merged_at != null and .base.ref == "dev" and .merge_commit_sha == env.SHA)
  | "\(.number) \(.head.ref)"')"

if [[ -z "$pulls" ]]; then
  echo "no pull request was merged into dev by $SHA"
  exit 0
fi

while read -r number branch; do
  if [[ ! "$branch" =~ ^[a-z]+/([1-9][0-9]*)- ]]; then
    echo "#$number: the branch $branch has no issue number, nothing to close"
    continue
  fi
  issue="${BASH_REMATCH[1]}"
  # The issues endpoint also answers for pull requests.
  state="$(gh api "repos/$REPO/issues/$issue" --jq 'if .pull_request then "pull request" else .state end')"
  if [[ "$state" != open ]]; then
    echo "#$number: #$issue is not an open issue ($state), nothing to close"
    continue
  fi
  gh issue close "$issue" --repo "$REPO" --reason completed --comment "Done in #$number, merged into \`dev\`."
done <<<"$pulls"
