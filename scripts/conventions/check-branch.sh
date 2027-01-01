#!/usr/bin/env bash
# Validates a branch name. main and dev are the long-lived branches; release-please--* are
# owned by the release bot; everything else is <type>/<issue>-<short-description>: the issue
# number (no leading zero), then a lowercase kebab-case description. Example: feat/17-issue-workflow
# Usage: check-branch.sh <branch>
set -euo pipefail

branch="${1-}"
types="feat fix chore docs refactor test perf ci build hotfix"
max=60

case "$branch" in
  main | dev | release-please--*) exit 0 ;;
esac

pattern="^(${types// /|})/[1-9][0-9]*-[a-z0-9]+(-[a-z0-9]+)*$"
if [[ ! "$branch" =~ $pattern ]] || ((${#branch} > max)); then
  {
    echo "invalid branch name: ${branch}"
    echo "  format:  <type>/<issue>-<short-description>, lowercase kebab-case, max ${max} characters"
    echo "  issue:   the issue number this branch implements (positive, no leading zero)"
    echo "  types:   ${types}"
    echo "  example: feat/17-issue-workflow"
    echo "  rename:  git branch -m <new-name>"
    echo "  see CONTRIBUTING.md#branches"
  } >&2
  exit 1
fi
