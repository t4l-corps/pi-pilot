#!/bin/bash
# Runs every launcher test file, tests/launcher/*-test.sh. Each one also runs alone.
# A failure in one does not stop the others.
#
# Usage: tests/run.sh

set -u

pass=0; fail=0; failed=""
log=$(mktemp "${TMPDIR:-/tmp}/pi-pilot-run.XXXXXX")
trap 'rm -f "$log"' EXIT

for file in "$(dirname "$0")"/launcher/*-test.sh; do
  name=$(basename "$file")
  echo "# $name"
  "$file" 2>&1 | tee "$log"
  rc=${PIPESTATUS[0]}
  totals=$(tail -n 1 "$log")
  case "$totals" in
    pass=*" fail="*)
      p=${totals#pass=}; pass=$((pass + ${p%% *}))
      fail=$((fail + ${totals##*fail=}))
      ;;
  esac
  [ "$rc" -eq 0 ] || failed="$failed $name"
done

echo
[ -z "$failed" ] || echo "failed:$failed"
echo "pass=$pass fail=$fail"
[ -z "$failed" ]
