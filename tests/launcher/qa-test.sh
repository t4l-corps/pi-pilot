#!/bin/bash
# pi-pilot qa: the snapshot, what QA is told, and how its answer is judged.
. "$(dirname "$0")/helper.sh"

M=(--model opencode-go/glm-5.3-flash)
APP="$WORK/repos/app"
WT="$PI_PILOT_HOME/worktrees/app"
cat > "$WORK/t.md" <<'EOF'
# Task: greet

## Objective

OBJECTIVE-MARK: say hello.

## Allowed files

- `hello.txt`
- `new/`

## Acceptance criteria

- [ ] CRITERION-MARK

## Required commands

```bash
# the checks
make test    # all of them
make lint
```
EOF
n=0
ran() { # command exit_code: a bash call of QA
  n=$((n + 1))
  jq -nc --arg c "$1" --arg id "c$n" '{type: "tool_execution_start", toolCallId: $id, toolName: "bash", args: {command: $c}}' >> "$B/events"
  jq -nc --arg id "c$n" --argjson x "$2" '{type: "tool_execution_end", toolCallId: $id, toolName: "bash", isError: ($x != 0), result: {content: [], structuredContent: {exit_code: $x}}}' >> "$B/events"
}
says() { # status [blocker]
  { echo '```handoff'; jq -n --arg s "$1" --arg b "${2:-}" '{status: $s, modified_files: [], verification_evidence: [{command: "make test", exit_code: 0}], blocker_summary: $b}'; echo '```'; } > "$B/answer"
}
all_ran() { : > "$B/events"; ran "make test" 0; ran "make lint" 0; }
worker() { # name script: an implementer that runs the script
  mode script; printf '%s\n' "echo SECRET-ANSWER >/dev/null; $2" > "$B/script"
  "$PW" spawn "$1" --task "$WORK/t.md" "${M[@]}" >/dev/null 2>&1
  mode handoff
}
qa() { out=$("$PW" qa "$@" 2>&1); code=$?; }
result() { jq -r "$2" "$PI_PILOT_HOME/teams/app/$1/qa.json"; }

