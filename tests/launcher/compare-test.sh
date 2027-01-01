#!/bin/bash
# shellcheck disable=SC2086 # $T is a list of options
. "$(dirname "$0")/helper.sh"

echo "== compare and verdict"
# Earlier sections replace models.txt, mark providers exhausted and change auth; start clean.
rm -rf "$PI_PILOT_HOME/state" "$PI_PILOT_HOME/models.conf"
rm -f "$B"/mode-* "$B"/auth-opencode-go
cat > "$B/models.txt" <<'EOF'
opencode-go     glm-5.3-flash                1M       128K     yes       no
opencode-go     kimi-k2.7-code               256K     64K      yes       no
opencode-go     kimi-k3                      1M       1M       yes       no
EOF
mode success
# Earlier sections committed the same hello.txt; remove it so contestant A has a diff.
git -C "$WORK/repos/app" rm -q --ignore-unmatch hello.txt && gitc -C "$WORK/repos/app" commit -q --allow-empty -m "compare fixture"
GM=opencode-go/glm-5.3-flash; KM=opencode-go/kimi-k2.7-code; JM=opencode-go/kimi-k3
printf '# Task: add hello\n\nCreate hello.txt.\n' > "$WORK/cmp-task.md"
echo success_nochanges > "$B/mode-opencode-go_kimi-k2.7-code"
out=$("$PW" compare cg --role implementer --task "$WORK/cmp-task.md" --models "$GM,$KM" 2>&1); code=$?
check "compare exit 0" 0 "$code"
G="$PI_PILOT_HOME/groups/app/cg"
check "compare letters" "A B" "$(jq -r '[.contestants[].letter] | join(" ")' "$G/group.json")"
check "compare models order" "$GM $KM" "$(jq -r '[.contestants[].model] | join(" ")' "$G/group.json")"
check "compare teammates" yes "$( [ -d "$PI_PILOT_HOME/worktrees/app/cg-a" ] && [ -d "$PI_PILOT_HOME/worktrees/app/cg-b" ] && echo yes || echo no)"
check "compare cost recorded" 0.0001 "$(jq -r '.contestants[0].cost' "$G/group.json")"
check "compare no judge" null "$(jq -c .judge_opinion "$G/group.json")"
check "compare bundle blind" no "$(grep -q -e glm-5.3-flash -e kimi-k2.7-code -e opencode-go "$G/bundle.md" && echo yes || echo no)"
check "compare bundle A diff" yes "$(grep -q 'hello.txt' "$G/bundle.md" && echo yes || echo no)"
check "compare bundle sections" 2 "$(grep -c '^## Contestant ' "$G/bundle.md")"
check "summary has role" yes "$(grep -q '^- Role: implementer$' "$(logs)/cg-a-$(cat "$(logs)/cg-a.latest").summary.md" && echo yes || echo no)"
"$PW" compare cg --role implementer --task "$WORK/cmp-task.md" --models "$GM,$KM" >/dev/null 2>&1; check "compare duplicate group" 65 "$?"
"$PW" compare c1 --role implementer --task "$WORK/cmp-task.md" --models "$GM" >/dev/null 2>&1; check "compare one model" 64 "$?"
"$PW" compare c5 --role implementer --task "$WORK/cmp-task.md" --models "$GM,$KM,$JM,a/b,c/d" >/dev/null 2>&1; check "compare five models" 64 "$?"
"$PW" compare cd --role implementer --task "$WORK/cmp-task.md" --models "$GM,$GM" >/dev/null 2>&1; check "compare duplicate model" 64 "$?"
"$PW" compare cm --role implementer --task "$WORK/cmp-task.md" --models "$GM,opencode-go/muse-spark-x" >/dev/null 2>&1; check "compare muse spark" 65 "$?"
check "compare refusal leaves no group" no "$( [ -e "$PI_PILOT_HOME/groups/app/cm/group.json" ] && echo yes || echo no)"

echo exit7 > "$B/mode-opencode-go_glm-5.3-flash"
"$PW" compare ce1 --role implementer --task "$WORK/cmp-task.md" --models "$GM,$KM" >/dev/null 2>&1; check "compare one failure -> 0" 0 "$?"
echo length > "$B/mode-opencode-go_kimi-k2.7-code"
"$PW" compare ce2 --role implementer --task "$WORK/cmp-task.md" --models "$GM,$KM" >/dev/null 2>&1; check "compare all fail -> first code" 7 "$?"
rm -f "$B"/mode-*

