#!/bin/bash
# Tests for scripts/real-model-check.sh with the fake pi: no model calls, no cost.
# shellcheck disable=SC2016 # the scripts given to the fake pi are written in single quotes on purpose
set -u

REPO_DIR=$(cd "$(dirname "$0")/.." && pwd -P)
SCRIPT="$REPO_DIR/scripts/real-model-check.sh"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/pi-pilot-real-check-tests.XXXXXX")
WORK=$(cd "$WORK" && pwd -P)
trap 'cd /; rm -rf "$WORK"' EXIT
B="$WORK/fakebin"
# The script makes its throwaway directories in TMPDIR: after every run this folder must be empty.
TMPS="$WORK/tmp"
mkdir -p "$B" "$TMPS"
cp "$REPO_DIR/tests/fake-pi" "$B/fake-pi"
chmod +x "$B/fake-pi"
# The pi of the PATH records the pi-pilot settings it was started with, then runs the fake pi.
cat > "$B/pi" <<'WRAP'
#!/bin/bash
printf '%s\n' "${PI_PILOT_MODELS_DEV_URL:-unset}" > "$(dirname "$0")/seen-models-url"
exec "$(dirname "$0")/fake-pi" "$@"
WRAP
chmod +x "$B/pi"
export TMPDIR="$TMPS"
export PATH="$B:$PATH"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
# Nothing of the real pi-pilot state may be read or written by these tests.
export PI_PILOT_HOME="$WORK/not-used"

pass=0; fail=0
check() { if [ "$2" = "$3" ]; then echo "PASS $1"; pass=$((pass + 1)); else echo "FAIL $1: expected '$2', got '$3'"; fail=$((fail + 1)); fi; }
truthy() { if "$@" >/dev/null 2>&1; then echo yes; else echo no; fi; }
mode() { echo "$1" > "$B/mode"; }
script() { printf '%s\n' "$1" > "$B/script"; }
reset_fake() { rm -f "$B/script" "$B/turn" "$B/pi-calls"; mode script; script "$WRITE"; }
tmp_empty() { if [ -z "$(ls -A "$TMPS")" ]; then echo yes; else echo no; fi; }

MODEL="opencode-go/glm-5.3-flash"
TEXT2="Hello from the real model check, turn two"
# Writes greeting.txt with the text of the newest task file (the fake pi reads the TEXT line of it).
WRITE=$(cat <<'FAKE'
task=$(sed -n "s/.* @\([^ ]*\.md\).*/\1/p" "$FAKE_DIR/last-pi-args")
cp "$task" "$FAKE_DIR/last-task"
t=$(awk '/^```$/ {n++; next} n == 1' "$task")
printf '%s\n' "$t" > greeting.txt
FAKE
)

# Runs the script with the arguments given; its output (both streams) is in $out, its exit code in $code.
run_check() { out="$WORK/out.txt"; "$SCRIPT" "$@" >"$out" 2>&1; code=$?; }
out_has() {
  case "$1" in *"
"*) echo "test bug: pattern with a newline: $1" >&2; exit 2 ;; esac
  if grep -qF -- "$1" "$out"; then echo yes; else echo no; fi
}

echo "== all steps ok"
reset_fake
run_check --model "$MODEL" --limits 10,15,20
check "all ok exits 0" 0 "$code"
for step in "ok spawn" "ok send" "ok show" "ok verdict" "ok clean"; do
  check "prints '$step'" yes "$(out_has "$step")"
done
check "prints the cost" yes "$(out_has 'cost: 0.000200 USD')"
check "prints the tokens" yes "$(out_has 'tokens: in 20, out 10')"
check "prints the time" yes "$(out_has 'time: ')"
check "no FAIL line" no "$(out_has 'FAIL ')"
check "throwaway directory removed after success" yes "$(tmp_empty)"
check "the task shows the text alone in a fence, without a prefix" yes \
  "$(truthy sh -c 'grep -qx "$1" "$2" && ! grep -q "TEXT:" "$2"' sh "$TEXT2" "$B/last-task")"

echo "== --keep keeps the directory, the models policy and the verdict"
reset_fake
conf="$WORK/models.conf"
printf 'tier\topencode-go/glm-5.3-flash\tmechanical\n' > "$conf"
run_check --model "$MODEL" --keep --models-conf "$conf"
check "keep exits 0" 0 "$code"
kept=$(sed -n 's/^kept: //p' "$out")
check "keep prints the path" yes "$(truthy test -d "$kept")"
check "keep copies --models-conf into the home" yes "$(truthy cmp -s "$conf" "$kept/home/models.conf")"
check "keep leaves the verdict in the throwaway ratings" yes \
  "$(truthy jq -s -e 'any(.[]; .teammate == "real-check" and .outcome == "accepted")' "$kept/home/ratings/verdicts.jsonl")"
