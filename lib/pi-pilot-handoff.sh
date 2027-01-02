# shellcheck shell=bash
# pi-pilot handoff library: the structured result that ends the answer of a worker, compared with
# the commands that really ran, and `pi-pilot report`.
# Uses pi-pilot-common.sh, and JSONL of the run file. Sourced by bin/pi-pilot. bash 3.2-compatible.
#
# logs/<repo>/<worker>-<ts>.handoff.json:
#   status                 PASS, FAIL or BLOCKED as the worker says; UNKNOWN without a valid block
#   error                  why it is UNKNOWN, else null
#   modified_files         list of paths
#   verification_evidence  list of {command, exit_code, passed, failed, error_trace, verified,
#                          actual_exit_code, ran_inside}. verified: that exact command ran in this
#                          turn and its last run ended with that exit code. actual_exit_code: null if
#                          it never ran alone. ran_inside: the longer command that has it, or null;
#                          its exit code says nothing about this one (cd x; npm test; echo done)
#   blocker_summary        text or null
#   inferences             list of texts

# The final answer and the bash calls that ended, as {answer, ran: [{command, exit, exact}]}.
# exact: Pi gave the exit code; if not, exit is only 0 or 1.
_handoff_events() { # events.jsonl
  local events
  events=$(grep -E '"type":"(message_end|tool_execution_start|tool_execution_end)"' "$1" 2>/dev/null \
    | jq -R -n -c '
      [inputs | fromjson? | objects] as $e
      | ($e | map(select(.type == "tool_execution_end")) | map({key: (.toolCallId // "" | tostring), value: .}) | from_entries) as $end
      | {
          answer: ([$e[] | select(.type == "message_end" and .message.role? == "assistant") | .message] | last
            | [.content[]? | objects | select(.type == "text") | .text // "" | tostring] | join("\n")),
          ran: [$e[] | select(.type == "tool_execution_start" and .toolName == "bash")
            | $end[.toolCallId // "" | tostring] as $r | select($r != null)
            | {command: (.args.command? // "" | tostring),
               exit: ($r.result.structuredContent?.exit_code? // (if $r.isError then 1 else 0 end)),
               exact: ($r.result.structuredContent?.exit_code? != null)}]
        }') || events=""
  [ -n "$events" ] || events='{"answer": "", "ran": []}'
  printf '%s\n' "$events"
}

handoff_ran() { _handoff_events "$1" | jq -c .ran; } # events.jsonl

# handoff_read <events.jsonl>: prints the handoff of a turn.
handoff_read() {
  local events block
  events=$(_handoff_events "$1")
  # The last complete block of the answer.
  block=$(printf '%s\n' "$events" | jq -r .answer | tr -d '\r' | awk '
    /^[ \t]*```handoff[ \t]*$/ { inside = 1; text = ""; next }
    inside && /^[ \t]*```[ \t]*$/ { inside = 0; last = text; next }
    inside { text = text $0 "\n" }
    END { printf "%s", last }')
  printf '%s\n' "$events" | jq --arg block "$block" '
    def trim: gsub("^\\s+|\\s+$"; "");
    def unknown(why): {status: "UNKNOWN", error: why, modified_files: [], verification_evidence: [], blocker_summary: null, inferences: []};
    def texts: type == "array" and all(.[]; type == "string");
    def number: . == null or type == "number";
    def optional: . == null or type == "string";
    .ran as $ran
    | if ($block | trim) == "" then unknown("no handoff block in the final answer")
      else (try ($block | fromjson | {ok: .}) catch {bad: true}) as $p
      | if $p.bad then unknown("the handoff block is not valid JSON")
        elif ($p.ok | type) != "object" then unknown("the handoff block is not a JSON object")
        else $p.ok
        | (.status | if type == "string" then ascii_upcase | trim else "" end) as $status
        | if (["PASS", "FAIL", "BLOCKED"] | index($status)) == null then unknown("status must be PASS, FAIL or BLOCKED")
          elif (.modified_files | texts | not) then unknown("modified_files must be a list of paths")
          elif (.verification_evidence | type == "array" and all(.[]; type == "object" and (.command | type) == "string") | not)
            then unknown("verification_evidence must be a list of objects with a command")
          elif (.verification_evidence | all(.[]; (.exit_code | number) and (.passed | number) and (.failed | number)) | not)
            then unknown("exit_code, passed and failed must be numbers")
          elif (.verification_evidence | all(.[]; .error_trace | optional) | not) then unknown("error_trace must be text")
          elif (.blocker_summary | optional | not) then unknown("blocker_summary must be text")
          elif (.inferences // [] | texts | not) then unknown("inferences must be a list of texts")
          else {
            status: $status, error: null, modified_files,
            verification_evidence: [.verification_evidence[]
              | (.command | trim) as $c
              | ([$ran[] | select((.command | trim) == $c)] | last) as $r
              | {command: $c, exit_code, passed, failed, error_trace,
                 verified: ($r != null and .exit_code != null
                   and (if $r.exact then .exit_code == $r.exit else (.exit_code == 0) == ($r.exit == 0) end)),
                 actual_exit_code: $r.exit,
                 ran_inside: (if $r == null and $c != "" then [$ran[].command | select(contains($c))] | last else null end)}],
            blocker_summary, inferences: (.inferences // [])
          } end
        end
      end'
}

# handoff_line <handoff.json>: the result in one line, for the summary.
handoff_line() {
  jq -r '"\(.status)" + (if .error then " (\(.error))"
    elif (.verification_evidence | length) == 0 then " (no commands)"
    else " (\([.verification_evidence[] | select(.verified)] | length) of \(.verification_evidence | length) commands verified)" end)' "$1"
}

# The short view of a handoff, about 30 lines. Reads it from stdin.
handoff_print() { # title file_with_details
  jq -r --arg title "$1" --arg file "$2" '
    def clean: gsub("\u001b\\[[0-9;]*[A-Za-z]"; "") | gsub("[\u0000-\u0008\u000b-\u001f\u007f]"; "");
    def line: clean | gsub("\\s+"; " ") | if length > 200 then .[0:200] + "..." else . end;
    def cap($n): if length > $n then .[0:$n] + ["... and \(length - $n) more"] else . end;
    "\($title)  \(.status)\(if .error then ": " + .error else "" end)",
    (if (.modified_files | length) > 0 then "Files (\(.modified_files | length)): " + ([.modified_files[] | line] | cap(8) | join(", ")) else "Files: none" end),
    (if .error then empty elif (.verification_evidence | length) == 0 then "Commands: none" else "Commands:",
      ([.verification_evidence[]
        | (if .verified then "verified " elif .ran_inside != null then "NOT ALONE"
           elif .actual_exit_code == null then "NEVER RAN" else "EXIT \(.actual_exit_code)   " end) as $mark
        | "  \($mark)  \(.command | line) (\(if .verified then "" else "claims " end)exit \(.exit_code // "unknown")"
          + (if .passed != null then ", \(.passed) passed" else "" end) + (if .failed != null then ", \(.failed) failed" else "" end) + ")"]
        | if length > 6 then .[0:6] + ["  ... and \(length - 6) more"] else . end | .[]) end),
    (if (.blocker_summary // "") != "" then "Blocker: " + (.blocker_summary | line) else empty end),
    (if (.inferences | length) > 0 then "Not proven:", ([.inferences[] | "  - " + line] | if length > 4 then .[0:4] + ["  ... and \(length - 4) more"] else . end | .[]) else empty end),
    ([.verification_evidence[] | select((.error_trace // "") != "")] | first // empty
      | "Error of \(.command | line):", (.error_trace | clean | split("\n") | map(select(test("\\S"))) | .[-10:][] | "  " + .[0:200])),
    "Details: \($file)"'
}

cmd_report() {
  local worker="" turn="" repo_opt="" tj n ts file data
  [ $# -gt 0 ] && case "$1" in -*) ;; *) worker="$1"; shift ;; esac
  while [ $# -gt 0 ]; do
    case "$1" in
      --turn) need_val "$@"; turn="$2"; shift ;;
      --repo) need_val "$@"; repo_opt="$2"; shift ;;
      -h|--help) usage; exit 0 ;;
      *) usage_die "unknown argument: $1" ;;
    esac
    shift
  done
  [ -n "$worker" ] || usage_die "missing <name>"
  valid_name "$worker" || die "invalid worker name: $worker"
  case "$turn" in ''|[1-9]|[1-9][0-9]|[1-9][0-9][0-9]) ;; *) usage_die "--turn must be a positive number" ;; esac
  resolve_repo_name "$repo_opt"
  set_paths "$REPO_NAME" "$worker"
  tj="$(team_dir "$REPO_NAME" "$worker")/teammate.json"
  [ -f "$tj" ] || die "no teammate '$worker' in $REPO_NAME"
  n=$(jq -r '.turn_ts | length' "$tj")
  [ -n "$turn" ] || turn="$n"
  [ "$turn" -le "$n" ] || die "'$worker' has $n turn(s)"
  ts=$(jq -r --argjson i "$turn" '.turn_ts[$i - 1]' "$tj")
  file="$STATE_PREFIX-$ts.handoff.json"
  if [ "$turn" = "$n" ] && [ ! -f "$STATE_PREFIX.exit" ]; then die "turn $turn of '$worker' has not ended"; fi
  # A turn that was interrupted, or that is older than handoffs, has no file.
  if [ -s "$file" ]; then data=$(cat "$file"); else data=$(handoff_read "$STATE_PREFIX-$ts.jsonl"); file="$STATE_PREFIX-$ts.summary.md"; fi
  printf '%s\n' "$data" | handoff_print "$worker  turn $turn" "$file"
}
