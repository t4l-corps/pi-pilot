#!/bin/bash
# shellcheck disable=SC2086 # $T is a list of options
# The warning of spawn when the same task already failed, or ended with questions, in this repository.
# Every scenario uses a task text of its own, so the runs of one scenario never show in another.
. "$(dirname "$0")/helper.sh"

M=(--model opencode-go/glm-5.3-flash)
TASKS="$PI_PILOT_HOME/tasks/app"

# task <tag>: a task file with its own text
task() { printf '# Task %s\nDo it\n' "$1" > "$WORK/t-$1.md"; echo "$WORK/t-$1.md"; }
# run <worker> <fake pi mode> <task file> [more options]: one spawn; sets code, out and err
run() {
  local w="$1" m="$2" t="$3"
  shift 3
  mode "$m"
  "$PW" spawn "$w" --task "$t" "${M[@]}" ${@+"$@"} >"$WORK/out" 2>"$WORK/err"; code=$?
}
# sum_of <worker>: the summary of its run
sum_of() { ls "$(logs)/$1"-*.summary.md; }
# ts_of <summary>: the timestamp of a run, the last 15 characters of its name
ts_of() { local b; b=$(basename "$1" .summary.md); echo "${b: -15}"; }
# date_of <ts>: 20270102-100000 -> 2027-01-02 10:00:00
date_of() { local t="$1"; echo "${t:0:4}-${t:4:2}-${t:6:2} ${t:9:2}:${t:11:2}:${t:13:2}"; }
warned() { truthy grep -q 'the same task already ran' "$WORK/err"; }
# retime <worker> <from ts> <to ts>: moves the files of a run to another timestamp, in the home
retime() {
  local ext
  [ "$2" != "$3" ] || return 0
  for ext in .meta .jsonl .summary.md .stderr.log .handoff.json .watchdog.jsonl; do
    [ -e "$(logs)/$1-$2$ext" ] && mv "$(logs)/$1-$2$ext" "$(logs)/$1-$3$ext"
  done
  mv "$TASKS/$1-$2.md" "$TASKS/$1-$3.md"
}

echo "== a failed task started again: the warning, then the run goes on"
t=$(task s1)
run f1 exit7 "$t"; check "first run exits with its code" 7 "$code"
check "first run has no warning" no "$(warned)"
run f2 success "$t"
check "repeat exit code is the run's own" 0 "$code"
check "repeat warns" yes "$(warned)"
check "warning names the worker" yes "$(truthy grep -qF "worker 'f1' on $(date_of "$(ts_of "$(sum_of f1)")")" "$WORK/err")"
check "warning gives the summary path" yes "$(truthy grep -qF "summary: $(sum_of f1)" "$WORK/err")"
check "warning gives the reason" yes "$(truthy grep -qF 'ended with: no assistant message' "$WORK/err")"
check "warning is not on stdout" no "$(truthy grep -q 'the same task already ran' "$WORK/out")"
check "the repeat ran" yes "$(truthy test -f "$(logs)/f2.exit")"
run f3 exit7 "$t"
check "a failing run after a pass is silent" no "$(warned)"
check "a failing run keeps its exit code" 7 "$code"

echo "== a changed task is not the same task"
t=$(task s2); run g1 exit7 "$t"
printf '# Task s2\nDo i!\n' > "$WORK/t-s2b.md"   # the same size as the first, one byte different
run g2 success "$WORK/t-s2b.md"
check "a task changed by one byte is silent" no "$(warned)"
check "changed task exits 0" 0 "$code"

echo "== a first run that passed is silent"
t=$(task s3); run h1 success "$t"; run h2 success "$t"
check "after a pass nothing is printed" no "$(warned)"
check "after a pass exits 0" 0 "$code"

echo "== failed, then passed: the newest run passed"
t=$(task s4); run i1 exit7 "$t"; run i2 success "$t"
check "the repeat of a failure warns" yes "$(warned)"
run i3 success "$t"
check "after a later pass nothing is printed" no "$(warned)"

echo "== passed, then failed: the newest run failed and its summary is given"
t=$(task s5); run j1 success "$t"; run j2 exit7 "$t"
check "a failure after a pass is silent at its own start" no "$(warned)"
run j3 success "$t"
check "the failure after a pass is warned about" yes "$(warned)"
check "the warning names the newest failed run" yes "$(truthy grep -qF "worker 'j2' on " "$WORK/err")"
check "the warning does not name the passed run" no "$(truthy grep -qF "worker 'j1' on " "$WORK/err")"
check "the warning gives its summary" yes "$(truthy grep -qF "summary: $(sum_of j2)" "$WORK/err")"

