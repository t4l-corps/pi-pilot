#!/bin/bash
# shellcheck disable=SC2086 # $T is a list of options
. "$(dirname "$0")/helper.sh"

echo "== watchdog limits"
mode success; "$PW" spawn wd1 $T >/dev/null 2>&1; check "wd default spawn exit 0" 0 "$?"
check "wd extension loaded by default" yes "$(truthy grep -qF "$REPO_DIR/extensions/pi-pilot-watchdog.ts" "$B/last-pi-args")"
check "wd default warn 5 min" yes "$(truthy grep -qx 'PI_PILOT_WATCHDOG_WARN_MS=300000' "$B/last-watchdog-env")"
check "wd role tools passed" yes "$(truthy grep -qx 'PI_PILOT_WATCHDOG_TOOLS=read,bash,edit,write,grep,find,ls' "$B/last-watchdog-env")"
check "wd default cut 10 min" yes "$(truthy grep -qx 'PI_PILOT_WATCHDOG_CUT_MS=600000' "$B/last-watchdog-env")"
check "wd log path under logs" yes "$(truthy grep -q "^PI_PILOT_WATCHDOG_LOG=$(logs)/wd1-.*\.watchdog\.jsonl$" "$B/last-watchdog-env")"
check "wd limits persisted" "5,10,13" "$(jq -r .limits "$PI_PILOT_HOME/teams/app/wd1/teammate.json")"
check "wd quiet run has no watchdog section" no "$(truthy grep -q '## Watchdog' "$(logs)"/wd1-*.summary.md)"
"$PW" send wd1 --message "again" >/dev/null 2>&1; check "wd send exit 0" 0 "$?"
check "wd send reuses limits" yes "$(truthy grep -qx 'PI_PILOT_WATCHDOG_WARN_MS=300000' "$B/last-watchdog-env")"
"$PW" send wd1 --message "again" --limits 2,4,6 >/dev/null 2>&1; check "wd send override exit 0" 0 "$?"
check "wd send override applies" yes "$(truthy grep -qx 'PI_PILOT_WATCHDOG_WARN_MS=120000' "$B/last-watchdog-env")"
"$PW" send wd1 --message "again" --limits 9,1,2 >/dev/null 2>&1; check "wd send bad limits exits 64" 64 "$?"
"$PW" clean wd1 --force >/dev/null 2>&1
"$PW" spawn wd2 $T --limits off >/dev/null 2>&1; check "wd off exit 0" 0 "$?"
check "wd off loads no extension" no "$(truthy grep -q 'pi-pilot-watchdog' "$B/last-pi-args")"
check "wd off sets no env" yes "$(truthy test ! -s "$B/last-watchdog-env")"
"$PW" clean wd2 --force >/dev/null 2>&1
PI_PILOT_LIMITS=30s,1m,90s "$PW" spawn wd3 $T >/dev/null 2>&1; check "wd env default exit 0" 0 "$?"
check "wd env default seconds" yes "$(truthy grep -qx 'PI_PILOT_WATCHDOG_WARN_MS=30000' "$B/last-watchdog-env")"
"$PW" clean wd3 --force >/dev/null 2>&1
for bad in 5,10 10,5,13 0,1,2 5,10,x 5m,10q,13 ''; do
  "$PW" spawn wdbad $T --limits "$bad" >/dev/null 2>&1; check "wd invalid limits '$bad' exits 64" 64 "$?"
done
check "wd invalid limits create no worktree" no "$(truthy test -d "$PI_PILOT_HOME/worktrees/app/wdbad")"
rm -f "$B/child.pid"; mode sleep
start_s=$(date +%s)
"$PW" spawn wdkill $T --limits 1s,2s,3s >/dev/null 2>&1; code=$?
elapsed=$(( $(date +%s) - start_s ))
check "wd kill exits 3" 3 "$code"
check "wd kill within 15s" yes "$( [ "$elapsed" -lt 15 ] && echo yes || echo no)"
check "wd kill recorded in log" yes "$(truthy grep -q '"event":"kill"' "$(logs)"/wdkill-*.watchdog.jsonl)"
check "wd kill summary failure" yes "$(truthy grep -q 'watchdog: turn killed after 0m3s (limits 1s,2s,3s)' "$(logs)"/wdkill-*.summary.md)"
check "wd kill summary section" yes "$(truthy grep -q '## Watchdog (limits 1s,2s,3s)' "$(logs)"/wdkill-*.summary.md)"
sleep 0.5; check "wd kill terminated pi child" no "$(truthy kill -0 "$(cat "$B/child.pid" 2>/dev/null)")"
check "wd kill .exit is 3" 3 "$(cat "$(logs)/wdkill.exit")"
"$PW" clean wdkill --force >/dev/null 2>&1
# The kill limit (61-119s, never whole minutes) marks this run's timer, so the stray check below
# does not see the timers of real workers on the same machine.
wd_kill_s=$((61 + $$ % 59))
mode success; start_s=$(date +%s)
"$PW" spawn wdfast $T --limits "1s,2s,${wd_kill_s}s" >/dev/null 2>&1; check "wd timer does not delay a fast run (exit)" 0 "$?"
check "wd timer does not delay a fast run (time)" yes "$( [ $(( $(date +%s) - start_s )) -lt 10 ] && echo yes || echo no)"
check "wd no stray timer sleep" no "$(truthy pgrep -f "^sleep ${wd_kill_s}\$")"
"$PW" clean wdfast --force >/dev/null 2>&1

finish
