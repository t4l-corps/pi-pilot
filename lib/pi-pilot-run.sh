# shellcheck shell=bash
# pi-pilot run library: the turn of a worker, from the start of Pi to the summary.
# Uses pi-pilot-common.sh; loads the models and scope libraries when it needs them.
# Sourced by bin/pi-pilot. bash 3.2-compatible.

# ---------------------------------------------------------------- _run (internal)

RUN_FINISHED=0
RUN_PI_PID=""
RUN_TAIL_PID=""
RUN_TIMER_PID=""

stop_kill_timer() {
  [ -n "$RUN_TIMER_PID" ] || return 0
  kill "$RUN_TIMER_PID" 2>/dev/null
  wait "$RUN_TIMER_PID" 2>/dev/null
  RUN_TIMER_PID=""
}

# Last-resort limit: kill the whole Pi process group when the turn passes LIMIT_KILL_S.
start_kill_timer() {
  [ -n "${LIMIT_KILL_S:-}" ] || return 0
  local pid="$RUN_PI_PID"
  (
    # sleep runs in the background so TERM reaches this subshell's trap at once and bash prints
    # no "Terminated" job notice.
    trap 'kill "$sp" 2>/dev/null; exit 0' TERM
    sleep "$LIMIT_KILL_S" & sp=$!
    wait "$sp"
    kill -0 "$pid" 2>/dev/null || exit 0
    printf '{"event":"kill","reason":"turn exceeded the %ss limit","elapsedMs":%s}\n' "$LIMIT_KILL_S" "$((LIMIT_KILL_S * 1000))" >> "$WD_LOG"
    kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null
    sleep 5
    kill -KILL -- "-$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null
  ) &
  RUN_TIMER_PID=$!
}

watchdog_killed() { [ -s "${WD_LOG:-}" ] && grep -q '"event":"kill"' "$WD_LOG"; }

finish_run() { # code
  [ "$RUN_FINISHED" -eq 1 ] && return 0
  RUN_FINISHED=1
  [ -n "$RUN_TAIL_PID" ] && kill "$RUN_TAIL_PID" 2>/dev/null
  stop_kill_timer
  echo "$1" > "$STATE_PREFIX.exit"
  rm -f "$STATE_PREFIX.pid"
}

on_run_signal() { # code
  if [ -n "$RUN_PI_PID" ]; then
    kill -TERM -- "-$RUN_PI_PID" 2>/dev/null || kill -TERM "$RUN_PI_PID" 2>/dev/null
  fi
  check_turn_scope 2>/dev/null
  write_summary "$1" "interrupted by signal" 2>/dev/null
  finish_run "$1"
  exit "$1"
}