echo "== qa: pass"
# The hooks of the repository must not stop the snapshot.
printf '#!/bin/sh\nexit 1\n' > .git/hooks/pre-commit; cp .git/hooks/pre-commit .git/hooks/commit-msg; chmod +x .git/hooks/*
worker w1 'echo hi > hello.txt; mkdir new; echo UNTRACKED-MARK > "new/a b.txt"'
base=$(git rev-parse HEAD)
all_ran; says PASS; qa w1 "${M[@]}"
check "exit 0" 0 "$code"
check "status" PASS "$(result w1 .status)"
snap=$(result w1 .snapshot)
check "the snapshot is the branch of the worker" "$(git rev-parse agent/w1)" "$snap"
check "one commit on the base" "$base" "$(git rev-parse "$snap^")"
check "with the untracked file" UNTRACKED-MARK "$(git show "$snap:new/a b.txt")"
check "the worktree is clean and has the files" " hi" "$(git -C "$WT/w1" status --porcelain) $(cat "$WT/w1/hello.txt")"
check "the main checkout does not change" "$base" "$(git rev-parse HEAD)"
qa_task=$(ls "$PI_PILOT_HOME"/tasks/app/qa-w1-*.md)
for mark in OBJECTIVE-MARK CRITERION-MARK "make lint" +UNTRACKED-MARK; do check "QA gets $mark" yes "$(truthy grep -qF -- "$mark" "$qa_task")"; done
check "QA does not get the answer of the worker" no "$(truthy grep -q 'fake script' "$qa_task")"
check "QA is told its role" yes "$(truthy grep -qE -- '--tools read,bash,grep,find,ls( |$)' "$B/last-pi-args")"
check "QA does not use the session of the worker" yes "$(truthy grep -qE -- '--session-id pi-qa-w1-' "$B/last-pi-args")"
check "the worktree of QA is gone" no "$(truthy test -e "$WT/qa-w1")"
check "the log of QA stays" yes "$(truthy test -s "$(result w1 .summary)")"
check "prints the result" yes "$(truthy grep -q "^w1  QA of ${snap:0:12}  PASS" <<<"$out")"
qa w1 "${M[@]}"; check "again, without changes: exit" 0 "$code"; check "again, without changes: HEAD" "$snap" "$(result w1 .snapshot)"

echo "== qa: the snapshot is not a commit of the worker"
mode success_nochanges
out=$("$PW" send w1 --message "more" 2>&1); check "the next turn exits 0" 0 "$?"
check "no commits reported" no "$(truthy grep -q 'workers must not commit' <<<"$out")"
"$PW" clean w1 >/dev/null 2>&1; check "clean still protects the work" 65 "$?"

echo "== qa: fail"
mode handoff; : > "$B/events"; ran "make test" 2; says FAIL "hello.txt:1 says hi, not hello"
qa w1 "${M[@]}"; check "exit 1" 1 "$code"; check "status" FAIL "$(result w1 .status)"
check "the reason is saved" "hello.txt:1 says hi, not hello" "$(result w1 .handoff.blocker_summary)"
check "the reason is printed" yes "$(truthy grep -q 'says hi, not hello' <<<"$out")"

echo "== qa: unknown"
unknown() { # name error
  qa w1 "${M[@]}"; check "$1: exit 3" 3 "$code"; check "$1: status" UNKNOWN "$(result w1 .status)"
  check "$1: error" yes "$(truthy grep -qF "$2" <<<"$(result w1 .error)")"
}
all_ran; echo "Looks good." > "$B/answer"; unknown "no block" "no handoff block"
says BLOCKED "no compiler"; unknown "blocked" "could not check"
: > "$B/events"; ran "make test" 0; says PASS; unknown "a required command that never ran" 'never ran `make lint`'
ran "make lint" 1; unknown "a required command that failed" '`make lint` ended with exit 1'
mode research_modify; unknown "QA changes files" "files changed during QA"
mode length; unknown "the run fails" "ended with exit 3"
mode handoff; : > "$B/events"; ran "cd x; make test; echo done" 0; ran "make lint" 0
qa w1 "${M[@]}"; check "a command inside a longer one counts as run" 0 "$code"

echo "== qa: what it checks"
worker long 'i=0; while [ $i -lt 9000 ]; do echo "line $i of a long file"; i=$((i + 1)); done > hello.txt'
all_ran; says PASS; qa long "${M[@]}"; check "long diff: exit 0" 0 "$code"
qa_task=$(ls "$PI_PILOT_HOME"/tasks/app/qa-long-*.md)
check "long diff: only the summary of the changes" yes "$([ "$(wc -c < "$qa_task")" -lt 5000 ] && grep -q 'hello.txt | 9000' "$qa_task" && echo yes || echo no)"
mode success; "$PW" spawn msg --message "MESSAGE-MARK" "${M[@]}" >/dev/null 2>&1; mode handoff
qa msg "${M[@]}"; check "a message as the task" yes "$(truthy grep -q MESSAGE-MARK "$(ls "$PI_PILOT_HOME"/tasks/app/qa-msg-*.md)")"
cd / || exit 1; qa msg --repo app "${M[@]}"; check "--repo from anywhere" 0 "$code"; cd "$APP" || exit 1

echo "== qa: refuses"
worker out 'echo hi > hello.txt; echo changed > README.md'
qa out "${M[@]}"; check "files outside the task: exit 65" 65 "$code"
check "names the file" yes "$(truthy grep -q 'README.md' <<<"$out")"
check "and does not commit them" "$base" "$(git rev-parse agent/out)"
gitc -C "$WT/out" commit -q --no-verify -am "accepted by the orchestrator"
qa out "${M[@]}"; check "a commit accepts them" 0 "$code"
mode success_nochanges; "$PW" spawn reader --role researcher --message q "${M[@]}" >/dev/null 2>&1
qa reader; check "a read role: exit 65" 65 "$code"
qa nobody; check "unknown worker: exit 65" 65 "$code"
qa; check "no name: exit 64" 64 "$code"
qa w1 --bad; check "unknown option: exit 64" 64 "$code"
git -C "$WT/w1" checkout -q --detach; qa w1 "${M[@]}"; check "not on its branch: exit 65" 65 "$code"; git -C "$WT/w1" checkout -q agent/w1
PI_PILOT_ZDR_REPOS=app qa w1 --model opencode-go/longcat-1; check "the policy of private repositories applies" 65 "$code"
check "an old result does not stay" no "$(truthy test -e "$PI_PILOT_HOME/teams/app/w1/qa.json")"

echo "== qa: sees a file that git hides as untracked"
git -C "$APP" config status.showUntrackedFiles no
worker hide 'echo hi > hello.txt; echo stray > stray.txt'
git -C "$APP" config --unset status.showUntrackedFiles
check "the file is outside the task" yes "$(truthy grep -q 'stray.txt' "$PI_PILOT_HOME/teams/app/hide/scope")"
git -C "$APP" config status.showUntrackedFiles no
all_ran; says PASS; qa hide "${M[@]}"; check "hidden untracked file: exit 65" 65 "$code"
check "hidden untracked file: named" yes "$(truthy grep -q 'stray.txt' <<<"$out")"
git -C "$APP" config --unset status.showUntrackedFiles
qa hide "${M[@]}"; check "default config: still refused" 65 "$code"

finish