check "keep leaves the summaries of both turns" 2 "$(find "$kept/home/logs/repo" -name 'real-check-*.summary.md' | wc -l | tr -d ' ')"
check "keep removes the worktree" no "$(truthy test -e "$kept/home/worktrees/repo/real-check")"
rm -rf "$kept"
check "tmp stays clean when the directory is kept" yes "$(tmp_empty)"

echo "== a turn with no final response fails, even when pi exits 0"
reset_fake
script "$WRITE
ev '{\"type\":\"message_end\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"stop\",\"content\":[],\"usage\":{\"input\":1,\"output\":1,\"cost\":{\"total\":0.0001}}}}'
ev '{\"type\":\"agent_settled\"}'
exit 0"
run_check --model "$MODEL"
check "no final response exits 1" 1 "$code"
check "no final response is named" yes "$(out_has 'FAIL spawn: turn 1 left no final response')"
check "no final response leaves no tmp" yes "$(tmp_empty)"

echo "== a file that does not change fails, even when pi exits 0"
reset_fake
script ':'
run_check --model "$MODEL"
check "unchanged file exits 1" 1 "$code"
check "unchanged file is named" yes "$(out_has 'FAIL spawn: greeting.txt')"
check "unchanged file leaves no tmp" yes "$(tmp_empty)"

echo "== the second turn must change the file too"
reset_fake
script 'n=$(cat "$FAKE_DIR/turn" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$FAKE_DIR/turn"
if [ "$n" -eq 1 ]; then
'"$WRITE"'
fi'
run_check --model "$MODEL"
check "turn 2 unchanged exits 1" 1 "$code"
check "turn 1 passed before it" yes "$(out_has 'ok spawn')"
check "turn 2 unchanged is named" yes "$(out_has 'FAIL send: greeting.txt')"
check "turn 2 unchanged leaves no tmp" yes "$(tmp_empty)"

echo "== a provider failure stops the run and says so"
reset_fake
mode quota402
run_check --model "$MODEL"
check "provider failure exits 1" 1 "$code"
check "provider failure is named" yes "$(out_has 'FAIL spawn: pi-pilot exited 3')"
check "provider failure prints the failure of the summary" yes "$(out_has '402 Payment Required')"
check "provider failure with no usage says no cost reported" yes "$(out_has 'cost: no cost reported')"
check "provider failure leaves no tmp" yes "$(tmp_empty)"

echo "== a failure prints its content; the path is printed only with --keep"
reset_fake
mode quota402
run_check --model "$MODEL"
check "without --keep no summary path is printed" no "$(out_has 'summary: ')"
check "without --keep the failure says the files are removed" yes "$(out_has 'run again with --keep')"
check "without --keep the failure text is printed" yes "$(out_has '402 Payment Required')"
reset_fake
mode quota402
run_check --model "$MODEL" --keep
check "with --keep the summary path is printed" yes "$(out_has 'summary: ')"
rm -rf "$(sed -n 's/^kept: //p' "$out")"

echo "== the printed failure is cut to about 40 lines"
reset_fake
script "$(cat <<'FAKE'
txt=$(seq 1 100 | sed 's/^/final response line /')
json=$(jq -Rsc '{type: "message_end", message: {role: "assistant", stopReason: "stop", content: [{type: "text", text: .}], usage: {input: 1, output: 1, cost: {total: 0.0001}}}}' <<< "$txt")
ev "$json"
ev '{"type":"agent_settled"}'
exit 0
FAKE
)"
run_check --model "$MODEL"
check "long final response fails the file check" yes "$(out_has 'FAIL spawn: greeting.txt')"
check "long final response: its first line is printed" yes "$(truthy grep -qE '[|] final response line 1$' "$out")"
check "long final response: its last line is cut" no "$(truthy grep -qE 'final response line 100$' "$out")"
check "long final response leaves no tmp" yes "$(tmp_empty)"

echo "== a provider that reports no cost is not shown as 0"
reset_fake
script "$WRITE
ev '{\"type\":\"message_end\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"stop\",\"content\":[{\"type\":\"text\",\"text\":\"## Summary\\\\nno cost\"}],\"usage\":{\"input\":3,\"output\":2}}}'
ev '{\"type\":\"agent_settled\"}'
exit 0"
run_check --model "$MODEL"
check "no cost exits 0" 0 "$code"
check "no cost is said" yes "$(out_has 'cost: no cost reported')"
check "no cost still counts tokens" yes "$(out_has 'tokens: in 6, out 4')"

