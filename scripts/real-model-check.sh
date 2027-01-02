#!/usr/bin/env bash
# Checks pi-pilot end to end with the real pi, before a release. A person runs it by hand with the
# model of their choice; CI never does, because it would spend money. It works only in a throwaway
# directory (its own state home and git repository), removed at the end unless --keep.
#
# Usage: scripts/real-model-check.sh --model <provider/model> [--limits <l>] [--models-conf <file>] [--keep]
#   --model <provider/model>  the model of the teammate, for example opencode-go/glm-5.3-flash
#   --limits <l>              turn limits, as for spawn (default 10,15,20: enough for a slow local model)
#   --models-conf <file>      model policy copied into the throwaway home (local providers, extensions)
#   --keep                    keep the throwaway directory and print its path

set -u -o pipefail

usage() { sed -n '/^# Usage/,/^$/s/^# \{0,1\}//p' "$0"; }
usage_die() { echo "real-model-check: $*" >&2; usage >&2; exit 64; }
die() { echo "real-model-check: error: $*" >&2; exit 65; }

model="" limits="10,15,20" models_conf="" keep=0
while [ $# -gt 0 ]; do
  case "$1" in
    --model|--limits|--models-conf)
      [ $# -ge 2 ] && [ -n "$2" ] || usage_die "missing value for $1"
      case "$1" in
        --model) model="$2" ;;
        --limits) limits="$2" ;;
        *) models_conf="$2" ;;
      esac
      shift 2 ;;
    --keep) keep=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage_die "unknown argument: $1" ;;
  esac
done
[ -n "$model" ] || usage_die "missing --model <provider/model>"
case "$model" in ?*/?*) ;; *) usage_die "--model must be <provider>/<id>, got '$model'" ;; esac

# Git variables of the caller (a hook sets GIT_DIR, for example) would send every git call of the
# script to another repository: drop all of them (`git rev-parse --local-env-vars` lists GIT_* only).
for v in $(env | sed -n 's/^\(GIT_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$v"; done
# The git settings of the user, such as a global hook or signed commits, must not change the run.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

for tool in git jq perl pi; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool is not installed or not on PATH"
done
if [ -n "$models_conf" ] && [ ! -r "$models_conf" ]; then die "cannot read $models_conf"; fi

# The launcher of this checkout, whatever the current directory is.
ROOT=$(cd "$(dirname "$0")/.." && pwd -P) || die "cannot find the checkout"
LAUNCHER="$ROOT/bin/pi-pilot"
[ -f "$LAUNCHER" ] || die "bin/pi-pilot not found in $ROOT"

# An inherited setting (a live state home, a repository, a limit) would change the run: drop them all,
# except the models catalog URL, which offline checks need. PI_PILOT_REPO_DIR is dropped too, so the
# launcher takes its libraries and roles from this checkout.
for v in $(env | sed -n 's/^\(PI_PILOT_[A-Za-z0-9_]*\)=.*/\1/p'); do
  case "$v" in PI_PILOT_MODELS_DEV_URL) ;; *) unset "$v" ;; esac
done
# The contract of this checkout, not the one installed in HOME (which is kept for the accounts of Pi).
export PI_PILOT_CONTRACT="$ROOT/skill/pi-pilot/worker-contract.md"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/pi-pilot-real-check.XXXXXX") || die "cannot create a temporary directory"
WORK=$(cd "$WORK" && pwd -P)
PH="$WORK/home"; REPO="$WORK/repo"; REPO_NAME=repo; NAME=real-check
WT="$PH/worktrees/$REPO_NAME/$NAME"
TEXT1="Hello from the real model check, turn one"
TEXT2="Hello from the real model check, turn two"
START=$SECONDS

# Removes the worker of this run; a worker still running is stopped first.
clean_worker() { [ -d "$REPO/.git" ] && (cd "$REPO" && "$LAUNCHER" clean "$NAME" --force) >/dev/null 2>&1; return 0; }

