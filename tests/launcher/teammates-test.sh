#!/bin/bash
# shellcheck disable=SC2086 # $T is a list of options
. "$(dirname "$0")/helper.sh"

echo "== teammates: roles"
TT="$WORK/teamtask.md"; printf '# Task: t\n' > "$TT"
tj() { cat "$PI_PILOT_HOME/teams/app/$1/teammate.json"; }
mode success_nochanges
"$PW" spawn r1 --role researcher --message "where is x?" >/dev/null 2>&1; check "spawn researcher exit 0" 0 "$?"
check "researcher role recorded" researcher "$(tj r1 | jq -r .role)"
check "researcher read access" read "$(tj r1 | jq -r .access)"
check "researcher tools" yes "$(truthy grep -qE -- '--tools read,bash,grep,find,ls( |$)' "$B/last-pi-args")"
check "system prompt file passed" yes "$(truthy grep -qF -- "--append-system-prompt $PI_PILOT_HOME/teams/app/r1/system.md" "$B/last-pi-args")"
check "default model from tier" yes "$(truthy grep -qF -- '--model opencode-go/glm-5.3-flash' "$B/last-pi-args")"
# shellcheck disable=SC2012 # the newest file; its name has no spaces
check "message became task copy" yes "$(truthy grep -qx 'where is x?' "$(ls -t "$PI_PILOT_HOME"/tasks/app/r1-*.md | head -n 1)")"
"$PW" spawn i1 --task "$TT" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "no --role on change task = implementer" implementer "$(tj i1 | jq -r .role)"
check "implementer tools" yes "$(truthy grep -qE -- '--tools read,bash,edit,write,grep,find,ls( |$)' "$B/last-pi-args")"
"$PW" spawn x1 --role nosuchrole --message hi >/dev/null 2>&1; check "unknown role exits 65" 65 "$?"
mkdir -p "$PI_PILOT_HOME/roles"
printf -- '---\nname: badrole\naccess: read\ntools: read,edit\ntier: normal\n---\nbody\n' > "$PI_PILOT_HOME/roles/badrole.md"
"$PW" spawn x2 --role badrole --message hi >/dev/null 2>&1; check "read role with edit exits 65" 65 "$?"
printf -- '---\nname: other\naccess: read\ntools: read\ntier: normal\n---\nbody\n' > "$PI_PILOT_HOME/roles/misnamed.md"
"$PW" spawn x3 --role misnamed --message hi >/dev/null 2>&1; check "role name mismatch exits 65" 65 "$?"
printf -- '---\nname: critic\naccess: read\ntools: read,grep\ntier: mechanical\n---\nOVERRIDE-MARK\n' > "$PI_PILOT_HOME/roles/critic.md"
printf 'EXTRA-MARK\n' > "$WORK/extra.md"
"$PW" spawn c1 --role critic --message review --prompt-file "$WORK/extra.md" >/dev/null 2>&1
check "user role overrides built-in" yes "$(truthy grep -q OVERRIDE-MARK "$PI_PILOT_HOME/teams/app/c1/system.md")"
check "prompt-file appended" yes "$(truthy grep -q EXTRA-MARK "$PI_PILOT_HOME/teams/app/c1/system.md")"
printf -- '---\nname: repl\naccess: read\ntools: read\ntier: normal\nprompt_mode: replace\n---\nREPLACE-MARK\n' > "$PI_PILOT_HOME/roles/repl.md"
"$PW" spawn p1 --role repl --message hi >/dev/null 2>&1
check "replace mode uses --system-prompt" yes "$(truthy grep -q -- '--system-prompt REPLACE-MARK' "$B/last-pi-args")"
"$PW" spawn x4 --task "$TT" --message hi --model opencode-go/glm-5.3-flash >/dev/null 2>&1; check "task and message exits 64" 64 "$?"
for w in r1 i1 c1 p1; do "$PW" clean "$w" --force >/dev/null 2>&1; done
check "clean removes teammate dir" no "$(truthy test -d "$PI_PILOT_HOME/teams/app/r1")"

echo "== teammates: turns"
: > "$B/pi-calls"
"$PW" spawn r2 --role researcher --message "q1" >/dev/null 2>&1
"$PW" send r2 --message "q2" >/dev/null 2>&1; check "send exit 0" 0 "$?"
check "send reuses session" 1 "$(grep -oE -- '--session-id [^ ]+' "$B/pi-calls" | sort -u | wc -l | tr -d ' ')"
check "two pi calls" 2 "$(wc -l < "$B/pi-calls" | tr -d ' ')"
check "turn count" 2 "$(tj r2 | jq -r .turns)"
check "turn 2 prompt" yes "$(truthy grep -q 'This is turn 2' "$B/last-pi-args")"
check "show default = last turn" yes "$(truthy grep -q 'Pi worker: r2' <<<"$("$PW" show r2)")"
check "show --all headers" 2 "$("$PW" show r2 --all | grep -c '^===== turn ')"
"$PW" show r2 --turn 3 >/dev/null 2>&1; check "show missing turn exits 65" 65 "$?"
"$PW" send nobody --message x >/dev/null 2>&1; check "send unknown teammate exits 65" 65 "$?"
"$PW" send r2 >/dev/null 2>&1; check "send without message exits 64" 64 "$?"
mode questions
"$PW" send r2 --message "q3" >/dev/null 2>&1; check "questions turn exit 0" 0 "$?"
check "questions surfaced in summary" yes "$(truthy grep -q 'Which file should change' <<<"$("$PW" show r2)")"
mode research_modify
"$PW" send r2 --message "q4" >/dev/null 2>&1; check "read-role change on later turn exits 3" 3 "$?"
"$PW" clean r2 --force >/dev/null 2>&1

