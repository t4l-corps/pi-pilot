# shellcheck shell=bash
# pi-pilot teammates library: spawn, send, status, wait, and show.
# Uses pi-pilot-common.sh and, loaded later, _go_resets_human of pi-pilot-update.sh; loads the
# models and ratings libraries when it needs them. Each turn runs in `pi-pilot _run` (cmd_run).
# Sourced by bin/pi-pilot. bash 3.2-compatible.

# ---------------------------------------------------------------- spawn

rollback_spawn() {
  git -C "$REPO_ROOT" worktree remove --force "$WT_DIR" >/dev/null 2>&1
  git -C "$REPO_ROOT" worktree prune >/dev/null 2>&1
  git -C "$REPO_ROOT" branch -D "$BRANCH" >/dev/null 2>&1
  rm -f "$STATE_PREFIX.latest" "$STATE_PREFIX.pid" "$STATE_PREFIX.exit"
  rmdir "$PI_PILOT_HOME/worktrees/$REPO_NAME" 2>/dev/null
  if [ -n "${TEAM_DIR:-}" ]; then rm -rf "$TEAM_DIR"; fi
  return 0
}

rollback_send() {
  local prev_ts=""
  if [ -f "$tj.prev" ]; then
    mv "$tj.prev" "$tj"
  fi
  prev_ts=$(jq -r '.turn_ts | last' "$tj" 2>/dev/null) || prev_ts=""
  rm -f "$STATE_PREFIX.latest"
  if [ -n "$prev_ts" ] && [ "$prev_ts" != "null" ]; then
    printf '%s\n' "$prev_ts" > "$STATE_PREFIX.latest"
  fi
  rm -f "$STATE_PREFIX-$ts.meta" "${task_copy:-}"
  if [ -n "${PREV_EXIT:-}" ]; then
    printf '%s\n' "$PREV_EXIT" > "$STATE_PREFIX.exit"
  fi
  return 0
}

write_meta() { # meta
  local meta="$1"
  {
    printf 'REPO_NAME=%q\n' "$REPO_NAME"
    printf 'REPO_ROOT=%q\n' "$REPO_ROOT"
    printf 'WORKER=%q\n' "$worker"
    printf 'TS=%q\n' "$ts"
    printf 'MODEL=%q\n' "$model"
    printf 'THINKING=%q\n' "$thinking"
    printf 'BASE_REF=%q\n' "$base"
    printf 'BASE_SHA=%q\n' "$base_sha"
    printf 'TASK_SRC=%q\n' "$task"
    printf 'TASK_COPY=%q\n' "$task_copy"
    printf 'SESSION_ID=%q\n' "$SESSION_ID"
    printf 'PI_BIN=%q\n' "$(command -v pi)"
    printf 'USE_TMUX=%q\n' "$use_tmux"
    printf 'PI_PILOT_HOME=%q\n' "$PI_PILOT_HOME"
    printf 'PI_PILOT_CONTRACT=%q\n' "$(contract_path)"
    printf 'KIND=%q\n' "$kind"
    printf 'ROLE=%q\n' "$ROLE"
    printf 'ROLE_TOOLS=%q\n' "$ROLE_TOOLS"
    printf 'ROLE_TIER=%q\n' "$ROLE_TIER"
    printf 'ACCESS=%q\n' "$ROLE_ACCESS"
    printf 'PROMPT_MODE=%q\n' "$ROLE_PROMPT_MODE"
    printf 'SYSTEM_FILE=%q\n' "$SYSTEM_FILE"
    printf 'TURN=%q\n' "$TURN"
    printf 'LIMITS=%q\n' "$limits"
    printf 'RUN_PATH=%q\n' "$PATH"
    local ext_bash="" ext quoted
    for ext in ${extensions[@]+"${extensions[@]}"}; do
      printf -v quoted '%q' "$ext"
      ext_bash="${ext_bash:+$ext_bash }$quoted"
    done
    printf 'EXTENSIONS=(%s)\n' "$ext_bash"
  } > "$meta" || return 1
}