cmd_run() {
  local meta="${1:-}"
  [ -f "$meta" ] || die "meta file not found: $meta"
  local -a EXTENSIONS=()
  # shellcheck disable=SC1090
  . "$meta"
  PATH="$RUN_PATH"; export PATH
  set_paths "$REPO_NAME" "$WORKER"

  JSONL="$STATE_PREFIX-$TS.jsonl"
  STDERR_LOG="$STATE_PREFIX-$TS.stderr.log"
  SUMMARY="$STATE_PREFIX-$TS.summary.md"
  HANDOFF="$STATE_PREFIX-$TS.handoff.json"
  WD_LOG="$STATE_PREFIX-$TS.watchdog.jsonl"
  # Metas written before limits existed run without them.
  parse_limits "${LIMITS:-off}" || parse_limits off

  trap 'finish_run 1' EXIT
  trap 'on_run_signal 130' INT
  trap 'on_run_signal 143' TERM
  trap 'on_run_signal 129' HUP

  echo "$$" > "$STATE_PREFIX.pid"
  cd "$WT_DIR" || die "worktree missing: $WT_DIR"

  export TMPDIR="$PI_PILOT_HOME/tmp/$REPO_NAME/$WORKER"
  mkdir -p "$TMPDIR"

  local worker_home="$TMPDIR/pi-pilot-home"
  mkdir -p "$worker_home"

  local runtime_note
  runtime_note="Runtime context: you are teammate '$WORKER' (role ${ROLE:-implementer}), turn ${TURN:-1}. Your working tree is $WT_DIR on branch $BRANCH. Write only inside this directory; outside it, read only the attached file and absolute paths the task explicitly lists for reading. Temporary files go in $TMPDIR (already set); never write to /tmp or anywhere else outside your working tree and $TMPDIR."

  local tools="${ROLE_TOOLS:-read,bash,edit,write,grep,find,ls}"
  [ "${KIND:-change}" = "research" ] && [ -z "${ROLE_TOOLS:-}" ] && tools="read,bash,grep,find,ls"
  set -- --mode json \
    --model "$MODEL" \
    --session-id "$SESSION_ID" \
    --no-approve \
    --no-extensions --no-skills --no-prompt-templates \
    --tools "$tools"
  # Explicit sources are the only extensions loaded on top of --no-extensions.
  local ext_path ext_source duplicate seen
  local -a seen_extensions=()
  load_models_lib
  if ext_path=$(policy_extension_path "${MODEL%%/*}"); then
    set -- "$@" --extension "$ext_path"
    seen_extensions+=("$ext_path")
  fi
  if [ -n "$LIMIT_WARN_S" ]; then
    local wd_ext
    wd_ext="$(asset_dir)/extensions/pi-pilot-watchdog.ts"
    if [ -f "$wd_ext" ]; then
      set -- "$@" --extension "$wd_ext"
      seen_extensions+=("$wd_ext")
      export PI_PILOT_WATCHDOG_WARN_MS=$((LIMIT_WARN_S * 1000)) PI_PILOT_WATCHDOG_CUT_MS=$((LIMIT_CUT_S * 1000))
      export PI_PILOT_WATCHDOG_LOG="$WD_LOG" PI_PILOT_WATCHDOG_TOOLS="$tools"
    else
      info "warning: watchdog extension not found ($wd_ext); only the kill limit applies"
    fi
  fi
  # Policy worker extensions (every worker), then the teammate's own --extension sources.
  local -a worker_extensions=()
  while IFS= read -r ext_source; do
    [ -n "$ext_source" ] && worker_extensions+=("$ext_source")
  done < <(policy_worker_extensions)
  for ext_source in ${worker_extensions[@]+"${worker_extensions[@]}"} ${EXTENSIONS[@]+"${EXTENSIONS[@]}"}; do
    duplicate=no
    for seen in ${seen_extensions[@]+"${seen_extensions[@]}"}; do [ "$seen" = "$ext_source" ] && duplicate=yes; done
    if [ "$duplicate" = no ]; then
      set -- "$@" --extension "$ext_source"
      seen_extensions+=("$ext_source")
    fi
  done
  # pi-lens injects lint/format findings into the context; on a local server, keep them in place
  # so the exact-prefix prompt cache survives. The flag only exists while pi-lens is loaded.
  local lens=no
  for seen in ${seen_extensions[@]+"${seen_extensions[@]}"}; do
    case "$seen" in npm:pi-lens|npm:pi-lens@*|*/pi-lens|*/pi-lens/) lens=yes ;; esac
  done
  if [ "$lens" = yes ] && provider_is_local "${MODEL%%/*}"; then
    set -- "$@" --lens-retain-injections
  fi
  if [ -n "${SYSTEM_FILE:-}" ]; then
    if [ "${PROMPT_MODE:-append}" = "replace" ]; then
      set -- "$@" --system-prompt "$(cat "$SYSTEM_FILE")"
    else
      set -- "$@" --append-system-prompt "$SYSTEM_FILE"
    fi
  fi
  set -- "$@" --append-system-prompt "$PI_PILOT_CONTRACT"
  set -- "$@" --append-system-prompt "$runtime_note"
  [ -n "$THINKING" ] && set -- "$@" --thinking "$THINKING"
  if [ "${TURN:-1}" = "1" ]; then
    set -- "$@" "@$TASK_COPY" "Execute the task described in the attached file, following the worker contract."
  else
    set -- "$@" "@$TASK_COPY" "This is turn $TURN. The attached file is the orchestrator's next message; continue from the conversation so far, following the worker contract."
  fi

  if [ "${KIND:-change}" != research ]; then
    load_scope_lib
    local scope_dir; scope_dir=$(team_dir "$REPO_NAME" "$WORKER")
    scope_start "$WT_DIR" "$BASE_SHA" "$scope_dir/scope" > "$scope_dir/scope-start" 2>/dev/null || rm -f "$scope_dir/scope-start"
  fi

  : > "$JSONL"
  # Pi runs in its own session/process group so the whole tree can be terminated together.
  # It writes straight to the log file; progress display (tmux) only tails that file.
  # The worker gets its own state directory: anything it runs (tests included) must never reach
  # the live one. The two other variables let a nested pi-pilot refuse the live targets.
  # shellcheck disable=SC2097,SC2098 # the live value is wanted here, not the new one
  PI_PILOT_LIVE_HOME="$PI_PILOT_HOME" PI_PILOT_WORKER_REPO="$REPO_ROOT" PI_PILOT_HOME="$worker_home" \
    perl -MPOSIX -e 'POSIX::setsid(); exec { $ARGV[0] } @ARGV or die "exec failed: $!\n"' \
    "$PI_BIN" "$@" </dev/null >"$JSONL" 2>"$STDERR_LOG" &
  RUN_PI_PID=$!
  printf '%s\n%s\n' "$$" "$RUN_PI_PID" > "$STATE_PREFIX.pid"
  start_kill_timer

  if [ "$USE_TMUX" = "1" ]; then
    tail -n +1 -f "$JSONL" > >(progress_filter) 2>/dev/null &
    RUN_TAIL_PID=$!
  fi

  local code=0
  wait "$RUN_PI_PID"
  code=$?
  RUN_PI_PID=""
  stop_kill_timer
  if [ -n "$RUN_TAIL_PID" ]; then
    sleep 1
    kill "$RUN_TAIL_PID" 2>/dev/null
    RUN_TAIL_PID=""
  fi

  local failure
  failure=$(detect_failure)
  if [ "$code" -eq 0 ] && [ -n "$failure" ]; then
    code=3
  fi
  if watchdog_killed; then
    failure="watchdog: turn killed after $((LIMIT_KILL_S / 60))m$((LIMIT_KILL_S % 60))s (limits ${LIMITS})${failure:+; $failure}"
    code=3
  fi

  local QUOTA_HIT=0 quota_text
  if [ -n "$failure" ]; then
    quota_text=$(lower "$failure")
    if printf '%s' "$quota_text" | grep -Eq '(^|[^0-9])402([^0-9]|$)'; then
      QUOTA_HIT=1
    elif printf '%s' "$quota_text" | grep -Eq '(^|[^0-9])403([^0-9]|$)' \
      && printf '%s' "$quota_text" | grep -Eq 'subscription (has )?(ended|expired|lapsed)|subscription (is )?(inactive|cancell?ed)|no active subscription'; then
      QUOTA_HIT=1
    elif printf '%s' "$quota_text" | grep -Eq '(^|[^0-9])429([^0-9]|$)' \
      && printf '%s' "$quota_text" | grep -Eq 'quota|limit|exceeded|insufficient|billing|credits'; then
      QUOTA_HIT=1
    fi
  fi
  if [ "$QUOTA_HIT" -eq 1 ]; then
    load_models_lib
    provider_mark_quota "${MODEL%%/*}" "$failure"
  fi

  local research_violation=0
  if [ "${KIND:-change}" = "research" ]; then
    local changed commits
    changed=$(work_status "$WT_DIR" 2>/dev/null)
    commits=$(git -C "$WT_DIR" log --oneline "$BASE_SHA..HEAD" 2>/dev/null)
    if [ -n "$changed" ] || [ -n "$commits" ]; then
      research_violation=1
      [ "$code" -eq 0 ] && code=3
    fi
  fi

  check_turn_scope
  case "$SCOPE_REPORT" in *outside"	"*|*forbidden"	"*) [ "$code" -eq 0 ] && code=3 ;; esac

  # An aid for the reader: without it the run is still valid.
  ( load_handoff_lib; handoff_read "$JSONL" > "$HANDOFF" ) 2>/dev/null || rm -f "$HANDOFF"

  write_summary "$code" "$failure" "$research_violation"
  finish_run "$code"
  trap - EXIT INT TERM HUP

  cat "$SUMMARY"
  return "$code"
}