echo "== a provider that reports cost 0 says so, and may not report one"
reset_fake
script "$(cat <<FAKE
$WRITE
ev '{"type":"message_end","message":{"role":"assistant","stopReason":"stop","content":[{"type":"text","text":"## Summary\\nfree model"}],"usage":{"input":3,"output":2,"cost":{"total":0}}}}'
ev '{"type":"agent_settled"}'
exit 0
FAKE
)"
run_check --model "$MODEL"
check "zero cost exits 0" 0 "$code"
check "zero cost is said with its doubt" yes "$(out_has 'cost: 0 (or not reported by the provider)')"

echo "== the cost is fixed decimals in USD, never scientific or rounded to a false zero"
# Turn 1 reports the costs listed in the file "costs" (one per message); turn 2 reports none.
COST_SCRIPT=$(printf '%s\n' "$WRITE"; cat <<'FAKE'
turnno=$(cat "$FAKE_DIR/turn" 2>/dev/null || echo 0); turnno=$((turnno + 1)); echo "$turnno" > "$FAKE_DIR/turn"
if [ "$turnno" -eq 1 ]; then
  for c in $(cat "$FAKE_DIR/costs"); do
    ev "$(jq -cn --argjson c "$c" '{type: "message_end", message: {role: "assistant", stopReason: "stop", content: [{type: "text", text: "## Summary\nstep"}], usage: {input: 1, output: 1, cost: {total: $c}}}}')"
  done
fi
ev "$(jq -cn '{type: "message_end", message: {role: "assistant", stopReason: "stop", content: [{type: "text", text: "## Summary\nfinal"}], usage: {input: 1, output: 1}}}')"
ev '{"type":"agent_settled"}'
exit 0
FAKE
)
cost_case() { # costs (space separated), the line the output must have
  reset_fake
  echo "$1" > "$B/costs"
  script "$COST_SCRIPT"
  run_check --model "$MODEL"
  check "costs [$1] exit 0" 0 "$code"
  check "costs [$1] print '$2'" yes "$(out_has "$2")"
  check "costs [$1] print no exponent" no "$(out_has 'e-0')"
}
cost_case "0.00005" "cost: 0.000050 USD"
cost_case "0.0000001" "cost: less than 0.000001 USD"
cost_case "0" "cost: 0 (or not reported by the provider)"
cost_case "1.5" "cost: 1.500000 USD"
cost_case "0.00005 0.0000001 0.00002" "cost: 0.000070 USD"

echo "== the cost does not depend on the locale"
comma=""
for l in de_DE.UTF-8 de_DE.utf8 fr_FR.UTF-8 fr_FR.utf8 es_ES.UTF-8 es_ES.utf8 it_IT.UTF-8 pt_BR.UTF-8; do
  if locale -a 2>/dev/null | grep -qx "$l"; then comma="$l"; break; fi
done
if [ -z "$comma" ]; then
  echo "SKIP comma locale: none of the decimal-comma locales is installed here"
else
  reset_fake
  LC_ALL="$comma" run_check --model "$MODEL"
  check "locale $comma: the cost has a dot" yes "$(out_has 'cost: 0.000200 USD')"
fi

echo "== the git variables of the caller cannot reach another repository"
reset_fake
decoy="$WORK/decoy-git"
mkdir -p "$decoy"
git -C "$decoy" init -q -b main
echo keep > "$decoy/README.md"
git -C "$decoy" add README.md
git -C "$decoy" -c user.name=decoy -c user.email=decoy@localhost -c commit.gpgsign=false commit -q -m decoy
gsnap() { (cd "$decoy" && find . | LC_ALL=C sort && find . -type f -exec cksum {} + | LC_ALL=C sort); }
gsnap > "$WORK/git-before.txt"
GIT_DIR="$decoy/.git" GIT_WORK_TREE="$decoy" GIT_INDEX_FILE="$decoy/.git/index" \
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=user.name GIT_CONFIG_VALUE_0=hijack \
  run_check --model "$MODEL" --keep
check "git-variables run exits 0" 0 "$code"
kept=$(sed -n 's/^kept: //p' "$out")
gsnap > "$WORK/git-after.txt"
check "decoy repository is byte for byte the same" yes "$(truthy cmp -s "$WORK/git-before.txt" "$WORK/git-after.txt")"
check "the throwaway repository commits as the check" "pi-pilot real check" "$(git -C "$kept/repo" log -1 --format=%an 2>/dev/null)"
rm -rf "$kept"

