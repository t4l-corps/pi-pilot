# shellcheck shell=bash
# pi-pilot clean library: clean and prune.
# Uses pi-pilot-common.sh.
# Sourced by bin/pi-pilot. bash 3.2-compatible.

# ---------------------------------------------------------------- clean

cmd_clean() {
  local worker="${1:-}" repo="" force=0
  [ $# -gt 0 ] && shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) need_val "$@"; repo="$2"; shift 2 ;;
      --force) force=1; shift ;;
      *) usage_die "unknown argument: $1" ;;
    esac
  done
  [ -n "$worker" ] || usage_die "missing <worker>"
  valid_name "$worker" || die "invalid worker name: $worker"
  require_cmd git
  resolve_repo_name "$repo"
  set_paths "$REPO_NAME" "$worker"
  [ -d "$REPO_ROOT/.git" ] || die "repository not found at $REPO_ROOT"

  if [ -d "$WT_DIR" ]; then
    local wt_common
    wt_common=$(git -C "$WT_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
    [ "$wt_common" = "$REPO_ROOT/.git" ] || die "$WT_DIR does not belong to $REPO_ROOT (git common dir: ${wt_common:-none})"
  fi

  local has_branch=0
  git -C "$REPO_ROOT" show-ref --verify --quiet "refs/heads/$BRANCH" && has_branch=1
  [ -d "$WT_DIR" ] || [ "$has_branch" -eq 1 ] || die "worker '$worker' not found for repo '$REPO_NAME'"

  local state
  state=$(worker_state)
  if [ "$state" = "running" ] || [ "$state" = "starting" ]; then
    [ "$force" -eq 1 ] || die "worker '$worker' is $state (use --force to stop it)"
    stop_worker
  fi

  if [ "$force" -eq 0 ]; then
    # A failing status is not "no changes": refuse rather than delete what it could not see.
    if [ -d "$WT_DIR" ]; then
      local changed
      changed=$(work_status "$WT_DIR") || die "cannot check $WT_DIR for uncommitted changes (git status failed; use --force to discard)"
      [ -z "$changed" ] || die "worktree has uncommitted changes: $WT_DIR (review/commit them, or use --force)"
    fi
    # Commits on the branch or on the worktree HEAD (even if detached) must be reachable
    # from some local non-agent branch.
    local tips="" wt_head="" others unmerged
    [ "$has_branch" -eq 1 ] && tips="$BRANCH"
    [ -d "$WT_DIR" ] && wt_head=$(git -C "$WT_DIR" rev-parse --verify --quiet HEAD 2>/dev/null)
    [ -n "$wt_head" ] && tips="$tips $wt_head"
    if [ -n "$tips" ]; then
      others=$(git -C "$REPO_ROOT" for-each-ref --format='%(refname)' refs/heads 2>/dev/null | grep -vc '^refs/heads/agent/')
      [ "$others" -gt 0 ] || die "no non-agent local branch to verify integration against (use --force to discard)"
      # The commits a teammate started from (.base in teammate.json) are not its own work, so they do
      # not count, unless its branch is the only one left that holds them.
      local tj b base_sha contains=""
      tj="$(team_dir "$REPO_NAME" "$worker")/teammate.json"
      if [ -f "$tj" ]; then
        b=$(jq -r '.base' "$tj" 2>/dev/null); b="${b##*@}"
        printf '%s' "$b" | grep -Eq '^[0-9a-f]{40}$' || b=""
        [ -n "$b" ] && contains=$(git -C "$REPO_ROOT" for-each-ref --contains "$b" --format='%(refname)' refs/heads 2>/dev/null)
      fi
      if [ -n "$contains" ] && printf '%s\n' "$contains" | grep -Fxqv -- "refs/heads/$BRANCH"; then
        base_sha="$b"
      else
        base_sha=""
      fi
      # shellcheck disable=SC2086
      unmerged=$(git -C "$REPO_ROOT" rev-list $tips --not --exclude='agent/*' --branches $base_sha) \
        || die "cannot verify integration of $BRANCH (git rev-list failed); refusing without --force"
      unmerged=$(printf '%s' "$unmerged" | grep -c .)
      [ "$unmerged" = "0" ] || die "$BRANCH has $unmerged commit(s) not integrated into any non-agent branch (use --force to discard)"
    fi
  fi

  if tmux has-session -t "=$TMUX_SESSION" 2>/dev/null; then
    tmux kill-session -t "=$TMUX_SESSION" 2>/dev/null
  fi
  if [ -d "$WT_DIR" ]; then
    git -C "$REPO_ROOT" worktree remove --force "$WT_DIR" || die "git worktree remove failed for $WT_DIR"
  fi
  git -C "$REPO_ROOT" worktree prune
  if [ "$has_branch" -eq 1 ]; then
    git -C "$REPO_ROOT" branch -D "$BRANCH" >/dev/null || die "failed to delete branch $BRANCH"
  fi
  # Pi stores sessions per cwd; the JSONL in logs/ already keeps the events.
  local session_dir
  session_dir="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}/sessions/--$(printf '%s' "${WT_DIR#/}" | tr '/' '-')--"
  [ -d "$session_dir" ] && rm -rf "$session_dir"
  rm -f "$STATE_PREFIX.pid" "$STATE_PREFIX.exit" "$STATE_PREFIX.latest" "$(team_dir "$REPO_NAME" "$worker")/teammate.json.prev"
  rmdir "$PI_PILOT_HOME/worktrees/$REPO_NAME" 2>/dev/null
  rm -rf "$(team_dir "$REPO_NAME" "$worker")"
  rm -rf "$PI_PILOT_HOME/tmp/$REPO_NAME/$worker"
  info "cleaned worker '$worker' (worktree and $BRANCH removed; logs and tasks kept in $LOG_DIR, $TASK_DIR)"
}

# ---------------------------------------------------------------- prune

cmd_prune() {
  local repo="" days=30 dry_run=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) need_val "$@"; repo="$2"; shift 2 ;;
      --older-than) need_val "$@"; days="$2"; shift 2 ;;
      --dry-run) dry_run=1; shift ;;
      -h|--help) usage; exit 0 ;;
      *) usage_die "unknown argument: $1" ;;
    esac
  done
  case "$days" in
    ''|*[!0-9]*) usage_die "--older-than must be a non-negative integer" ;;
  esac

  local tmp_repos tmp_files
  tmp_repos=$(mktemp)
  tmp_files=$(mktemp)

  if [ -n "$repo" ]; then
    valid_name "$repo" || die "invalid repo name: $repo"
    printf '%s\n' "$repo" > "$tmp_repos"
  else
    {
      local d
      for d in "$PI_PILOT_HOME"/logs/* "$PI_PILOT_HOME"/tasks/* "$PI_PILOT_HOME"/drafts/*; do
        [ -d "$d" ] || continue
        basename "$d"
      done
    } | sort -u > "$tmp_repos"
  fi

  local count=0 total_bytes=0 r log_dir task_dir draft_dir
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    log_dir="$PI_PILOT_HOME/logs/$r"
    task_dir="$PI_PILOT_HOME/tasks/$r"
    draft_dir="$PI_PILOT_HOME/drafts/$r"

    local workers=""
    if [ -d "$PI_PILOT_HOME/worktrees/$r" ]; then
      local w
      for w in "$PI_PILOT_HOME/worktrees/$r"/*; do
        [ -d "$w" ] || continue
        workers="$workers$(basename "$w") "
      done
    fi

    local dir f name dtype
    for dir in "$log_dir" "$task_dir" "$draft_dir"; do
      [ -d "$dir" ] || continue
      dtype=$(basename "$(dirname "$dir")")
      for f in "$dir"/*; do
        [ -f "$f" ] || continue
        name=$(basename "$f")
        case "$name" in .*) continue ;; esac
        is_protected "$name" "$dtype" "$workers" && continue
        printf '%s\n' "$f" >> "$tmp_files"
      done
    done
  done < "$tmp_repos"

  local f sz
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    [ -n "$(find "$f" -mtime +"$days" -print 2>/dev/null)" ] || continue
    sz=$(wc -c < "$f")
    count=$((count + 1))
    total_bytes=$((total_bytes + sz))
    if [ "$dry_run" -eq 1 ]; then
      echo "$f"
    else
      rm -f "$f"
    fi
  done < "$tmp_files"

  if [ "$dry_run" -eq 0 ]; then
    while IFS= read -r r; do
      [ -n "$r" ] || continue
      [ -d "$PI_PILOT_HOME/tasks/$r" ] && rmdir "$PI_PILOT_HOME/tasks/$r" 2>/dev/null
      [ -d "$PI_PILOT_HOME/drafts/$r" ] && rmdir "$PI_PILOT_HOME/drafts/$r" 2>/dev/null
    done < "$tmp_repos"
  fi

  if [ "$dry_run" -eq 1 ]; then
    echo "$count files, $(human_size "$total_bytes") would be reclaimed"
  else
    echo "$count files, $(human_size "$total_bytes") reclaimed"
  fi

  rm -f "$tmp_repos" "$tmp_files"
}
