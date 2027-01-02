# shellcheck shell=bash
# pi-pilot repeat library: warns when a task that already failed, or ended with questions, is
# started again in the same repository. Only spawn calls it, through load_repeat_lib(), which returns
# a status and never stops the spawn. Uses pi-pilot-common.sh. bash 3.2-compatible.

# The failure block of a summary, without the fences.
_repeat_failure() { # summary
  awk '/^Failure:$/ { f = 1; next } f && /^```text$/ { g = 1; next } g && /^```$/ { exit } g { print }' "$1" 2>/dev/null
}

# One line, at most 200 characters, without control characters.
_repeat_line() { # text
  local s
  s=$(printf '%s' "$1" | tr '\n\t' '  ' | tr -d '\000-\010\013-\037\177')
  if [ "${#s}" -gt 200 ]; then s="${s:0:200}..."; fi
  printf '%s' "$s"
}

# True for a run that says nothing about the task: the provider or the connection failed.
# A watchdog kill counts even when Pi also reported an error, so it is checked first.
_repeat_not_counted() { # summary stderr log
  local block
  block=$(_repeat_failure "$1")
  case "$block" in watchdog:*) return 1 ;; esac
  grep -q '^Provider exhausted:' "$1" 2>/dev/null && return 0
  case "$block" in
    *stopReason=error*|*"retries exhausted"*|*"empty event stream"*) return 0 ;;
    *"no assistant message"*)
      grep -Eiq '(^|[^0-9])(401|402|403|429)([^0-9]|$)|authentication|unauthori[sz]ed|api.?key|quota' "$2" 2>/dev/null && return 0 ;;
  esac
  return 1
}

# The reason of a run that counts, from its summary and handoff; one line, not cut.
_repeat_reason() { # summary code prefix
  local sum="$1" code="$2" prefix="$3" block files status blocker cut
  block=$(_repeat_failure "$sum")
  if [ -n "$block" ]; then printf '%s' "${block%%$'\n'*}"; return 0; fi
  files=$(awk -F'`' '/^- `/ && (/not in "Allowed files"/ || /in "Forbidden files"/) { printf "%s%s", sep, $2; sep = ", " }' "$sum" 2>/dev/null)
  if [ -n "$files" ]; then printf 'changed files outside the task: %s' "$files"; return 0; fi
  if grep -q '^## Contract violation (research' "$sum" 2>/dev/null; then printf 'a read-only task changed files'; return 0; fi
  if [ "$code" -ne 0 ]; then printf 'exit code %s' "$code"; return 0; fi
  status=$(jq -r '.status // ""' "$prefix.handoff.json" 2>/dev/null)
  case "$status" in
    FAIL|BLOCKED) ;;
    *) cut=$(jq -rs 'map(select(.event == "cut")) | first | .reason // ""' "$prefix.watchdog.jsonl" 2>/dev/null)
       printf 'watchdog cut: %s' "${cut:-the tools were taken away, so the worker could only ask}"; return 0 ;;
  esac
  blocker=$(jq -r '.blocker_summary // ""' "$prefix.handoff.json" 2>/dev/null)
  if [ -n "$blocker" ]; then printf 'handoff status %s: %s' "$status" "${blocker%%$'\n'*}"; else printf 'handoff status %s' "$status"; fi
}

# True when a turn ended with questions: a BLOCKED or FAIL handoff, or a watchdog cut, which took the
# tools away so that the worker could only ask. An explicit PASS handoff after a cut is a pass.
_repeat_asked() { # prefix
  local status
  status=$(jq -r '.status // ""' "$1.handoff.json" 2>/dev/null)
  case "$status" in FAIL|BLOCKED) return 0 ;; PASS) return 1 ;; esac
  [ -s "$1.watchdog.jsonl" ] && grep -q '"event":"cut"' "$1.watchdog.jsonl" 2>/dev/null
}