printf 'Both work.\n\n```verdict\nranking: B, A\nscores: A correctness=3 completeness=3 scope=5 quality=3; B correctness=5 completeness=4 scope=5 quality=4\nrationale: B is cleaner (hello.txt:1).\n```\n' > "$B/judge-text"
echo judge > "$B/mode-opencode-go_kimi-k3"
out=$("$PW" compare cj --role implementer --message "add hello" --models "$GM,$KM" --judge "$JM" 2>&1); code=$?
G="$PI_PILOT_HOME/groups/app/cj"
check "judge compare exit" 0 "$code"
check "judge ranking parsed" '[["B"],["A"]]' "$(jq -c .judge_opinion.ranking "$G/group.json")"
check "judge rationale" "B is cleaner (hello.txt:1)." "$(jq -r .judge_opinion.rationale "$G/group.json")"
check "judge recorded" "cj-judge $JM" "$(jq -r '"\(.judge.name) \(.judge.model)"' "$G/group.json")"
check "judge family warning" yes "$(printf '%s' "$out" | grep -q 'same model family (kimi)' && echo yes || echo no)"
check "judge task has bundle" yes "$(grep -q '^## Contestant A' "$G/judge-task.md" && echo yes || echo no)"
check "judge task blind" no "$(grep -q -e glm-5.3-flash -e kimi-k2.7-code "$G/judge-task.md" && echo yes || echo no)"
printf 'No block here.\n' > "$B/judge-text"
"$PW" compare cj2 --role implementer --message "add hello" --models "$GM,$KM" --judge "$JM" >/dev/null 2>&1
check "judge missing block" "no fenced verdict block in the judge response" "$(jq -r .judge_opinion.error "$PI_PILOT_HOME/groups/app/cj2/group.json")"
printf '```verdict\nranking: B, Z\n```\n' > "$B/judge-text"
"$PW" compare cj3 --role implementer --message "add hello" --models "$GM,$KM" --judge "$JM" >/dev/null 2>&1; check "judge malformed not fatal" 0 "$?"
check "judge malformed block" yes "$(jq -r .judge_opinion.error "$PI_PILOT_HOME/groups/app/cj3/group.json" | grep -q 'every contestant' && echo yes || echo no)"
rm -f "$B"/mode-* "$B/judge-text"

"$PW" verdict cj --ranking "B, A" --tag tests >/dev/null 2>&1; check "verdict cli rc" 0 "$?"
check "verdict cli line" "compare cj true" "$(tail -n1 "$PI_PILOT_HOME/ratings/verdicts.jsonl" | jq -r '"\(.kind) \(.group) \(.judge_agreed)"')"
"$PW" verdict cg-a --outcome accepted >/dev/null 2>&1; check "verdict single cli rc" 0 "$?"
check "verdict single cli line" "single implementer $GM" "$(tail -n1 "$PI_PILOT_HOME/ratings/verdicts.jsonl" | jq -r '"\(.kind) \(.role) \(.model)"')"
printf 'a model x lm1-fast lm1 loc/lm1\n' > "$WORK/redact.txt"
bash -c '. "$1/lib/pi-pilot-compare.sh"; _redact "$2" loc/lm1 loc/model loc/lm1-fast' _ "$REPO_DIR" "$WORK/redact.txt"
check "compare redact ids" "a [model] x [model] [model] [model]" "$(cat "$WORK/redact.txt")"
printf 'KIMI-K3 by Opencode-Go/Kimi-K3\n' > "$WORK/redact2.txt"
bash -c '. "$1/lib/pi-pilot-compare.sh"; _redact "$2" opencode-go/kimi-k3' _ "$REPO_DIR" "$WORK/redact2.txt"
check "compare redact ignores case" "[model] by [model]" "$(cat "$WORK/redact2.txt")"
printf '  ```verdict\r\n  ranking: B, A\r\n  scores: A=1\r\n  rationale: fine\r\n  ```\r\n' > "$WORK/judge-crlf.txt"
check "compare judge crlf and indent" '{"ranking":[["B"],["A"]],"scores":"A=1","rationale":"fine"}' \
  "$(bash -c '. "$1/lib/pi-pilot-ratings.sh"; . "$1/lib/pi-pilot-compare.sh"; _parse_judge "$2" "A B"' _ "$REPO_DIR" "$WORK/judge-crlf.txt")"
