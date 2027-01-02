#!/bin/bash
# Runs every test suite, several at the same time, and prints the failures and a total.
# Each suite also runs alone, for example tests/launcher/clean-test.sh.
#
# Usage: tests/run.sh [-j <suites at the same time>] [<part of a suite name>...]
#   tests/run.sh                every suite, one per processor
#   tests/run.sh clean models   the suites whose path has "clean" or "models"

set -u

usage() { sed -n '/^# Usage/,/^$/s/^# \{0,1\}//p' "$0"; }

jobs=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)
while [ $# -gt 0 ]; do
  case "$1" in
    -j) jobs="${2:-}"; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) usage >&2; exit 64 ;;
    *) break ;;
  esac
  shift
done
case "$jobs" in ''|0*|*[!0-9]*) usage >&2; exit 64 ;; esac

cd "$(dirname "$0")/.." || exit 1
suites=()
for suite in tests/launcher/*-test.sh tests/*-test.sh tests/*-test.mjs; do
  [ $# -eq 0 ] && { suites+=("$suite"); continue; }
  for part in "$@"; do
    case "$suite" in *"$part"*) suites+=("$suite"); break ;; esac
  done
done
[ "${#suites[@]}" -gt 0 ] || { echo "no suite matches: $*" >&2; exit 64; }

LOGS=$(mktemp -d "${TMPDIR:-/tmp}/pi-pilot-run.XXXXXX") || exit 1
export LOGS
trap 'rm -rf "$LOGS"' EXIT

# One suite: its output goes to a file, its exit code and seconds to another one.
# shellcheck disable=SC2016 # expanded by the inner shell
printf '%s\n' "${suites[@]}" | xargs -P "$jobs" -n 1 bash -c '
  log="$LOGS/${1//\//_}"
  SECONDS=0
  case "$1" in *.mjs) node "$1" ;; *) "$1" ;; esac >"$log.log" 2>&1 </dev/null
  code=$?
  echo "$code $SECONDS" >"$log.result"
  if [ "$code" -eq 0 ]; then state="ok  "; else state=FAIL; fi
  echo "$state $1 (${SECONDS}s)"
' suite

pass=0; fail=0; failed=()
for suite in "${suites[@]}"; do
  log="$LOGS/${suite//\//_}"
  code=""
  [ -f "$log.result" ] && read -r code _ <"$log.result"
  totals=$(grep -E '^pass=[0-9]+ fail=[0-9]+$' "$log.log" 2>/dev/null | tail -n 1)
  if [ -n "$totals" ]; then
    p=${totals#pass=}; pass=$((pass + ${p%% *}))
    fail=$((fail + ${totals##*fail=}))
  fi
  [ "$code" = 0 ] && continue
  failed+=("$suite")
  echo
  echo "== $suite: exit ${code:-unknown}"
  # In CI the log is the only thing left to look at.
  if [ -n "${GITHUB_ACTIONS:-}" ]; then cat "$log.log"
  else grep -A 2 '^FAIL' "$log.log" || tail -n 20 "$log.log"; fi
done

echo
[ "${#failed[@]}" -eq 0 ] || echo "failed: ${failed[*]}"
echo "suites=${#suites[@]} pass=$pass fail=$fail time=${SECONDS}s"
[ "${#failed[@]}" -eq 0 ]
