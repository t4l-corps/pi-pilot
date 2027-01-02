#!/bin/bash
# The handoff block that ends the answer of a worker, and pi-pilot report.
. "$(dirname "$0")/helper.sh"

M=(--model opencode-go/glm-5.3-flash)
mode handoff
n=0
ran() { # command exit_code: a bash call of the worker
  n=$((n + 1))
  jq -nc --arg c "$1" --arg id "c$n" '{type: "tool_execution_start", toolCallId: $id, toolName: "bash", args: {command: $c}}' >> "$B/events"
  jq -nc --arg id "c$n" --argjson x "$2" '{type: "tool_execution_end", toolCallId: $id, toolName: "bash", isError: ($x != 0), result: {content: [], structuredContent: {exit_code: $x}}}' >> "$B/events"
}
says() { printf '## Summary\nDone.\n\n```handoff\n%s\n```\n' "$1" > "$B/answer"; }
# saved <worker> <jq filter>: a value of the newest handoff file
saved() { local files=("$(logs)/$1"-*.handoff.json); jq -r "$2" "${files[${#files[@]}-1]}"; }
spawn() { out=$("$PW" spawn "$1" --message "do it" "${M[@]}" 2>&1); code=$?; }
# invalid <name> <part of the error>: the answer of the worker is not a valid handoff
invalid() {
  n=$((n + 1)); spawn "bad$n"
  check "$1: exit code of the run" 0 "$code"
  check "$1: status" UNKNOWN "$(saved "bad$n" .status)"
  check "$1: error" yes "$(truthy grep -qF "$2" <<<"$(saved "bad$n" .error)")"
}

echo "== handoff: a valid block"
: > "$B/events"; ran "npm test" 0; ran "npm run lint" 1; ran "npm run build" 1; ran "npm run build" 0; ran "cd /w; npm run types; echo done" 0
says '{"status":"PASS","modified_files":["src/a.ts","src/b.ts"],"verification_evidence":[
  {"command":"npm test","exit_code":0,"passed":12,"failed":0,"error_trace":null},
  {"command":" npm run build ","exit_code":0},
  {"command":"npm run lint","exit_code":0},
  {"command":"npm run e2e","exit_code":0},
  {"command":"npm run types","exit_code":0}],
  "blocker_summary":null,"inferences":["the API is stable"]}'
spawn w1; check "exit code" 0 "$code"
check "status" PASS "$(saved w1 .status)"
check "files" "src/a.ts src/b.ts" "$(saved w1 '.modified_files | join(" ")')"
check "no error" null "$(saved w1 .error)"
check "a command that ran is verified" true "$(saved w1 '.verification_evidence[0].verified')"
check "spaces around do not matter; the last run counts" true "$(saved w1 '.verification_evidence[1].verified')"
check "another exit code is not verified" "false 1" "$(saved w1 '.verification_evidence[2] | "\(.verified) \(.actual_exit_code)"')"
check "a command that never ran is not verified" "false null" "$(saved w1 '.verification_evidence[3] | "\(.verified) \(.actual_exit_code)"')"
check "inside a longer command is not verified" "false cd /w; npm run types; echo done" "$(saved w1 '.verification_evidence[4] | "\(.verified) \(.ran_inside)"')"
check "missing counts are null" null "$(saved w1 '.verification_evidence[1].passed')"
check "the summary has the result" yes "$(truthy grep -qxF -- '- Handoff: PASS (2 of 5 commands verified)' <<<"$out")"

echo "== report"
out=$("$PW" report w1 2>&1); check "report exit 0" 0 "$?"
check "report status" yes "$(truthy grep -q '^w1  turn 1  PASS' <<<"$out")"
check "report files" yes "$(truthy grep -q 'src/b.ts' <<<"$out")"
check "report verified" yes "$(truthy grep -qE 'verified +npm test \(exit 0, 12 passed, 0 failed\)' <<<"$out")"
check "report never ran" yes "$(truthy grep -qE 'NEVER RAN +npm run e2e' <<<"$out")"
check "report another exit code" yes "$(truthy grep -qE 'EXIT 1 +npm run lint \(claims exit 0' <<<"$out")"
check "report inside a longer command" yes "$(truthy grep -qE 'NOT ALONE +npm run types' <<<"$out")"
check "report inferences" yes "$(truthy grep -q 'the API is stable' <<<"$out")"