echo "== the script cannot run against a launcher that reports another home"
stub="$WORK/stub-checkout"
mkdir -p "$stub/scripts" "$stub/bin"
cp "$SCRIPT" "$stub/scripts/"
cat > "$stub/bin/pi-pilot" <<'STUB'
#!/bin/bash
echo "$*" >> "$(dirname "$0")/calls"
echo "$HOME/.pi-pilot"
STUB
chmod +x "$stub/bin/pi-pilot"
"$stub/scripts/real-model-check.sh" --model "$MODEL" >"$WORK/stub.txt" 2>&1; code=$?
check "wrong home exits 65" 65 "$code"
check "wrong home is named" yes "$(truthy grep -qF 'not the throwaway home' "$WORK/stub.txt")"
check "wrong home runs no other launcher command" "_home" "$(cat "$stub/bin/calls")"
check "wrong home leaves no tmp" yes "$(tmp_empty)"

echo "== the live state of the user is never touched"
reset_fake
decoy="$WORK/decoy-home"
mkdir -p "$decoy/.pi-pilot/logs/old" "$decoy/.pi-pilot/ratings"
echo keep > "$decoy/.pi-pilot/models.conf"
echo old > "$decoy/.pi-pilot/logs/old/x.summary.md"
echo old > "$decoy/.pi-pilot/ratings/verdicts.jsonl"
snap() { (cd "$decoy" && find . | LC_ALL=C sort && find . -type f -exec cksum {} + | LC_ALL=C sort); }
snap > "$WORK/decoy-before.txt"
HOME="$decoy" run_check --model "$MODEL"
snap > "$WORK/decoy-after.txt"
check "decoy run exits 0" 0 "$code"
check "decoy live home is unchanged" yes "$(truthy cmp -s "$WORK/decoy-before.txt" "$WORK/decoy-after.txt")"
check "decoy run used a throwaway home" yes "$(out_has 'ok verdict')"

echo "== the checkout's contract and libraries win over inherited and installed ones"
reset_fake
decoy="$WORK/decoy-contract-home"
mkdir -p "$decoy/.claude/skills/pi-pilot"
echo "DECOY CONTRACT" > "$decoy/.claude/skills/pi-pilot/worker-contract.md"
HOME="$decoy" run_check --model "$MODEL"
check "decoy contract run exits 0" 0 "$code"
check "contract is the one of the checkout" yes "$(truthy grep -qF -- "$REPO_DIR/skill/pi-pilot/worker-contract.md" "$B/last-pi-args")"
check "installed contract of HOME is not used" no "$(truthy grep -qF -- "$decoy" "$B/last-pi-args")"
PI_PILOT_CONTRACT="$decoy/other-contract.md" PI_PILOT_REPO_DIR="$decoy/other-checkout" PI_PILOT_TOOLS="zz-tool" \
  HOME="$decoy" run_check --model "$MODEL"
check "inherited overrides exit 0" 0 "$code"
check "inherited contract is ignored" no "$(truthy grep -qF -- "$decoy/other" "$B/last-pi-args")"
check "inherited repo dir is ignored: extension from the checkout" yes \
  "$(truthy grep -qF -- "$REPO_DIR/extensions/pi-pilot-watchdog.ts" "$B/last-pi-args")"
check "inherited tools are ignored" no "$(truthy grep -qF -- "zz-tool" "$B/last-pi-args")"

echo "== the models catalog URL is kept; the other settings are not"
reset_fake
PI_PILOT_MODELS_DEV_URL="file:///offline/models.dev.json" run_check --model "$MODEL"
check "kept URL run exits 0" 0 "$code"
check "PI_PILOT_MODELS_DEV_URL reaches pi" "file:///offline/models.dev.json" "$(cat "$B/seen-models-url")"