# Prints "pass", "skip" or "fail<TAB>reason" for the run that has this log prefix.
_repeat_verdict() { # prefix (the log name without .summary.md)
  local prefix="$1" sum code
  sum="$prefix.summary.md"
  [ -f "$sum" ] && [ -f "$prefix.meta" ] || { echo skip; return 0; }
  code=$(sed -n 's/^- Exit code: //p' "$sum" 2>/dev/null)
  code=${code%%$'\n'*}
  case "$code" in ''|*[!0-9]*) echo skip; return 0 ;; esac
  case "$code" in 129|130|143) echo skip; return 0 ;; esac # interrupted by the user or the system
  _repeat_not_counted "$sum" "$prefix.stderr.log" && { echo skip; return 0; }
  if [ "$code" -eq 0 ] && ! _repeat_asked "$prefix"; then echo pass; return 0; fi
  printf 'fail\t%s\n' "$(_repeat_line "$(_repeat_reason "$sum" "$code" "$prefix")")"
}

# Warns on stderr when this task already failed, or ended with questions, in this repository. It
# never stops the spawn and prints nothing else for a problem in the check. Same-size files are
# compared with cmp, and only the first turns of earlier runs count. The newest run that counts
# decides: ts first, then the time it finished, so two runs in one second are ordered too.
_warn_repeated_task() { # new task copy, role, 1 when compare started this spawn
  local copy="$1" role="$2" from_compare="$3" size f base name ts worker sum tab list sorted line verdict reason
  local -a sums=()
  case "$role" in qa|judge) return 0 ;; esac
  [ "$from_compare" = 1 ] && return 0
  tab=$(printf '\t')
  size=$(wc -c < "$copy" 2>/dev/null | tr -d ' ')
  [ -n "$size" ] || return 0
  list=$(find "$TASK_DIR" -maxdepth 1 -type f -name '*.md' -size "${size}c" 2>/dev/null) || return 0
  while IFS= read -r f; do
    [ -n "$f" ] && [ "$f" != "$copy" ] || continue
    cmp -s "$f" "$copy" 2>/dev/null || continue
    base=${f##*/}; name=${base%.md}; ts=${name: -15}
    case "$ts" in [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]) ;; *) continue ;; esac
    worker=${name%-"$ts"}
    [ -n "$worker" ] || continue
    [ "$(sed -n 's/^TURN=//p' "$LOG_DIR/$worker-$ts.meta" 2>/dev/null)" = 1 ] || continue
    [ -f "$LOG_DIR/$worker-$ts.summary.md" ] && sums+=("$LOG_DIR/$worker-$ts.summary.md")
  done <<EOF
$list
EOF
  [ "${#sums[@]}" -gt 0 ] || return 0
  # Newest file first, then a stable sort by ts: the same ts keeps the order of the files. ls is
  # the only portable way to sort by time here; the names are ours (valid_name: no spaces).
  # shellcheck disable=SC2012
  sorted=$(ls -1t -- ${sums[@]+"${sums[@]}"} 2>/dev/null | while IFS= read -r sum; do
    base=${sum##*/}; name=${base%.summary.md}; printf '%s%s%s\n' "${name: -15}" "$tab" "$sum"
  done | sort -s -r -t "$tab" -k1,1)
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    sum=${line#*"$tab"}
    verdict=$(_repeat_verdict "${sum%.summary.md}")
    case "$verdict" in
      pass) return 0 ;;
      fail*)
        base=${sum##*/}; name=${base%.summary.md}; ts=${name: -15}; worker=${name%-"$ts"}
        reason=${verdict#fail}; reason=${reason#"$tab"}
        info "warning: the same task already ran in $REPO_NAME: worker '$worker' on ${ts:0:4}-${ts:4:2}-${ts:6:2} ${ts:9:2}:${ts:11:2}:${ts:13:2} ended with: $reason"
        info "warning:   summary: $sum"
        info "warning:   change the task (say what was missing) before repeating it; this spawn goes on"
        return 0 ;;
    esac
  done <<EOF
$sorted
EOF
  return 0
}