launch_run() { # meta use_tmux self mode
  local meta="$1" use_tmux="$2" self="$3" mode="$4"
  if [ "$use_tmux" -eq 0 ]; then
    exec /bin/bash "$self" _run "$meta"
  fi
  local session_existed=0
  tmux has-session -t "=$TMUX_SESSION" 2>/dev/null && session_existed=1
  if [ "$session_existed" -eq 1 ]; then
    if ! tmux new-window -t "=$TMUX_SESSION" -n "turn-$TURN" -c "$WT_DIR" /bin/bash "$self" _run_tmux "$meta"; then
      if [ "$mode" = "send" ]; then
        tmux kill-window -t "=$TMUX_SESSION:turn-$TURN" 2>/dev/null
        rollback_send
      else
        tmux kill-session -t "=$TMUX_SESSION" 2>/dev/null
        rollback_spawn
      fi
      die "failed to create tmux window turn-$TURN in $TMUX_SESSION"
    fi
  else
    if ! tmux new-session -d -s "$TMUX_SESSION" -c "$WT_DIR" /bin/bash "$self" _run_tmux "$meta"; then
      if [ "$mode" = "send" ]; then
        tmux kill-session -t "=$TMUX_SESSION" 2>/dev/null
        rollback_send
      else
        tmux kill-session -t "=$TMUX_SESSION" 2>/dev/null
        rollback_spawn
      fi
      die "failed to start tmux session $TMUX_SESSION"
    fi
  fi
  local i=0 state
  while [ $i -lt $((STARTUP_GRACE_SECONDS * 4)) ]; do
    state=$(worker_state)
    [ "$state" = "running" ] || [ "$state" = "finished" ] && break
    if ! tmux has-session -t "=$TMUX_SESSION" 2>/dev/null; then break; fi
    sleep 0.25; i=$((i + 1))
  done
  state=$(worker_state)
  if [ "$state" != "running" ] && [ "$state" != "finished" ]; then
    local pane
    pane=$(tmux capture-pane -p -t "$TMUX_SESSION" 2>/dev/null | grep -v '^$' | tail -n 15)
    if [ "$mode" = "send" ]; then
      if [ "$session_existed" -eq 1 ]; then
        tmux kill-window -t "=$TMUX_SESSION:turn-$TURN" 2>/dev/null
      else
        tmux kill-session -t "=$TMUX_SESSION" 2>/dev/null
      fi
      rollback_send
    else
      tmux kill-session -t "=$TMUX_SESSION" 2>/dev/null
      rollback_spawn
    fi
    die "worker did not start in tmux (state: $state). Pane output:
$pane"
  fi
  info "running in tmux session '$TMUX_SESSION' (attach: tmux attach -t $TMUX_SESSION)"
  info "wait for completion: $PROG wait $worker"
}

# "<provider/model>\t<reason>" for a role: the ratings suggestion, else the tier default.
_pick_model() { # role tier zdr
  local pick
  pick=$(ratings_spawn_pick "$1" "$2" "$3")
  [ -n "$pick" ] || pick=$(default_model "$2" ${3:+"$3"}) || return 1
  printf '%s\n' "$pick"
}

_die_no_model() { # tier
  local ready
  ready=$(catalog_rows | awk -F'\t' '$3=="ready" {print $1}' | sort -u | tr '\n' ' ')
  [ -n "$ready" ] || die "no provider is connected in Pi; connect any account with 'pi auth login <provider>' and repeat the command"
  die "no ready model for tier $1 (connected: ${ready% }); pick one from '$PROG models' with --model, or rate it with '$PROG models set tier <provider/model> $1'"
}