: > "$B/events"; ran "make" 2
says "$(jq -nc '{status: "blocked", modified_files: [range(40) | "f\(.).c"], verification_evidence: [{command: "make", exit_code: 2, error_trace: ([range(60) | "line \(.)"] | join("\n"))}], blocker_summary: "no \u001b[31mcompiler", inferences: []}')"
"$PW" send w1 --message more >/dev/null 2>&1; check "send exit 0" 0 "$?"
out=$("$PW" report w1); check "the last turn by default" yes "$(truthy grep -q '^w1  turn 2  BLOCKED' <<<"$out")"
check "blocker" yes "$(truthy grep -q 'compiler' <<<"$out")"
check "no terminal codes" no "$(truthy grep -q "$(printf '\033')" <<<"$out")"
check "the end of the trace" yes "$(truthy grep -q 'line 59' <<<"$out")"
check "short with long lists" yes "$([ "$(wc -l <<<"$out")" -le 32 ] && echo yes || echo no)"
check "--turn 1" yes "$(truthy grep -q '^w1  turn 1  PASS' <<<"$("$PW" report w1 --turn 1)")"
"$PW" report w1 --turn 3 >/dev/null 2>&1; check "a turn that does not exist exits 65" 65 "$?"
"$PW" report w1 --turn x >/dev/null 2>&1; check "a bad turn exits 64" 64 "$?"
"$PW" report nobody >/dev/null 2>&1; check "unknown teammate exits 65" 65 "$?"
"$PW" report >/dev/null 2>&1; check "no name exits 64" 64 "$?"
rm "$(logs)"/w1-*.handoff.json
check "a turn from before handoffs" yes "$(truthy grep -q '^w1  turn 1  ' <<<"$("$PW" report w1 --turn 1)")"

echo "== handoff: missing or invalid"
: > "$B/events"
echo "All done, everything passes." > "$B/answer"; invalid "no block" "no handoff block"
out=$("$PW" report "bad$n"); check "report says why" yes "$(truthy grep -q 'no handoff block' <<<"$out")"
says '{"status": PASS}'; invalid "not JSON" "not valid JSON"
says '["PASS"]'; invalid "not an object" "not a JSON object"
says '{"status":"DONE","modified_files":[],"verification_evidence":[]}'; invalid "unknown status" "status"
says '{"status":"PASS","verification_evidence":[]}'; invalid "no files" "modified_files"
says '{"status":"PASS","modified_files":[1],"verification_evidence":[]}'; invalid "files that are not text" "modified_files"
says '{"status":"PASS","modified_files":[],"verification_evidence":["npm test"]}'; invalid "evidence without a command" "verification_evidence"
says '{"status":"PASS","modified_files":[],"verification_evidence":[{"command":"x","exit_code":"0"}]}'; invalid "exit code as text" "exit_code"
printf '```handoff\n{"status":"PASS","modified_files":[],"verification_evidence":[]}\n' > "$B/answer"; invalid "a block cut in half" "no handoff block"
printf '```handoff\n{"status":"FAIL","modified_files":[],"verification_evidence":[]}\n```\nbetter:\n  ```handoff\r\n  {"status":"PASS","modified_files":[],"verification_evidence":[]}\r\n  ```\n' > "$B/answer"
spawn two; check "the last block counts" PASS "$(saved two .status)"

echo "== handoff: the run fails"
mode length; "$PW" spawn cut --message x "${M[@]}" >/dev/null 2>&1; check "the exit code stays" 3 "$?"
check "status" UNKNOWN "$(saved cut .status)"

finish