cbase=$(gitc -C "$WORK/repos/app" rev-parse HEAD); gitc -C "$WORK/repos/app" worktree add -q --detach "$WORK/cdff" HEAD
( cd "$WORK/cdff" && echo one > done.txt && git add done.txt && git -c user.name=t -c user.email=t@example.com commit -qm c && echo two > "año b.txt" )
cdiff=$(bash -c '. "$1/lib/pi-pilot-compare.sh"; _contestant_diff "$2" full "$3"' _ "$REPO_DIR" "$WORK/cdff" "$cbase")
check "compare diff includes commits" yes "$(printf '%s' "$cdiff" | grep -q '^+one' && echo yes || echo no)"
check "compare diff includes non-ascii names" yes "$(printf '%s' "$cdiff" | grep -q '^+two' && echo yes || echo no)"
gitc -C "$WORK/repos/app" worktree remove --force "$WORK/cdff"
printf 'loc             lm1                          128K     32K      yes       no\nloc             lm2                          128K     32K      yes       no\n' >> "$B/models.txt"
rm -rf "$PI_PILOT_HOME/state"; "$PW" models set local loc on >/dev/null 2>&1
echo slow > "$B/mode-loc_lm1"; echo slow > "$B/mode-loc_lm2"; rm -f "$B/trace"
"$PW" compare cl --role implementer --message "hi" --models "loc/lm1,loc/lm2" >/dev/null 2>&1; check "compare local rc" 0 "$?"
check "compare local runs one at a time" "start loc/lm1,end loc/lm1,start loc/lm2,end loc/lm2" "$(paste -sd, "$B/trace")"
# An interrupted compare stops every model it started, and the group can be run again.
echo hang > "$B/mode-opencode-go_glm-5.3-flash"; echo hang > "$B/mode-loc_lm1"
for s in TERM INT; do
  perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV' "$PW" compare "ci$s" --role implementer --message "hi" \
    --models "opencode-go/glm-5.3-flash,loc/lm1" >/dev/null 2>"$WORK/ci.err" &
  cpid=$!; i=0
  while [ $i -lt 100 ] && [ -z "$(sed -n 2p "$PI_PILOT_HOME/logs/app/ci$s-b.pid" 2>/dev/null)" ]; do sleep 0.1; i=$((i + 1)); done
  p1=$(sed -n 2p "$PI_PILOT_HOME/logs/app/ci$s-a.pid" 2>/dev/null); p2=$(sed -n 2p "$PI_PILOT_HOME/logs/app/ci$s-b.pid" 2>/dev/null)
  check "compare $s both models were running" yes "$(kill -0 "$p1" 2>/dev/null && kill -0 "$p2" 2>/dev/null && echo yes || echo no)"
  kill -"$s" "$cpid"; wait "$cpid"; code=$?
  [ "$s" = TERM ] && want=143 || want=130
  check "compare $s exit code" "$want" "$code"
  check "compare $s stops both models" no "$( { kill -0 "$p1" || kill -0 "$p2"; } 2>/dev/null && echo yes || echo no)"
  check "compare $s says how to clean" yes "$(grep -q "clean ci$s-a" "$WORK/ci.err" && echo yes || echo no)"
  "$PW" clean "ci$s-a" --force >/dev/null 2>&1; "$PW" clean "ci$s-b" --force >/dev/null 2>&1
done
echo success > "$B/mode-opencode-go_glm-5.3-flash"; echo success > "$B/mode-loc_lm1"; echo hang > "$B/mode-opencode-go_kimi-k3"
"$PW" compare cij --role implementer --message "hi" --models "opencode-go/glm-5.3-flash,loc/lm1" --judge opencode-go/kimi-k3 >/dev/null 2>"$WORK/cij.err" &
cpid=$!; i=0
while [ $i -lt 200 ] && [ -z "$(sed -n 2p "$PI_PILOT_HOME/logs/app/cij-judge.pid" 2>/dev/null)" ]; do sleep 0.1; i=$((i + 1)); done
p1=$(sed -n 2p "$PI_PILOT_HOME/logs/app/cij-judge.pid" 2>/dev/null)
check "compare judge was running" yes "$(kill -0 "$p1" 2>/dev/null && echo yes || echo no)"
kill -TERM "$cpid"; wait "$cpid"; check "compare interrupted judge exit code" 143 "$?"
check "compare stops the judge" no "$(kill -0 "$p1" 2>/dev/null && echo yes || echo no)"
check "compare interrupted judge points to verdict" yes "$(grep -q 'verdict cij --ranking' "$WORK/cij.err" && echo yes || echo no)"
for w in cij-a cij-b cij-judge; do "$PW" clean "$w" --force >/dev/null 2>&1; done
"$PW" compare ciINT --role implementer --message "hi" --models "opencode-go/glm-5.3-flash,loc/lm1" >/dev/null 2>&1
check "compare can be run again after an interrupt" 0 "$?"
"$PW" clean ciINT-a --force >/dev/null 2>&1; "$PW" clean ciINT-b --force >/dev/null 2>&1
for w in cl-a cl-b; do "$PW" clean "$w" --force >/dev/null 2>&1; done
rm -f "$B"/mode-* "$B/trace" "$PI_PILOT_HOME/models.conf"; rm -rf "$PI_PILOT_HOME/state"
for w in cg-a cg-b cj-a cj-b cj-judge cj2-a cj2-b cj2-judge cj3-a cj3-b cj3-judge ce1-a ce1-b ce2-a ce2-b; do "$PW" clean "$w" --force >/dev/null 2>&1; done

finish
