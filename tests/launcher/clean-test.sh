#!/bin/bash
# shellcheck disable=SC2086 # $T is a list of options
. "$(dirname "$0")/helper.sh"

echo "== status skips directories that are not workers"
mode success; "$PW" spawn real $T >/dev/null 2>&1
mkdir -p "$PI_PILOT_HOME/worktrees/app/phantom"
mkdir -p "$PI_PILOT_HOME/worktrees/other-repo/cmd" "$PI_PILOT_HOME/worktrees/other-repo/docs"
out=$("$PW" status 2>"$WORK/status.err")
check "status lists the real worker" yes "$(truthy grep -qE '^app +real ' <<< "$out")"
check "status hides a phantom in a worker repo" no "$(truthy grep -qE '^app +phantom ' <<< "$out")"
check "status hides a repo with no workers" no "$(truthy grep -qE '^other-repo ' <<< "$out")"
check "status reports skipped directories on stderr" yes "$(truthy grep -qF 'skipped 3 directories under' "$WORK/status.err")"
check "status stdout has no skip note" no "$(truthy grep -q skipped <<< "$out")"
out2=$("$PW" status --repo other-repo 2>"$WORK/status2.err")
check "status --repo other-repo prints exactly no workers" "no workers" "$out2"
check "status --repo other-repo stderr skipped 2" yes "$(truthy grep -qF 'skipped 2 directories under' "$WORK/status2.err")"
mkdir -p "$PI_PILOT_HOME/worktrees/app/team-only" "$PI_PILOT_HOME/teams/app/team-only"
printf '{"role":"critic","turns":1}' > "$PI_PILOT_HOME/teams/app/team-only/teammate.json"
out3=$("$PW" status 2>/dev/null)
sj() { "$PW" status --json "$@" 2>/dev/null | jq -c "$q"; }
q='.[] | select(.worker == "real") | [.repo, .role, .turns, .state, .exit_code, .model, .changed_files]'
check "status json worker" '["app","implementer",1,"finished",0,"opencode-go/glm-5.3-flash",1]' "$(sj)"
q='.[] | select(.worker == "team-only") | [.role, .turns, .state, .exit_code, .model, .summary]'
check "status json unknown values are null" '["critic",1,"none",null,null,null]' "$(sj)"
q=.; check "status json without workers" '[]' "$(sj --repo other-repo)"
check "status json without a worktrees folder" '[]' "$(PI_PILOT_HOME="$WORK/nohome" "$PW" status --json 2>&1 | jq -c .)"
check "status lists a teammate-only worker" yes "$(truthy grep -qE '^app +team-only +critic ' <<< "$out3")"
"$PW" clean real --force >/dev/null 2>&1
rm -rf "$PI_PILOT_HOME/worktrees/app/phantom" "$PI_PILOT_HOME/worktrees/app/team-only" "$PI_PILOT_HOME/teams/app/team-only" "$PI_PILOT_HOME/worktrees/other-repo"

echo "== clean --force stops a running worker"
rm -f "$B/child.pid"; mode sleep; "$PW" spawn run $T >/dev/null 2>&1 & sp=$!
wait_line "$(logs)/run.pid" 2; wait_line "$B/child.pid" 1
pipid=$(sed -n 2p "$(logs)/run.pid"); child=$(cat "$B/child.pid" 2>/dev/null)
check "pi process running before clean" yes "$(truthy kill -0 "$pipid")"
check "pi child running before clean" yes "$(truthy kill -0 "$child")"
"$PW" clean run >/dev/null 2>&1; check "clean refuses a running worker" 65 "$?"
"$PW" clean run --force >/dev/null 2>&1; check "clean --force on running worker" 0 "$?"
sleep 0.5
check "pi process terminated" no "$(truthy kill -0 "$pipid")"
check "pi child process terminated" no "$(truthy kill -0 "$child")"
wait "$sp" 2>/dev/null

echo "== clean integration safety"
mode success; "$PW" spawn ig $T >/dev/null 2>&1
W="$PI_PILOT_HOME/worktrees/app/ig"
git -C "$W" add -A && gitc -C "$W" commit -qm c1
"$PW" clean ig >/dev/null 2>&1; check "refuses unintegrated branch commit" 65 "$?"
printf '0000000000000000000000000000000000000bad\n' > .git/refs/heads/bad
"$PW" clean ig >/dev/null 2>&1; check "fails closed when rev-list errors" 65 "$?"
rm -f .git/refs/heads/bad
git -C "$W" checkout -q --detach && echo y > "$W/y" && git -C "$W" add y && gitc -C "$W" commit -qm detached
gitc merge -q --no-ff agent/ig -m m1
"$PW" clean ig >/dev/null 2>&1; check "refuses unintegrated detached commit" 65 "$?"
gitc merge -q --no-ff "$(git -C "$W" rev-parse HEAD)" -m m2
"$PW" clean ig >/dev/null 2>&1; check "cleans once everything is integrated" 0 "$?"
check "branch removed" no "$(truthy git show-ref --verify --quiet refs/heads/agent/ig)"