# Leaves nothing behind, also after a failure or Ctrl+C, unless --keep.
# shellcheck disable=SC2329 # run by the EXIT trap below
cleanup() {
  clean_worker
  if [ "$keep" -eq 1 ]; then echo "kept: $WORK" >&2; else rm -rf "$WORK"; fi
}
# Ctrl+C or TERM: the worker is stopped here, and the directory is removed by cleanup. The turns run in
# the background and are waited for, so the trap runs at once, also for a signal sent to the script
# alone. A background job ignores INT in a non-interactive shell, so the launcher does not see Ctrl+C
# itself; this trap stops it. The launcher must be gone before the cleaning: one that is still
# starting would create its files again.
turn_pid=""
# shellcheck disable=SC2329 # run by the traps below
stop_turn() { [ -z "$turn_pid" ] || { kill "$turn_pid" 2>/dev/null; wait "$turn_pid" 2>/dev/null; }; clean_worker; }
trap 'stop_turn; exit 130' INT
trap 'stop_turn; exit 143' TERM
trap cleanup EXIT

mkdir -p "$PH" "$REPO" || die "cannot create $WORK"
export PI_PILOT_HOME="$PH"
# The launcher must agree that its state is the throwaway one before anything is written.
got=$("$LAUNCHER" _home 2>/dev/null) || got=""
[ "$got" = "$PH" ] || die "pi-pilot state is $got, not the throwaway home; nothing was run"

git -C "$REPO" init -q -b main || die "git init failed"
git -C "$REPO" config user.name "pi-pilot real check"
git -C "$REPO" config user.email "real-check@localhost"
echo "real model check" > "$REPO/README.md"
git -C "$REPO" add README.md || die "cannot stage the test repository"
git -C "$REPO" -c commit.gpgsign=false commit -q -m "init" || die "cannot create the test repository"
if [ -n "$models_conf" ]; then cp "$models_conf" "$PH/models.conf" || die "cannot copy $models_conf"; fi

# The task of one turn, in the shape of skill/pi-pilot/task-template.md. The fenced block is the greeting.
write_task() { # file text
  cat > "$1" <<'TASK'
# Task: write greeting.txt

## Objective

Create `greeting.txt` in the repository root. Its content must be exactly the text in the block below, and nothing else:

```
@TEXT@
```

## Allowed files

- `greeting.txt` (create)

## Forbidden files

- `README.md`, and every other file not listed above

## Acceptance criteria

- [ ] `greeting.txt` contains exactly the text of the block above
- [ ] No other file changes

## Required commands

None.

## Response format

Follow the "Final response format" in the worker contract.
TASK
  sed "s/@TEXT@/$2/" "$1" > "$1.tmp" && mv -f "$1.tmp" "$1"
}

# Prints the last lines of a log of one step, indented, so a failure can be read here.
log_tail() { [ -f "$1" ] && tail -n 5 "$1" | sed 's/^/  | /'; return 0; }

# Path of the summary of the last turn of the worker, while its state is still there.
latest_summary() {
  local ts
  ts=$(cat "$PH/logs/$REPO_NAME/$NAME.latest" 2>/dev/null) || return 1
  echo "$PH/logs/$REPO_NAME/$NAME-$ts.summary.md"
}

# The "Failure:" text of a summary, between its first two fences.
failure_block() {
  awk '/^Failure:$/ {on = 1; fence = 0; next} on && /^```/ {fence++; if (fence == 2) exit; next} on {print}' "$1"
}

# The final response of a turn: the text under "## Final worker response" in its summary.
final_response() {
  awk '/^## Final worker response$/ {on = 1; next} /^## Working tree changes/ {on = 0} on {print}'
}

# The final response of one turn, as shown by show.
turn_response() { (cd "$REPO" && "$LAUNCHER" show "$NAME" --turn "$1" 2>/dev/null) | final_response; }

# True when a final response has text. "_no assistant message_" is what the summary writes when Pi
# left no message, so it does not count.
has_text() {
  local t
  t=$(printf '%s' "$1" | tr -d ' \t\r\n')
  [ -n "$t" ] && [ "$t" != "_noassistantmessage_" ]
}

# True when greeting.txt holds the text. One trailing newline more or less does not matter: $(cat)
# drops the newlines at the end of the file.
greeting_is() { [ -f "$WT/greeting.txt" ] && [ "$(cat "$WT/greeting.txt")" = "$1" ]; }