echo "== signals: Ctrl+C to the group, and INT or TERM to the script alone, stop the run promptly"
# wait_file FILE: polls up to 5 s until FILE has content.
wait_file() { local i=0; while [ ! -s "$1" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done; [ -s "$1" ]; }
# alive PID: true while PID runs, not when it is a zombie (ps reports Z for it).
alive() { local st; st=$(ps -o stat= -p "$1" 2>/dev/null | tr -d ' '); [ -n "$st" ] && [ "${st#Z}" = "$st" ]; }
# gone_pid PID: polls up to 5 s until PID no longer runs.
gone_pid() { local i=0; while kill -0 "$1" 2>/dev/null && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done; ! kill -0 "$1" 2>/dev/null; }
for name in group-INT script-INT script-TERM; do
  how=${name%%-*}; sig=${name#*-}
  expect=130; [ "$sig" = TERM ] && expect=143
  reset_fake
  mode hang
  # A job of its own group, as a terminal gives the script. Started from a background subshell instead,
  # Bash would ignore INT for it, as for any background job of a non-interactive shell.
  # When the suite itself runs in the background, INT is already ignored and Bash cannot restore it:
  # perl does, before it becomes the script.
  set -m
  perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV' "$SCRIPT" --model "$MODEL" >"$WORK/$name.txt" 2>&1 &
  spid=$!
  set +m
  # Waits until Pi runs: the second line of the pid file of the run.
  found=""; i=0
  while [ "$i" -lt 100 ] && [ -z "$found" ]; do
    for d in "$TMPS"/pi-pilot-real-check.*; do
      [ -n "$(sed -n 2p "$d/home/logs/repo/real-check.pid" 2>/dev/null)" ] && found="$d"
    done
    [ -n "$found" ] || { sleep 0.1; i=$((i + 1)); }
  done
  pipid=""
  [ -n "$found" ] && pipid=$(sed -n 2p "$found/home/logs/repo/real-check.pid")
  check "$name: Pi was running before the signal" yes "$([ -n "$pipid" ] && echo yes || echo no)"
  if [ "$how" = group ]; then kill "-$sig" -- "-$spid"; else kill "-$sig" "$spid"; fi
  ended=no; i=0
  while [ "$i" -lt 50 ]; do
    if ! alive "$spid"; then ended=yes; break; fi
    sleep 0.1; i=$((i + 1))
  done
  check "$name: ends within 5 s" yes "$ended"
  wait "$spid" 2>/dev/null
  code=$?
  check "$name exits $expect" "$expect" "$code"
  check "$name: no Pi process left" yes "$([ -n "$pipid" ] && gone_pid "$pipid" && echo yes || echo no)"
  check "$name: throwaway directory removed" yes "$([ -n "$found" ] && [ ! -e "$found" ] && echo yes || echo no)"
  check "$name: tmp stays empty" yes "$(tmp_empty)"
done

echo "== signals: one that arrives while the launcher still starts leaves nothing behind"
for wait_s in 0.1 0.3 0.6; do
  reset_fake
  mode hang
  set -m
  perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV' "$SCRIPT" --model "$MODEL" >/dev/null 2>&1 &
  spid=$!
  set +m
  sleep "$wait_s"
  kill -TERM "$spid"; wait "$spid" 2>/dev/null
  sleep 1 # a launcher that was left alive would create its files again
  check "TERM after ${wait_s}s: tmp stays empty" yes "$(tmp_empty)"
done

echo "== the git settings of the user do not change the run"
reset_fake
mkdir -p "$WORK/hooks"; printf '#!/bin/sh\nexit 1\n' > "$WORK/hooks/pre-commit"; chmod +x "$WORK/hooks/pre-commit"
printf '[core]\n\thooksPath = %s\n' "$WORK/hooks" > "$WORK/hooks/.gitconfig"
saved_home="$HOME"; HOME="$WORK/hooks"
run_check --model "$MODEL"
HOME="$saved_home"
check "a global hook that refuses every commit: exit 0" 0 "$code"

echo "== usage errors"
reset_fake
run_check
check "no arguments exits 64" 64 "$code"
check "no arguments prints usage" yes "$(out_has 'Usage:')"
run_check --model
check "--model without value exits 64" 64 "$code"
run_check --model "$MODEL" --bogus
check "unknown argument exits 64" 64 "$code"
run_check --model nomodelslash
check "model without provider exits 64" 64 "$code"
run_check --model "$MODEL" --models-conf "$WORK/absent.conf"
check "unreadable --models-conf exits 65" 65 "$code"
run_check --help
check "--help exits 0" 0 "$code"
check "usage errors leave no tmp" yes "$(tmp_empty)"
check "usage errors never call pi" no "$(truthy test -f "$B/pi-calls")"

echo "== missing tools exit 65"
nopi="$WORK/nopi"
mkdir -p "$nopi"
for t in git jq perl dirname; do ln -s "$(command -v "$t")" "$nopi/$t"; done
out="$WORK/out.txt"
PATH="$nopi" /bin/bash "$SCRIPT" --model "$MODEL" >"$out" 2>&1; code=$?
check "missing pi exits 65" 65 "$code"
check "missing pi is named" yes "$(out_has 'pi is not installed')"
check "missing pi leaves no tmp" yes "$(tmp_empty)"

echo
echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