cmd_run_tmux() {
  local code=0
  ( cmd_run "$@" )
  code=$?
  echo
  echo "[pi-pilot] finished with exit $code. Press Enter to close."
  read -r _
  exit "$code"
}

auth_hint() { # text provider; prints a Credentials hint if an auth failure is detected
  local text provider
  text=$(lower "$1")
  provider="${2:-opencode-go}"
  if [ "$provider" != "opencode-go" ]; then
    case "$text" in
      *api_key_expired*|*authentication_error*|*401*|*invalid\ api\ key*)
        echo "Credentials: $provider credentials expired or invalid — run: pi auth login $provider"
        return ;;
    esac
    return
  fi
  case "$text" in
    *api_key_expired*)
      echo "Credentials: OpenCode Go API key expired — rotate it (macOS Keychain item opencode-go, Linux/WSL ~/.pi/agent/auth.json)."
      return ;;
  esac
  case "$text" in
    *authentication_error*)
      echo "Credentials: OpenCode Go API key invalid — rotate it (macOS Keychain item opencode-go, Linux/WSL ~/.pi/agent/auth.json)."
      return ;;
  esac
  case "$text" in
    *401*)
      case "$text" in
        *"invalid api key"*)
          echo "Credentials: OpenCode Go API key invalid — rotate it (macOS Keychain item opencode-go, Linux/WSL ~/.pi/agent/auth.json)."
          return ;;
      esac ;;
  esac
}