# Prints the cost and the tokens of every turn so far, from the events Pi wrote. A provider that
# reports no cost is said so, never shown as 0.
print_cost() {
  local row reported positive micro input output
  row=$(cat "$PH/logs/$REPO_NAME"/*.jsonl 2>/dev/null | jq -Rr '
    [inputs | fromjson? | objects | select(.type == "message_end" and .message.role == "assistant")
      | .message.usage? // {}] as $u
    | [ ([$u[] | .cost.total? | numbers] | length > 0),
        (([$u[] | .cost.total? | numbers] | add // 0) > 0),
        (([$u[] | .cost.total? | numbers] | add // 0) * 1000000 | round),
        ([$u[] | .input? | numbers] | add // 0),
        ([$u[] | .output? | numbers] | add // 0) ] | @tsv' 2>/dev/null)
  IFS=$'\t' read -r reported positive micro input output <<< "$row"
  # The message follows the sum before rounding. The number is built from whole millionths, so it
  # has no exponent and no locale decimal separator.
  if [ "$reported" != true ]; then echo "cost: no cost reported"
  elif [ "$positive" != true ]; then echo "cost: 0 (or not reported by the provider)"
  elif [ "$micro" -eq 0 ]; then echo "cost: less than 0.000001 USD"
  else printf 'cost: %d.%06d USD\n' $((micro / 1000000)) $((micro % 1000000)); fi
  echo "tokens: in ${input:-0}, out ${output:-0}"
}

# Stops the run: the reason, the summary of the failed turn, the cost so far; then the worker is removed.
# The summary of the failed turn is removed with the directory, so its failure and its final response
# are printed here (about 40 lines); its path is printed only with --keep, which keeps it.
fail() { # step reason
  local s
  echo "FAIL $1: $2"
  if s=$(latest_summary) && [ -f "$s" ]; then
    { failure_block "$s"; echo "final response:"; final_response < "$s"; } | sed -n '1,40p' | sed 's/^/  | /'
    if [ "$keep" -eq 1 ]; then echo "summary: $s"; else echo "the files are removed; run again with --keep to keep them"; fi
  fi
  print_cost
  clean_worker
  exit 1
}

# Runs one launcher command (its name is the step, then its arguments) in the repository; a non-zero
# exit fails the step.
run_turn() { # command args...
  local step="$1" code
  (cd "$REPO" && exec "$LAUNCHER" "$@") > "$WORK/$step.log" 2>&1 &
  turn_pid=$!
  wait "$turn_pid"
  code=$?
  turn_pid=""
  if [ "$code" -ne 0 ]; then
    log_tail "$WORK/$step.log"
    fail "$step" "pi-pilot exited $code"
  fi
}

# Checks one turn: its final response, then the text of greeting.txt. Pi can exit 0 and still leave
# either one of them wrong.
check_turn() { # step turn text
  has_text "$(turn_response "$2")" || fail "$1" "turn $2 left no final response"
  greeting_is "$3" || fail "$1" "greeting.txt does not hold the text of turn $2 (the file did not change, or holds other text)"
  echo "ok $1: turn $2 changed greeting.txt and left a final response"
}

write_task "$WORK/task1.md" "$TEXT1"
run_turn spawn "$NAME" --task "$WORK/task1.md" --model "$model" --limits "$limits"
check_turn spawn 1 "$TEXT1"

write_task "$WORK/task2.md" "$TEXT2"
run_turn send "$NAME" --file "$WORK/task2.md"
turns=$(jq -r '.turns' "$PH/teams/$REPO_NAME/$NAME/teammate.json" 2>/dev/null)
[ "$turns" = 2 ] || fail send "the teammate has ${turns:-no} turns, expected 2"
check_turn send 2 "$TEXT2"

all=$(cd "$REPO" && "$LAUNCHER" show "$NAME" --all 2>&1) || fail show "show --all exited $?"
for n in 1 2; do
  case "$all" in *"===== turn $n ("*) ;; *) fail show "show --all has no turn $n" ;; esac
  resp=$(turn_response "$n")
  case "$all" in *"$resp"*) ;; *) fail show "the answer of turn $n is not in show --all" ;; esac
done
echo "ok show: both turns and their answers"

run_turn verdict "$NAME" --outcome accepted --note "real model check"
jq -s -e --arg n "$NAME" 'any(.[]; .teammate == $n and .outcome == "accepted")' "$PH/ratings/verdicts.jsonl" >/dev/null 2>&1 \
  || fail verdict "no accepted verdict for $NAME in the throwaway ratings file"
echo "ok verdict: accepted, recorded in the throwaway ratings file"

run_turn clean "$NAME" --force
[ ! -e "$WT" ] || fail clean "the worktree is still there: $WT"
if git -C "$REPO" show-ref --verify --quiet "refs/heads/agent/$NAME"; then fail clean "branch agent/$NAME still exists"; fi
echo "ok clean: worktree and branch removed"

print_cost
echo "time: $((SECONDS - START)) s"
exit 0