# Leaving a local model can cost money and sends the task to another provider, so spawn never
# does it alone. Exit 75 means: somebody has to decide.
_stop_local_down() { # model next_model task_copy
  local p="${1%%/*}" in out price=""
  rm -f "$3"
  echo "$PROG: error: the local server of $p does not respond ($(local_base_url "$p")); $1 was not started" >&2
  if [ -n "$2" ]; then
    in=$(_catalog_field "${2%%/*}" "${2#*/}" 6); out=$(_catalog_field "${2%%/*}" "${2#*/}" 7)
    [ -z "$in$out" ] || price=" (USD per 1M tokens: ${in:-?} in, ${out:-?} out)"
    echo "  next option: $2$price" >&2
    echo "  decision needed: start the local server and repeat the command, or repeat it with --model $2" >&2
  else
    echo "  no other model is ready; start the local server and repeat the command" >&2
  fi
  exit 75
}

cmd_spawn() {
  # compare sets this for its contestants. It is read here and removed, so the worker never sees it.
  local from_compare=0
  [ "${PI_PILOT_COMPARE:-}" = 1 ] && from_compare=1
  unset PI_PILOT_COMPARE
  local worker="" task="" message="" prompt_file="" role="" model="" thinking="" base="HEAD" use_tmux=0
  local limits="${PI_PILOT_LIMITS:-$DEFAULT_LIMITS}"
  local -a extensions=()
  worker="${1:-}"; [ $# -gt 0 ] && shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --task) need_val "$@"; task="$2"; shift 2 ;;
      --message) need_val "$@"; message="$2"; shift 2 ;;
      --prompt-file) need_val "$@"; prompt_file="$2"; shift 2 ;;
      --role) need_val "$@"; role="$2"; shift 2 ;;
      --model) need_val "$@"; model="$2"; shift 2 ;;
      --thinking) need_val "$@"; thinking="$2"; shift 2 ;;
      --extension) need_val "$@"; extensions+=("$2"); shift 2 ;;
      --limits) need_val "$@"; limits="$2"; shift 2 ;;
      --base) need_val "$@"; base="$2"; shift 2 ;;
      --tmux) use_tmux=1; shift ;;
      -h|--help) usage; exit 0 ;;
      *) usage_die "unknown argument: $1" ;;
    esac
  done
  [ -n "$worker" ] || usage_die "missing <name>"
  valid_name "$worker" || die "invalid worker name '$worker' (letters, digits, . _ -; no leading '.' or '-', no '..', no '.lock' suffix)"
  if [ -n "$task" ] && [ -n "$message" ]; then usage_die "use --task or --message, not both"; fi
  [ -n "$task" ] || [ -n "$message" ] || usage_die "missing --task or --message"
  [ -z "$task" ] || [ -f "$task" ] || die "task file not found: $task"
  [ -z "$prompt_file" ] || [ -r "$prompt_file" ] || die "cannot read $prompt_file"
  case "$model" in -*|*[!A-Za-z0-9._:/-]*) die "invalid --model '$model'" ;; esac
  [ -z "$model" ] || case "$model" in */?*) ;; *) die "--model must be <provider>/<id>, got '$model'" ;; esac
  case "$(lower "$model")" in *muse-spark*) die "Muse Spark models are not allowed for workers" ;; esac
  case "$base" in -*) die "invalid --base '$base'" ;; esac
  case "$thinking" in -*) die "invalid --thinking '$thinking'" ;; esac
  limits_or_die "$limits"
  load_models_lib
  local extension_source
  for extension_source in ${extensions[@]+"${extensions[@]}"}; do extension_source_valid "$extension_source"; done

  require_cmd git; require_cmd jq; require_cmd pi; require_cmd perl
  [ "$use_tmux" -eq 1 ] && require_cmd tmux
  local contract
  contract=$(contract_path)
  [ -f "$contract" ] || die "worker contract not found: $contract"

  resolve_repo
  set_paths "$REPO_NAME" "$worker"

  local ts task_copy
  ts=$(date +%Y%m%d-%H%M%S)
  task_copy="$TASK_DIR/$worker-$ts.md"
  mkdir -p "$(dirname "$WT_DIR")" "$TASK_DIR" "$LOG_DIR" || die "cannot create state directories under $PI_PILOT_HOME"
  if [ -n "$task" ]; then
    cp "$task" "$task_copy" || die "cannot copy task to $task_copy"
  else
    printf '%s\n' "$message" > "$task_copy" || die "cannot write $task_copy"
  fi
  task=$(cd "$(dirname "$task_copy")" && pwd -P)/$(basename "$task_copy")

  local kind
  if [ -z "$role" ]; then
    if [ "$(task_kind "$task_copy")" = research ]; then role=researcher; else role=implementer; fi
  fi
  ROLE="$role"
  load_role "$role"
  if [ "$ROLE_ACCESS" = read ]; then kind=research; else kind=change; fi
  local z=""
  if is_zdr_repo "$REPO_ROOT" "$REPO_NAME"; then z=zdr; fi
  local explicit="$model" pick=""
  LOCAL_DOWN=""
  load_ratings_lib
  if [ -z "$model" ]; then
    pick=$(_pick_model "$role" "$ROLE_TIER" "$z") || {
      # An account connected through an environment variable leaves no trace to watch: look again.
      catalog_ensure --refresh
      pick=$(_pick_model "$role" "$ROLE_TIER" "$z") || _die_no_model "$ROLE_TIER"
    }
    model=${pick%%	*}
  fi
  while local_provider_down "${model%%/*}"; do
    LOCAL_DOWN="$LOCAL_DOWN ${model%%/*}"
    pick=$(_pick_model "$role" "$ROLE_TIER" "$z" 2>/dev/null) || pick=""
    if [ -n "$explicit" ] || [ -z "$pick" ] || ! provider_is_local "${pick%%/*}"; then
      _stop_local_down "$model" "${pick%%	*}" "$task_copy"
    fi
    info "warning: the local server of ${model%%/*} does not respond; using another local model"
    model=${pick%%	*}
  done
  [ -n "$explicit" ] || info "model: $model (${pick#*	})"
  if [ -z "$thinking" ] && [ -n "$ROLE_THINKING" ]; then thinking="$ROLE_THINKING"; fi
  case "$model" in -*|*[!A-Za-z0-9._:/-]*) die "invalid --model '$model'" ;; esac
  case "$model" in */?*) ;; *) die "--model must be <provider>/<id>, got '$model'" ;; esac
  case "$(lower "$model")" in *muse-spark*) die "Muse Spark models are not allowed for workers" ;; esac
  load_models_lib
  local mt
  mt=$(model_tier "$model")
  case "$mt" in
    block) die "model $model is blocked by policy" ;;
    free-unapproved) die "$model is a free hosted model and needs explicit approval: pi-pilot models approve $model (ask the user first)" ;;
    unrated) info "warning: $model is not rated in the model policy (pi-pilot models set tier …)" ;;
  esac
  local prov
  prov=${model%%/*}
  if provider_exhausted "$prov" >/dev/null 2>&1; then
    local reason pick
    reason=$(provider_exhausted "$prov" 2>/dev/null)
    pick=$(default_model "$ROLE_TIER" ${z:+"$z"} 2>/dev/null) || pick=""
    if [ -n "$pick" ]; then
      info "warning: provider exhausted ($reason); failover pick: ${pick%%	*}"
    else
      info "warning: provider exhausted ($reason); no failover model available"
    fi
  fi
  if [ "$(_policy_budget_spec "$prov" 2>/dev/null)" = go-usage ]; then
    local win winpct winreset winreset_time
    while read -r win winpct winreset; do
      [ "$win" = 5h ] || continue
      case "$winpct" in ''|*[!0-9]*) continue ;; esac
      if [ "$winpct" -ge 80 ]; then
        winreset_time=$(_go_resets_human "$winreset")
        info "warning: $prov 5h window at $winpct% (resets $winreset_time); this run spends from it"
      fi
      break
    done < <(go_usage_windows 2>/dev/null)
  fi
  enforce_retention_policy "$REPO_ROOT" "$REPO_NAME" "$model"

  [ -e "$WT_DIR" ] && die "worker '$worker' already exists for repo '$REPO_NAME' ($WT_DIR)"
  git -C "$REPO_ROOT" show-ref --verify --quiet "refs/heads/$BRANCH" && die "branch $BRANCH already exists in $REPO_ROOT"
  if [ "$use_tmux" -eq 1 ] && tmux has-session -t "=$TMUX_SESSION" 2>/dev/null; then
    die "tmux session $TMUX_SESSION already exists"
  fi
  local base_sha
  base_sha=$(git -C "$REPO_ROOT" rev-parse --verify --quiet --end-of-options "$base^{commit}") || die "base ref not found: $base"

  local provider auth auth_provider
  provider="${model%%/*}"
  load_models_lib
  auth_provider=$(policy_auth_provider "$provider")
  auth=$(provider_auth_status "$provider")
  [ "$auth" = "ready" ] || die "pi auth check --provider $auth_provider returned '${auth:-<empty>}', expected 'ready'"
  local ext_path
  if ext_path=$(policy_extension_path "$provider"); then
    extension_source_valid "$ext_path"
  fi

  claim_repo_name

  if [ -n "$(git --no-optional-locks -C "$REPO_ROOT" status --porcelain 2>/dev/null)" ]; then
    info "warning: main repo has uncommitted changes; the worker starts from $base and will not see them"
  fi

  # Only a warning, so it comes after every check that can refuse the spawn.
  if load_repeat_lib; then _warn_repeated_task "$task_copy" "$role" "$from_compare"; fi

  rm -f "$STATE_PREFIX.exit" "$STATE_PREFIX.pid" "$STATE_PREFIX.latest"
  if ! git -C "$REPO_ROOT" worktree add --quiet -b "$BRANCH" "$WT_DIR" "$base_sha"; then
    rm -f "$task_copy"
    die "git worktree add failed"
  fi

  TEAM_DIR=$(team_dir "$REPO_NAME" "$worker")
  mkdir -p "$TEAM_DIR" || { rollback_spawn; die "cannot create $TEAM_DIR"; }
  SYSTEM_FILE="$TEAM_DIR/system.md"
  { role_prompt; if [ -n "$prompt_file" ]; then echo; cat "$prompt_file"; fi; } > "$SYSTEM_FILE" \
    || { rollback_spawn; die "cannot write $SYSTEM_FILE"; }
  SESSION_ID="pi-$worker-$ts"; TURN=1
  local extensions_json
  extensions_json=$(printf '%s\n' ${extensions[@]+"${extensions[@]}"} | jq -Rsc 'split("\n") | map(select(length > 0))')
  jq -n --argjson extensions "$extensions_json" --arg name "$worker" --arg repo "$REPO_NAME" --arg role "$ROLE" --arg model "$model" \
    --arg thinking "$thinking" --arg session "$SESSION_ID" --arg worktree "$WT_DIR" --arg branch "$BRANCH" \
    --arg base "$base@$base_sha" --arg access "$ROLE_ACCESS" --arg pm "$ROLE_PROMPT_MODE" --arg ts "$ts" --arg limits "$limits" \
    --arg created "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{name: $name, repo: $repo, role: $role, model: $model,
      thinking: (if $thinking == "" then null else $thinking end), extensions: $extensions, session: $session, transport: "turn",
      worktree: $worktree, branch: $branch, base: $base, access: $access, prompt_mode: $pm, limits: $limits,
      turns: 1, turn_ts: [$ts], created: $created}' > "$TEAM_DIR/teammate.json" \
    || { rollback_spawn; die "cannot write $TEAM_DIR/teammate.json"; }

  local meta self
  meta="$STATE_PREFIX-$ts.meta"
  self=$(cd "$(dirname "$0")" && pwd -P)/$(basename "$0")

  write_meta "$meta" || { rollback_spawn; die "cannot write $meta"; }
  echo "$ts" > "$STATE_PREFIX.latest"

  info "worker '$worker' → $WT_DIR (branch $BRANCH, model $model)"

  launch_run "$meta" "$use_tmux" "$self" spawn
}

# ---------------------------------------------------------------- status

cmd_status() {
  local only_repo="" json=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) need_val "$@"; only_repo="$2"; shift 2 ;;
      --json) json=1; shift ;;
      -h|--help) usage; exit 0 ;;
      *) usage_die "unknown argument: $1" ;;
    esac
  done
  if [ "$json" -eq 1 ]; then
    require_cmd jq
    _status_rows json | jq -s .
  else
    _status_rows text
  fi
}

_status_rows() { # text|json; reads only_repo from cmd_status. json prints one object per worker
  local format="$1"
  local root="$PI_PILOT_HOME/worktrees" any=0 repo_dir wt repo worker state ts model changed role turns tj skipped=0 is_worker
  if [ ! -d "$root" ]; then
    [ "$format" = json ] || echo "no workers"
    return 0
  fi
  for repo_dir in "$root"/*; do
    [ -d "$repo_dir" ] || continue
    repo=$(basename "$repo_dir")
    [ -n "$only_repo" ] && [ "$repo" != "$only_repo" ] && continue
    for wt in "$repo_dir"/*; do
      [ -d "$wt" ] || continue
      worker=$(basename "$wt")
      set_paths "$repo" "$worker"
      tj="$(team_dir "$repo" "$worker")/teammate.json"
      is_worker=0
      [ -f "$STATE_PREFIX.latest" ] && is_worker=1
      [ "$is_worker" -eq 0 ] && [ -f "$tj" ] && is_worker=1
      [ "$is_worker" -eq 0 ] && { skipped=$((skipped + 1)); continue; }
      role="-"; turns="-"
      [ -f "$tj" ] && { role=$(jq -r .role "$tj"); turns=$(jq -r .turns "$tj"); }
      if [ "$any" -eq 0 ] && [ "$format" = text ]; then
        printf '%-20s %-20s %-20s %-12s %-10s %-34s %-8s %s\n' REPO WORKER ROLE TURNS STATE MODEL CHANGED SUMMARY
      fi
      any=1
      state=$(worker_state)
      [ "$state" = "finished" ] && state="exit:$(cat "$STATE_PREFIX.exit")"
      ts=""; model="?"
      [ -f "$STATE_PREFIX.latest" ] && ts=$(cat "$STATE_PREFIX.latest")
      if [ -n "$ts" ] && [ -f "$STATE_PREFIX-$ts.meta" ]; then
        model=$(sed -n "s/^MODEL=//p" "$STATE_PREFIX-$ts.meta")
      fi
      changed=$(git --no-optional-locks -C "$wt" status --porcelain 2>/dev/null | wc -l | tr -d ' ')
      if [ "$format" = json ]; then
        jq -n --arg repo "$repo" --arg worker "$worker" --arg role "$role" --arg turns "$turns" --arg state "$state" \
          --arg model "$model" --arg changed "$changed" --arg summary "${ts:+$STATE_PREFIX-$ts.summary.md}" '
          def known: if . == "" or . == "-" or . == "?" or . == "null" then null else . end;
          {repo: $repo, worker: $worker, role: ($role | known), turns: ($turns | known | if . then tonumber else . end),
           state: (if $state | startswith("exit:") then "finished" else $state end), exit_code: (if $state | startswith("exit:") then ($state[5:] | tonumber? // null) else null end),
           model: ($model | known), changed_files: ($changed | tonumber), summary: ($summary | known)}'
        continue
      fi
      printf '%-20s %-20s %-20s %-12s %-10s %-34s %-8s %s\n' "$repo" "$worker" "$role" "$turns" "$state" "$model" "$changed" \
        "${ts:+$STATE_PREFIX-$ts.summary.md}"
    done
  done
  [ "$any" -eq 1 ] || [ "$format" = json ] || echo "no workers"
  if [ "$skipped" -gt 0 ]; then
    echo "pi-pilot: skipped $skipped directories under $root that are not pi-pilot workers" >&2
  fi
}

# ---------------------------------------------------------------- wait

cmd_wait() {
  local worker="${1:-}" repo=""
  [ $# -gt 0 ] && shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) need_val "$@"; repo="$2"; shift 2 ;;
      *) usage_die "unknown argument: $1" ;;
    esac
  done
  [ -n "$worker" ] || usage_die "missing <worker>"
  valid_name "$worker" || die "invalid worker name: $worker"
  resolve_repo_name "$repo"
  set_paths "$REPO_NAME" "$worker"
  # A concurrent spawn may not have created any state yet, so allow a short grace period.
  local state waited=0
  while :; do
    state=$(worker_state)
    case "$state" in
      finished) break ;;
      running) ;;
      none)
        [ "$waited" -lt 10 ] || die "no runs recorded for worker '$worker' in repo '$REPO_NAME'"
        ;;
      starting)
        [ "$waited" -lt "$STARTUP_GRACE_SECONDS" ] || die "worker '$worker' never started"
        ;;
      dead) die "worker '$worker' is not running and recorded no exit code (crashed or killed)" ;;
    esac
    sleep 1; waited=$((waited + 1))
  done
  local ts code
  ts=$(cat "$STATE_PREFIX.latest")
  code=$(cat "$STATE_PREFIX.exit")
  [ -f "$STATE_PREFIX-$ts.summary.md" ] && cat "$STATE_PREFIX-$ts.summary.md"
  exit "$code"
}

# ---------------------------------------------------------------- send

cmd_send() {
  local worker="" message="" file="" use_tmux=0 repo_opt="" state ts turn task_copy meta self tj PREV_EXIT="" extension_source limits=
  local -a extensions=()
  [ $# -gt 0 ] && case "$1" in -*) ;; *) worker="$1"; shift ;; esac
  while [ $# -gt 0 ]; do
    case "$1" in
      --message) need_val "$@"; message="$2"; shift ;;
      --file) need_val "$@"; file="$2"; shift ;;
      --repo) need_val "$@"; repo_opt="$2"; shift ;;
      --limits) need_val "$@"; limits="$2"; shift ;;
      --tmux) use_tmux=1 ;;
      -h|--help) usage; exit 0 ;;
      *) usage_die "unknown argument: $1" ;;
    esac
    shift
  done
  [ -n "$worker" ] || usage_die "missing <name>"
  valid_name "$worker" || die "invalid worker name: $worker"
  if [ -n "$message" ] && [ -n "$file" ]; then usage_die "use --message or --file, not both"; fi
  [ -n "$message" ] || [ -n "$file" ] || usage_die "missing --message or --file"
  [ -z "$file" ] || [ -r "$file" ] || die "cannot read $file"
  [ -z "$limits" ] || limits_or_die "$limits"
  [ "$use_tmux" -eq 0 ] || require_cmd tmux
  resolve_repo_name "$repo_opt"
  set_paths "$REPO_NAME" "$worker"
  TEAM_DIR=$(team_dir "$REPO_NAME" "$worker"); tj="$TEAM_DIR/teammate.json"
  [ -f "$tj" ] || die "no teammate '$worker' in $REPO_NAME (spawned before teammates existed, or never spawned)"
  rm -f "$tj.prev"
  [ -d "$WT_DIR" ] || die "worktree missing: $WT_DIR"
  state=$(worker_state)
  case "$state" in running|starting) echo "$PROG: busy: a turn of '$worker' is still running; wait for it first" >&2; exit 65 ;; esac
  [ -f "$STATE_PREFIX.exit" ] && PREV_EXIT=$(cat "$STATE_PREFIX.exit")

  ROLE=$(jq -r .role "$tj"); model=$(jq -r .model "$tj"); thinking=$(jq -r '.thinking // ""' "$tj")
  # Teammates spawned before limits existed get today's default.
  [ -n "$limits" ] || limits=$(jq -r --arg d "${PI_PILOT_LIMITS:-$DEFAULT_LIMITS}" '.limits // $d' "$tj")
  limits_or_die "$limits"
  while IFS= read -r extension_source; do
    [ -n "$extension_source" ] && extensions+=("$extension_source")
  done < <(jq -r '.extensions[]? // empty' "$tj")
  SESSION_ID=$(jq -r .session "$tj"); base=$(jq -r '.base | sub("@[0-9a-f]+$"; "")' "$tj")
  load_role "$ROLE"
  SYSTEM_FILE="$TEAM_DIR/system.md"

  local kind
  if [ "$ROLE_ACCESS" = read ]; then kind=research; else kind=change; fi
  turn=$(( $(jq -r .turns "$tj") + 1 )); TURN="$turn"
  ts=$(date +%Y%m%d-%H%M%S)
  while [ -e "$STATE_PREFIX-$ts.meta" ]; do sleep 1; ts=$(date +%Y%m%d-%H%M%S); done
  mkdir -p "$TASK_DIR" "$LOG_DIR"
  task_copy="$TASK_DIR/$worker-$ts.md"
  if [ -n "$file" ]; then cp "$file" "$task_copy"; else printf '%s\n' "$message" > "$task_copy"; fi || die "cannot write $task_copy"
  base_sha=$(git -C "$WT_DIR" rev-parse HEAD) || die "cannot read HEAD of $WT_DIR"
  task="${file:-<message>}"
  cp "$tj" "$tj.prev" || die "cannot back up $tj"
  # shellcheck disable=SC2015 # both failures need the rollback
  jq --arg ts "$ts" '.turns += 1 | .turn_ts += [$ts]' "$tj" > "$tj.tmp" && mv "$tj.tmp" "$tj" || { rollback_send; die "cannot update $tj"; }
  rm -f "$STATE_PREFIX.exit" "$STATE_PREFIX.pid"
  meta="$STATE_PREFIX-$ts.meta"
  write_meta "$meta" || { rollback_send; die "cannot write $meta"; }
  echo "$ts" > "$STATE_PREFIX.latest"
  self=$(cd "$(dirname "$0")" && pwd -P)/$(basename "$0")
  launch_run "$meta" "$use_tmux" "$self" send
}

# ---------------------------------------------------------------- show

cmd_show() {
  local worker="" turn="" all=0 repo_opt="" tj n ts i=0
  [ $# -gt 0 ] && case "$1" in -*) ;; *) worker="$1"; shift ;; esac
  while [ $# -gt 0 ]; do
    case "$1" in
      --turn) need_val "$@"; turn="$2"; shift ;;
      --all) all=1 ;;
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
  if [ ! -f "$tj" ]; then
    ts=$(cat "$STATE_PREFIX.latest" 2>/dev/null) || die "no teammate or worker '$worker' in $REPO_NAME"
    cat "$STATE_PREFIX-$ts.summary.md" 2>/dev/null || die "no summary yet for '$worker'"
    return 0
  fi
  n=$(jq -r '.turn_ts | length' "$tj")
  if [ -n "$turn" ] && [ "$turn" -gt "$n" ]; then die "'$worker' has $n turn(s)"; fi
  for ts in $(jq -r '.turn_ts[]' "$tj"); do
    i=$((i + 1))
    if [ "$all" -eq 1 ] || { [ -n "$turn" ] && [ "$i" -eq "$turn" ]; } || { [ -z "$turn" ] && [ "$i" -eq "$n" ]; }; then
      [ "$all" -eq 0 ] || printf '===== turn %s (%s) =====\n' "$i" "$ts"
      cat "$STATE_PREFIX-$ts.summary.md" 2>/dev/null || echo "(turn $i has no summary yet)"
    fi
  done
}