progress_filter() {
  jq -R -r --unbuffered '
    fromjson? | objects |
    if .type == "tool_execution_start" then
      "▸ \(.toolName) \((.args.command // .args.path // .args.file_path // "") | tostring | .[0:160])"
    elif .type == "auto_retry_start" then "↻ retry \(.attempt)/\(.maxAttempts): \(.errorMessage)"
    elif .type == "agent_settled" then "✓ settled"
    else empty end' 2>/dev/null
  cat >/dev/null # keep draining if jq ever exits early
}

# Emits the events the summary needs as a JSON array; tolerant of non-JSON lines and
# avoids loading streaming deltas (message_update) into memory.
relevant_events() {
  { grep -E '"type":"(message_end|tool_execution_start|tool_execution_end|auto_retry_end|agent_settled)"' "$JSONL" 2>/dev/null || true; } |
    jq -R -n '[inputs | fromjson? | objects]'
}

# Prints a reason when the run did not produce a usable result; empty otherwise.
detect_failure() {
  [ -s "$JSONL" ] || { echo "empty event stream"; return; }
  relevant_events | jq -r '
    ([.[] | select(.type == "message_end" and .message.role? == "assistant") | .message] | last) as $m
    | ([.[] | select(.type == "auto_retry_end" and .success == false) | .finalError] | last) as $retry
    | (any(.[]; .type == "agent_settled")) as $settled
    | if $m == null then "no assistant message"
      elif $m.stopReason != "stop" then
        "assistant stopReason=\($m.stopReason)\(if $m.errorMessage then ": " + ($m.errorMessage | tostring) else "" end)"
      elif $retry != null then "retries exhausted: \($retry)"
      elif ($settled | not) then "run did not settle (no agent_settled event)"
      else empty end' 2>/dev/null || echo "unparseable event stream"
}

