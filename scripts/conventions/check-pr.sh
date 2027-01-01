#!/usr/bin/env bash
# Validates pull request metadata: target-branch flow, head branch name, title and description.
# Reads PR_BASE, PR_HEAD, PR_TITLE and PR_BODY from the environment. Every rule that applies is
# checked; the script exits 1 if any rule failed.
set -euo pipefail

here="$(dirname "$0")"
: "${PR_BASE:?}" "${PR_HEAD:?}" "${PR_TITLE?}" "${PR_BODY?}"
status=0
nums=""
first=""

err() {
  echo "pr: $*" >&2
  status=1
}

# 1. Flow: where the PR must come from / go to.
case "$PR_BASE" in
  main)
    [[ "$PR_HEAD" == "dev" || "$PR_HEAD" == hotfix/* || "$PR_HEAD" == release-please--* ]] \
      || err "main only accepts PRs from dev, hotfix/* or release-please; target dev instead (see CONTRIBUTING.md#branches)"
    ;;
  dev)
    : # any head is allowed, including main (used to sync dev after a release)
    ;;
  *)
    err "PRs must target dev (or main for releases and hotfixes), not ${PR_BASE} (see CONTRIBUTING.md#branches)"
    ;;
esac

# 2. Exempt heads: only the flow rule (above) and the title check apply; skip branch and description.
case "$PR_HEAD" in
  dev | main | release-please--*)
    "$here/check-title.sh" "$PR_TITLE" || status=$?
    exit "$status"
    ;;
esac

# 3. Branch name.
"$here/check-branch.sh" "$PR_HEAD" || status=1

# 4. Title.
"$here/check-title.sh" "$PR_TITLE" || status=$?

# 5. Description.
# Strip single-line HTML comments, headings, checkbox lines and blank lines, then measure what
# is left.
text="$(printf '%s\n' "$PR_BODY" | sed 's/<!--.*-->//g' | grep -vE '^[[:space:]]*(#|- \[[ xX]\]|$)' || true)"
if ((${#text} < 20)); then
  err "describe what the PR changes and why (see CONTRIBUTING.md#pull-requests)"
fi

# The description must link an issue with a Closes / Fixes / Resolves keyword.
links="$(printf '%s\n' "$text" | grep -oiE '(closes|fixes|resolves)[[:space:]]*#[0-9]+' || true)"
if [[ -n "$links" ]]; then
  nums="$(printf '%s\n' "$links" | grep -oE '#[0-9]+' | tr -d '#' || true)"
  first="$(printf '%s\n' "$nums" | head -n1)"
else
  err "link the issue with 'Closes #<issue>' (see CONTRIBUTING.md#pull-requests)"
fi

# If the branch implements a specific issue, the description must close that one (or none).
if [[ "$PR_HEAD" =~ ^[a-z]+/([0-9]+)- ]] && [[ -n "$nums" ]]; then
  branch_issue="${BASH_REMATCH[1]}"
  if ! printf '%s\n' "$nums" | grep -qx "$branch_issue"; then
    err "the branch implements #${branch_issue} but the description closes #${first} (see CONTRIBUTING.md#pull-requests)"
  fi
fi

exit "$status"