echo "== provider and connection errors do not count"
t=$(task s6)
run k1 error0 "$t"; run k2 ratelimit429 "$t"; run k3 quota402 "$t"
check "the provider errors exit with a failure" yes "$(truthy test -f "$(logs)/k3.exit")"
run k4 success "$t"
check "only provider errors before: silent" no "$(warned)"
check "only provider errors before: exits 0" 0 "$code"

echo "== a provider error after a real failure: the real failure is warned about"
t=$(task s7); run l1 exit7 "$t"; run l2 quota402 "$t"
check "the provider error run warns about the real failure" yes "$(truthy grep -qF "summary: $(sum_of l1)" "$WORK/err")"
run l3 success "$t"
check "and the next one too" yes "$(truthy grep -qF "summary: $(sum_of l1)" "$WORK/err")"
check "and not about the provider error" no "$(truthy grep -qF "summary: $(sum_of l2)" "$WORK/err")"

echo "== a handoff that ends with questions (BLOCKED) warns"
t=$(task s8)
printf '## Summary\nNeed input.\n\n```handoff\n%s\n```\n' \
  '{"status":"BLOCKED","modified_files":[],"verification_evidence":[],"blocker_summary":"which config file should change?","inferences":[]}' > "$B/answer"
rm -f "$B/events"
run m1 handoff "$t"; check "a BLOCKED run exits 0" 0 "$code"
run m2 success "$t"
check "the repeat warns about the BLOCKED run" yes "$(truthy grep -qF 'ended with: handoff status BLOCKED: which config file should change?' "$WORK/err")"

echo "== a watchdog kill counts; a length cut counts"
t=$(task s9)
mode hang; "$PW" spawn wdk --task "$t" "${M[@]}" --limits 1s,2s,3s >"$WORK/out" 2>"$WORK/err"; code=$?
check "watchdog kill exits 3" 3 "$code"
run n1 success "$t"
check "the repeat warns about the watchdog" yes "$(truthy grep -qF 'ended with: watchdog: turn killed after 0m3s' "$WORK/err")"
t=$(task s10); run o1 length "$t"; run o2 success "$t"
check "a length cut warns with its reason" yes "$(truthy grep -qF 'ended with: assistant stopReason=length' "$WORK/err")"

echo "== a run cleaned with clean --force still counts"
t=$(task s11); run p1 exit7 "$t"
"$PW" clean p1 --force >/dev/null 2>&1; check "clean exits 0" 0 "$?"
check "clean keeps the summary" yes "$(truthy test -f "$(sum_of p1)")"
run p2 success "$t"
check "the repeat still warns" yes "$(truthy grep -qF "summary: $(sum_of p1)" "$WORK/err")"

echo "== the same task in another repository is silent"
t=$(task s12); run q1 exit7 "$t"
mkrepo "$WORK/repos/other"
mode success
(cd "$WORK/repos/other" && "$PW" spawn q2 --task "$t" "${M[@]}" >"$WORK/out" 2>"$WORK/err"); code=$?
check "another repository is silent" no "$(warned)"
check "another repository exits 0" 0 "$code"

echo "== worker names with dashes and digits"
t=$(task s13)
run run-20200101-000000-x exit7 "$t"; run fix-2-api success "$t"
check "the name with a timestamp-like part is kept whole" yes "$(truthy grep -qF "worker 'run-20200101-000000-x' on " "$WORK/err")"
check "its summary is given" yes "$(truthy grep -qF "summary: $(sum_of run-20200101-000000-x)" "$WORK/err")"

echo "== two runs in the same second: the one that finished last decides"
t=$(task s14)
run zz-tie exit7 "$t"; run aa-tie success "$t"
ts2=$(ts_of "$(sum_of aa-tie)")
# Give the failed run the timestamp of the passed one, and make it finish first (older summary).
retime zz-tie "$(ts_of "$(sum_of zz-tie)")" "$ts2"
touch -t 202601010000 "$(logs)/zz-tie-$ts2.summary.md"
run mm-tie success "$t"
check "the run that finished last is a pass: silent" no "$(warned)"
# Now the failed run finished last, in the same second as the passed ones.
ts3=$(ts_of "$(sum_of mm-tie)")
retime mm-tie "$ts3" "$ts2"
touch -t 203001010000 "$(logs)/zz-tie-$ts2.summary.md"
run nn-tie success "$t"
check "the failed run that finished last is warned about" yes "$(truthy grep -qF "worker 'zz-tie' on " "$WORK/err")"

echo "== judges, QA and compare contestants repeat a task on purpose"
t=$(task s15); run r1 exit7 "$t"
run r2 exit7 "$t" --role judge
check "the judge role is silent" no "$(warned)"
run r3 exit7 "$t" --role qa
check "the qa role is silent" no "$(warned)"
mode exit7
out=$("$PW" compare cmp15 --role implementer --task "$t" --models opencode-go/glm-5.3-flash,opencode-go/kimi-k2.7-code 2>&1)
check "compare contestants are silent" no "$(truthy grep -q 'the same task already ran' <<<"$out")"
check "compare contestants wrote no warning to their logs" no "$(truthy grep -q 'the same task already ran' "$PI_PILOT_HOME"/groups/app/cmp15/*.out)"
run r4 success "$t"
check "a normal spawn of the same text does warn (control)" yes "$(warned)"