echo "== clean ignores the commits a teammate started from"
mode success
cd "$WORK/repos/app" || exit 1
# par commits its work; kid is spawned from agent/par and makes none. hello.txt, which fake pi
# writes, is already in main, so par needs a file of its own.
"$PW" spawn par $T >/dev/null 2>&1
par_wt="$PI_PILOT_HOME/worktrees/app/par"
echo par >"$par_wt/par.txt"
git -C "$par_wt" add -A && gitc -C "$par_wt" commit -qm par
par_sha=$(git -C "$par_wt" rev-parse --verify --quiet HEAD)
check "par is ahead of main" 1 "$(git -C "$par_wt" rev-list --count main..HEAD)"
"$PW" spawn kid $T --base agent/par >/dev/null 2>&1
K="$PI_PILOT_HOME/worktrees/app/kid"
git -C "$K" clean -fdq
"$PW" clean kid >/dev/null 2>&1; check "clean kid with no own commits exits 0" 0 "$?"
check "agent/kid removed" no "$(truthy git show-ref --verify --quiet refs/heads/agent/kid)"
check "agent/par unchanged" "$par_sha" "$(git -C "$WORK/repos/app" rev-parse --verify agent/par)"
# A kid with one commit of its own still must be refused. The kid inherits par's
# files, so fake pi's rewrite of hello.txt is not a change: add a distinct file.
"$PW" spawn kid2 $T --base agent/par >/dev/null 2>&1
kid2_wt="$PI_PILOT_HOME/worktrees/app/kid2"
echo kid2change > "$kid2_wt/mine.txt"
git -C "$kid2_wt" add -A && gitc -C "$kid2_wt" commit -qm kid2commit
"$PW" clean kid2 >/dev/null 2>&1; check "clean kid2 with own commit exits 65" 65 "$?"
"$PW" clean kid2 --force >/dev/null 2>&1
# A malformed teammate.json disables the base protection, so the commits the child
# started from count as its own unmerged work and it is refused.
"$PW" spawn kid3 $T --base agent/par >/dev/null 2>&1
kid3_wt="$PI_PILOT_HOME/worktrees/app/kid3"
git -C "$kid3_wt" clean -fdq
printf 'not json' > "$PI_PILOT_HOME/teams/app/kid3/teammate.json"
"$PW" clean kid3 >/dev/null 2>&1; check "clean kid3 with bad teammate.json exits 65" 65 "$?"
check "agent/kid3 kept after refusal" yes "$(truthy git show-ref --verify --quiet refs/heads/agent/kid3)"
"$PW" clean kid3 --force >/dev/null 2>&1
# After the parent is gone, agent/kid4 holds the only copy of the base commit, so the
# base protection is disabled and the child is refused as the sole keeper of it.
"$PW" spawn kid4 $T --base agent/par >/dev/null 2>&1
kid4_wt="$PI_PILOT_HOME/worktrees/app/kid4"
git -C "$kid4_wt" clean -fdq
"$PW" clean par --force >/dev/null 2>&1
"$PW" clean kid4 >/dev/null 2>&1; check "clean kid4 after parent removed exits 65" 65 "$?"
check "agent/kid4 kept after refusal" yes "$(truthy git show-ref --verify --quiet refs/heads/agent/kid4)"
for w in par kid kid2 kid3 kid4; do "$PW" clean "$w" --force >/dev/null 2>&1; done

echo "== clean sees new files when git hides untracked files"
git config status.showUntrackedFiles no
mode success; "$PW" spawn hid $T >/dev/null 2>&1
HW="$PI_PILOT_HOME/worktrees/app/hid"
echo lost > "$HW/new-file.txt"
check "the new file is hidden from plain status" "" "$(git -C "$HW" status --porcelain)"
"$PW" clean hid >/dev/null 2>&1; check "clean refuses a new file when untracked files are hidden" 65 "$?"
check "the new file is still there after the refusal" yes "$(truthy test -f "$HW/new-file.txt")"
check "the worktree is kept after the refusal" yes "$(truthy test -d "$HW")"
"$PW" clean hid --force >/dev/null 2>&1

mode success; "$PW" spawn broke $T >/dev/null 2>&1
BW="$PI_PILOT_HOME/worktrees/app/broke"
printf garbage > "$(git -C "$BW" rev-parse --path-format=absolute --git-path index)"
check "git status fails in the broken worktree" no "$(truthy git -C "$BW" status --porcelain)"
err=$("$PW" clean broke 2>&1 >/dev/null); check "clean refuses when git status fails" 65 "$?"
check "the failed status is named, not read as no changes" yes "$(truthy grep -q 'cannot check' <<< "$err")"
check "the broken worktree is kept" yes "$(truthy test -d "$BW")"
"$PW" clean broke --force >/dev/null 2>&1
git config --unset status.showUntrackedFiles

finish