# Sets SCOPE_REPORT: the files this turn changed against the lists of its task, or of the last turn
# that had them (see scope_check). Read roles may not change any file, so they have their own check.
check_turn_scope() {
  local dir ts
  local -a tasks=()
  SCOPE_REPORT=""
  [ "${KIND:-change}" != research ] || return 0
  dir=$(team_dir "$REPO_NAME" "$WORKER")
  while IFS= read -r ts; do
    [ -n "$ts" ] && tasks+=("$TASK_DIR/$WORKER-$ts.md")
  done < <(jq -r '.turn_ts | reverse[]' "$dir/teammate.json" 2>/dev/null)
  SCOPE_REPORT=$(scope_check "$WT_DIR" "$BASE_SHA" "$dir/scope-start" "$TASK_COPY" ${tasks[@]+"${tasks[@]}"} 2>/dev/null) \
    || SCOPE_REPORT="unchecked	"
  printf '%s\n' "$SCOPE_REPORT" > "$dir/scope"
}

write_summary() { # code failure [violation]
  local code="$1" failure="$2" violation="${3:-0}" changed commits auth check_text
  changed=$(work_status "$WT_DIR" 2>/dev/null)
  commits=$(git -C "$WT_DIR" log --oneline "$BASE_SHA..HEAD" 2>/dev/null)
  {
    echo "# Pi worker: $WORKER"
    echo
    echo "- Repo: $REPO_NAME ($REPO_ROOT)"
    echo "- Branch: $BRANCH (base $BASE_REF @ ${BASE_SHA:0:12})"
    echo "- Worktree: $WT_DIR"
    echo "- Model: $MODEL${THINKING:+ (thinking $THINKING)}"
    [ -n "${ROLE:-}" ] && echo "- Role: $ROLE"
    echo "- Session: $SESSION_ID"
    echo "- Task: $TASK_COPY"
    echo "- Events: $JSONL"
    echo "- Exit code: $code"
    [ -s "${HANDOFF:-}" ] && echo "- Handoff: $(load_handoff_lib; handoff_line "$HANDOFF")"
    [ -n "$failure" ] && { echo; echo "Failure:"; echo '```text'; echo "$failure"; echo '```'; }
    if [ "${QUOTA_HIT:-0}" -eq 1 ]; then
      # The tier is the one the role ended with, inherited or not (write_meta saves it).
      local tier pick pick_model where="" zdr=""
      tier="${ROLE_TIER:-}"
      pick=""
      if [ -n "$tier" ]; then
        # The role's own list first (its provider is exhausted now, so it is skipped), then the tier.
        # The list comes from the run file: an inherited list is not in the role file.
        if [ -n "${ROLE_MODELS:-}" ]; then
          is_zdr_repo "$REPO_ROOT" "$REPO_NAME" && zdr=zdr
          pick=$(role_list_pick "$ROLE_MODELS" "$zdr" 2>/dev/null) || pick=""
          [ -z "$pick" ] || where="from role list"
        fi
        if [ -z "$pick" ]; then
          pick=$(default_model "$tier" 2>/dev/null) || pick=""
          where="for tier $tier"
        fi
      fi
      echo
      echo -n "Provider exhausted: ${MODEL%%/*} (quota/billing error)."
      if [ -n "$pick" ]; then
        pick_model=${pick%%	*}
        echo -n " Failover pick $where: $pick_model. To continue this work: pi-pilot spawn ${WORKER}-2 --role ${ROLE} --base agent/${WORKER} --message \"<continue from the previous teammate's state>\""
      fi
      echo
    fi
    check_text="$failure"
    [ -s "$STDERR_LOG" ] && check_text="$check_text $(cat "$STDERR_LOG")"
    auth=$(auth_hint "$check_text" "${MODEL%%/*}")
    [ -n "$auth" ] && { echo; echo "$auth"; }
    if [ -s "${WD_LOG:-}" ]; then
      echo
      echo "## Watchdog (limits ${LIMITS:-off})"
      echo
      jq -r '"- \(.elapsedMs / 1000 | floor / 60 | floor)m\(.elapsedMs / 1000 | floor % 60)s \(.event): \(.reason)\(if .calls then " (after \(.calls) tool calls)" else "" end)"' \
        "$WD_LOG" 2>/dev/null || echo "_could not parse ${WD_LOG}_"
      echo
      echo "The watchdog intervened because the worker ran long or went in circles. Read its questions and failing command below, then answer with \`pi-pilot send\` (give the exact fix, pattern, or decision it lacked), or split the task."
    fi
    echo
    if [ -s "$JSONL" ]; then
      relevant_events | jq -r '
        [.[] | select(.type == "message_end" and .message.role? == "assistant") | .message] as $msgs
        | ($msgs | map(.usage.cost.total // 0) | add // 0) as $cost
        | ($msgs | map(.usage.input // 0) | add // 0) as $in
        | ($msgs | map(.usage.output // 0) | add // 0) as $outp
        | [.[] | select(.type == "tool_execution_start")] as $tools
        | [.[] | select(.type == "tool_execution_end" and .isError == true)] as $terr
        | "## Stats\n\n- Turns: \($msgs | length)\n- Tokens: in \($in), out \($outp)\n- Cost (USD): \($cost * 1000000 | round / 1000000)\n- Tool calls: \($tools | length) (\($tools | group_by(.toolName // "?") | map("\(.[0].toolName // "?")×\(length)") | join(", ")))\n- Tool errors: \($terr | length)\n",
          "## Bash commands run by the worker\n",
          ( [$tools[] | select(.toolName == "bash") | (.args.command? // "" | tostring)] as $cmds
            | if ($cmds | length) == 0 then "_none_"
              else "```bash\n" + ($cmds | map(gsub("\n"; " ⏎ ") | .[0:300]) | join("\n")) + "\n```" end ),
          "\n## Final worker response\n",
          ( ($msgs | last) as $m
            | if $m == null then "_no assistant message_"
              else ([$m.content[]? | objects | select(.type == "text") | (.text // "" | tostring)] | join("\n")) end )
      ' 2>/dev/null || echo "_could not parse ${JSONL}_"
    else
      echo "_no events recorded_"
    fi
    echo
    echo "## Working tree changes (uncommitted)"
    echo
    if [ -n "$changed" ]; then echo '```'; echo "$changed"; echo '```'; else echo "_none_"; fi
    if [ -n "$commits" ]; then
      echo
      echo "## Commits on $BRANCH (contract violation: workers must not commit)"
      echo
      echo '```'; echo "$commits"; echo '```'
    fi
    if [ "$violation" -eq 1 ]; then
      echo
      echo "## Contract violation (research tasks must not create, modify, or delete files or commits)"
      echo
      echo 'Research runs must be read-only. Undo any working-tree changes or commits before reporting results.'
    fi
    case "${SCOPE_REPORT:-}" in
      *outside"	"*|*forbidden"	"*)
        echo
        echo "## Contract violation (files outside the task)"
        echo
        printf '%s\n' "$SCOPE_REPORT" | awk -F '\t' '
          $1 == "outside" { printf "- `%s`: not in \"Allowed files\"\n", $2 }
          $1 == "forbidden" { printf "- `%s`: in \"Forbidden files\" (`%s`)\n", $2, $3 }'
        echo
        echo "The changes are still in the worktree. To undo them, ask with \`pi-pilot send\`. To accept them, commit them, or send a \`--file\` whose \"Allowed files\" has them."
        ;;
    esac
    case "${SCOPE_REPORT:-}" in
      *unread"	"*) echo; echo "## Files not checked"; echo; echo "No path could be read from \"Allowed files\" in the task: start each list item with a path, such as \`src/auth/**\`." ;;
      *unchecked"	"*) echo; echo "## Files not checked"; echo; echo "The changed files could not be compared with the lists of the task." ;;
    esac
    if [ -s "$STDERR_LOG" ]; then
      echo
      echo "## Pi stderr (tail)"
      echo
      echo '```'; tail -n 20 "$STDERR_LOG"; echo '```'
    fi
  } > "$SUMMARY"
}