echo "== an auth error on stderr with no answer is a provider error"
t=$(task s17); run v1 authstderr "$t"
check "the auth failure keeps the exit code of Pi" 1 "$code"
run v2 success "$t"
check "the repeat after an auth failure is silent" no "$(warned)"

echo "== broken files never stop the spawn nor print noise"
t=$(task s16); run u1 exit7 "$t"
printf 'garbage\n' > "$(sum_of u1)"
run u2 success "$t"
check "a summary without an exit code is ignored: exit 0" 0 "$code"
check "a summary without an exit code is silent" no "$(warned)"
check "no tool noise on stderr" no "$(truthy grep -qE 'jq|sed|cmp|find|No such|not found' "$WORK/err")"

echo "== an interrupted run does not count: the older real failure is still warned about"
t=$(task s18); run x1 exit7 "$t"; run x2 exit130 "$t"
check "an interrupted run exits with 130" 130 "$code"
run x3 exit143 "$t"
check "a run stopped by TERM exits with 143" 143 "$code"
run x4 success "$t"
check "after two interrupted runs the real failure is warned about" yes "$(truthy grep -qF "summary: $(sum_of x1)" "$WORK/err")"
check "and not about the interrupted one" no "$(truthy grep -qF "summary: $(sum_of x2)" "$WORK/err")"

echo "== a watchdog cut with no handoff block counts as questions"
t=$(task s19); run y1 success "$t"
printf '{"event":"cut","reason":"3 failures of the same call"}\n' >> "$(logs)/y1-$(ts_of "$(sum_of y1)").watchdog.jsonl"
run y2 success "$t"
check "the repeat warns about the cut run" yes "$(truthy grep -qF "worker 'y1' on " "$WORK/err")"
check "the cut run's reason is the watchdog's" yes "$(truthy grep -qF 'ended with: watchdog cut: 3 failures of the same call' "$WORK/err")"

echo "== exit 0 with no handoff block and no cut is not questions"
t=$(task s20); mode handoff
printf '## Summary\nDone, without a block.\n' > "$B/answer"; rm -f "$B/events"
run a1 handoff "$t"; check "the run without a block exits 0" 0 "$code"
run a2 success "$t"
check "the repeat after it is silent" no "$(warned)"

echo "== failed compare contestants are history for a normal spawn"
t=$(task s21); mode exit7
"$PW" compare cmph --role implementer --task "$t" --models opencode-go/glm-5.3-flash,opencode-go/kimi-k2.7-code >/dev/null 2>&1
run b1 success "$t"
check "the normal spawn warns about a contestant" yes "$(truthy grep -qF "worker 'cmph-" "$WORK/err")"

echo "== the compare marker stays with spawn and never reaches the worker"
t=$(task s22); mode success
"$PW" compare cmpk --role implementer --task "$t" --models opencode-go/glm-5.3-flash,opencode-go/kimi-k2.7-code >/dev/null 2>&1
check "a compare contestant's Pi does not see the marker" unset "$(cat "$B/last-compare-env")"

echo "== a cut followed by an explicit PASS handoff is a pass"
t=$(task s23); mode handoff
printf '## Summary\nDone.\n\n```handoff\n%s\n```\n' '{"status":"PASS","modified_files":[],"verification_evidence":[],"blocker_summary":null,"inferences":[]}' > "$B/answer"
rm -f "$B/events"
run pt1 handoff "$t"; check "the PASS run exits 0" 0 "$code"
printf '{"event":"cut","reason":"3 failures of the same call"}\n' >> "$(logs)/pt1-$(ts_of "$(sum_of pt1)").watchdog.jsonl"
run pt2 success "$t"
check "the repeat after a cut that passed is silent" no "$(warned)"

echo "== without the repeat library, spawn starts as before"
t=$(task s24); run c1 exit7 "$t"
rm -rf "$WORK/clone"; cp -R "$REPO_DIR" "$WORK/clone"; rm -f "$WORK/clone/lib/pi-pilot-repeat.sh"
mode success
"$WORK/clone/bin/pi-pilot" spawn c2 --task "$t" "${M[@]}" >"$WORK/out" 2>"$WORK/err"; code=$?
check "spawn exits 0 without the library" 0 "$code"
check "no warning without the library" no "$(warned)"
check "no error noise without the library" no "$(truthy grep -q 'not found' "$WORK/err")"

finish
