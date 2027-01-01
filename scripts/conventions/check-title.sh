#!/usr/bin/env bash
# Validates a commit subject or PR title against Conventional Commits as used in this repo.
# Usage: check-title.sh "<subject>"   (exit 1 with the reason on stderr when invalid)
set -euo pipefail

subject="${1-}"
types="feat fix refactor perf test docs build ci chore style revert"
max=72

fail() {
  {
    echo "invalid title: $1"
    echo "  got:     ${subject}"
    echo "  format:  <type>(<scope>)?!: <description>"
    echo "  types:   ${types}"
    echo "  example: feat(models): rate models from connected accounts"
    echo "  see CONTRIBUTING.md#commits"
  } >&2
  exit 1
}

[[ -n "$subject" ]] || fail "empty"
pattern='^([a-z]+)(\(([^)]*)\))?(!)?: (.*)$'
[[ "$subject" =~ $pattern ]] || fail "missing '<type>: ' prefix"

type="${BASH_REMATCH[1]}"
has_scope="${BASH_REMATCH[2]}"
scope="${BASH_REMATCH[3]}"
desc="${BASH_REMATCH[5]}"

[[ " $types " == *" $type "* ]] || fail "unknown type '${type}'"
if [[ -n "$has_scope" && ! "$scope" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]]; then
  fail "scope must be lowercase kebab-case"
fi
[[ -n "$desc" && "$desc" != " "* ]] || fail "description is empty"
[[ "$desc" =~ ^[^A-Z] ]] || fail "description must start in lowercase"
[[ "$desc" != *. ]] || fail "no trailing period"
((${#subject} <= max)) || fail "longer than ${max} characters (${#subject})"