mode success
"$PW" spawn i2 --task "$TT" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
gitc -C "$PI_PILOT_HOME/worktrees/app/i2" add -A && gitc -C "$PI_PILOT_HOME/worktrees/app/i2" commit -qm "orchestrator commit"
mode success_nochanges
"$PW" send i2 --message "fix" >/dev/null 2>&1; check "orchestrator commit between turns ok" 0 "$?"
check "no commit violation reported" no "$(truthy grep -q 'contract violation: workers must not commit' <<<"$("$PW" show i2)")"
check "status shows role and turns" yes "$(truthy grep -qE 'i2 +implementer +2 ' <<<"$("$PW" status)")"
"$PW" clean i2 --force >/dev/null 2>&1

mode sleep
"$PW" spawn b1 --role researcher --message wait >/dev/null 2>&1 &
bp=$!
i=0; while [ $i -lt 100 ] && ! "$PW" status 2>/dev/null | grep -qE 'b1 .* running'; do sleep 0.1; i=$((i + 1)); done
"$PW" send b1 --message more >/dev/null 2>"$WORK/busy.err"; check "send while busy exits 65" 65 "$?"
check "busy message" yes "$(truthy grep -q busy "$WORK/busy.err")"
"$PW" clean b1 --force >/dev/null 2>&1; wait "$bp" 2>/dev/null
mode success_nochanges

if command -v tmux >/dev/null 2>&1; then
  echo "== teammates: tmux turns"
  mode success_nochanges
  "$PW" spawn tm1 --role researcher --message one --tmux >/dev/null 2>&1; "$PW" wait tm1 >/dev/null 2>&1
  check "tmux turn 1 exit" 0 "$?"
  "$PW" send tm1 --message two --tmux >/dev/null 2>&1; "$PW" wait tm1 >/dev/null 2>&1
  check "tmux turn 2 exit" 0 "$?"
  check "tmux window per turn" 2 "$(tmux list-windows -t "=pi-app-tm1" 2>/dev/null | wc -l | tr -d ' ')"
  "$PW" clean tm1 --force >/dev/null 2>&1
fi

echo "== teammates: failed turn launch keeps the teammate"
mode success_nochanges
"$PW" spawn keep1 --role researcher --message one >/dev/null 2>&1
TSTUB="$WORK/tmuxfail"; mkdir -p "$TSTUB"
printf '#!/bin/sh\ncase "$1" in has-session) exit 1 ;; *) exit 1 ;; esac\n' > "$TSTUB/tmux"; chmod +x "$TSTUB/tmux"
( PATH="$TSTUB:$PATH"; "$PW" send keep1 --message two --tmux >/dev/null 2>&1 ); check "failed tmux send exits 65" 65 "$?"
check "failed send keeps worktree" yes "$(truthy test -d "$PI_PILOT_HOME/worktrees/app/keep1")"
check "failed send keeps branch" yes "$(truthy git -C "$WORK/repos/app" rev-parse --verify -q agent/keep1)"
check "failed send keeps turn count" 1 "$(jq -r .turns "$PI_PILOT_HOME/teams/app/keep1/teammate.json")"
"$PW" send keep1 --message three >/dev/null 2>&1; check "send works after failed launch" 0 "$?"
check "turn count after recovery" 2 "$(jq -r .turns "$PI_PILOT_HOME/teams/app/keep1/teammate.json")"
"$PW" clean keep1 --force >/dev/null 2>&1

echo "== teammates: untracked files hidden by git config"
git -C "$WORK/repos/app" config status.showUntrackedFiles no
mode success_nochanges; "$PW" spawn lst $T >/dev/null 2>&1
echo new > "$PI_PILOT_HOME/worktrees/app/lst/loose.txt"
check "list counts a new file that git hides" 1 "$("$PW" status --json 2>/dev/null | jq -r '.[] | select(.worker == "lst") | .changed_files')"
echo loose > "$WORK/repos/app/main-loose.txt"
err=$("$PW" spawn lst2 $T 2>&1 >/dev/null); check "spawn warns about a new file in the main checkout" yes "$(truthy grep -q 'uncommitted changes' <<< "$err")"
rm -f "$WORK/repos/app/main-loose.txt"
mode success; "$PW" spawn rd --role researcher --message "where is x?" >/dev/null 2>&1
check "a read role that creates a file exits 3" 3 "$?"
"$PW" clean rd --force >/dev/null 2>&1; "$PW" clean lst2 --force >/dev/null 2>&1; "$PW" clean lst --force >/dev/null 2>&1
git -C "$WORK/repos/app" config --unset status.showUntrackedFiles

finish
