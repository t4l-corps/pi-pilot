# shellcheck shell=bash
# pi-pilot shared helpers: messages, limits, roles, repository names, processes, and the policy
# of private repositories.
# shellcheck disable=SC2034 # the other libraries read what these functions set
# Uses usage and asset_dir of bin/pi-pilot; loads the models library when it needs it.
# Sourced by bin/pi-pilot before the other libraries. bash 3.2-compatible.

die() { echo "$PROG: error: $*" >&2; exit 65; }
usage_die() { echo "$PROG: $*" >&2; usage >&2; exit 64; }
info() { echo "$PROG: $*" >&2; }

# Guard for "--opt value" parsing: call as need_val "$@" before shift 2.
need_val() { [ $# -ge 2 ] && [ -n "$2" ] || usage_die "missing value for $1"; }

# Turn limits: "off" or "<warn>,<cut>,<kill>"; each a number of minutes or N[sm]. Sets
# LIMIT_WARN_S LIMIT_CUT_S LIMIT_KILL_S (empty for off); returns 1 when invalid.
parse_limits() { # spec
  LIMIT_WARN_S=""; LIMIT_CUT_S=""; LIMIT_KILL_S=""
  [ "$1" = off ] && return 0
  local IFS=, part n secs=()
  local -a parts
  read -r -a parts <<<"$1"
  [ "${#parts[@]}" -eq 3 ] || return 1
  for part in "${parts[@]}"; do
    case "$part" in
      *s) n=${part%s}; case "$n" in ''|*[!0-9]*) return 1 ;; esac; secs+=("$((10#$n))") ;;
      *m) n=${part%m}; case "$n" in ''|*[!0-9]*) return 1 ;; esac; secs+=("$((10#$n * 60))") ;;
      ''|*[!0-9]*) return 1 ;;
      *) secs+=("$((10#$part * 60))") ;;
    esac
  done
  [ "${secs[0]}" -gt 0 ] && [ "${secs[0]}" -lt "${secs[1]}" ] && [ "${secs[1]}" -lt "${secs[2]}" ] || return 1
  LIMIT_WARN_S=${secs[0]}; LIMIT_CUT_S=${secs[1]}; LIMIT_KILL_S=${secs[2]}
}

limits_or_die() { # spec
  parse_limits "$1" || usage_die "invalid --limits '$1': use off or <warn>,<cut>,<kill> (minutes, or N[sm]), increasing, e.g. 5,10,13"
}

require_cmd() { command -v "$1" >/dev/null 2>&1 || die "'$1' not found in PATH"; }

lower() { printf '%s' "$1" | tr 'A-Z' 'a-z'; }

# The changes git sees in DIR (and the pathspecs after it), new files included. A user's
# status.showUntrackedFiles=no would hide them, and clean would then delete them. Keeps the exit
# code of git: the caller decides what a failure means.
work_status() { # dir [pathspec...]
  local dir="$1"; shift
  git --no-optional-locks -C "$dir" status --porcelain --untracked-files=normal -- "$@"
}

task_kind() { # task_file; echoes "research" or "change"
  local first
  first=$(awk 'NF { sub(/^[[:space:]]+/, ""); print; exit }' "$1" 2>/dev/null || true)
  case "$first" in
    '# 'Research:*) echo research ;;
    *) echo change ;;
  esac
}

# ---------------------------------------------------------------- roles

role_file() { # role; echoes the role file (user dir first, then the clone's roles/)
  local r="$1" repo f
  case "$r" in ''|*[!A-Za-z0-9._-]*) return 1 ;; esac
  f="$PI_PILOT_HOME/roles/$r.md"
  if [ -f "$f" ]; then echo "$f"; return 0; fi
  if repo=$(asset_dir) && [ -f "$repo/roles/$r.md" ]; then echo "$repo/roles/$r.md"; return 0; fi
  return 1
}

role_field() { # file key; value of a frontmatter key (inline "# comments" stripped; a comment alone is empty)
  awk -v k="$2" '
    NR == 1 { if ($0 != "---") exit; next }
    $0 == "---" { exit }
    { i = index($0, ":"); if (i && substr($0, 1, i - 1) == k) {
        v = substr($0, i + 1); sub(/^[ \t]+/, "", v); sub(/^#.*$/, "", v); sub(/[ \t]+#.*$/, "", v); sub(/[ \t]+$/, "", v)
        print v; exit } }' "$1"
}

role_body() { # file; everything after the closing frontmatter line
  awk 'NR == 1 && $0 == "---" { fm = 1; next } fm && $0 == "---" { fm = 0; body = 1; next } body' "$1"
}

# The system prompt of the loaded role: the base body, an empty line, then the role's own body.
role_prompt() {
  if [ -n "$ROLE_BASE_FILE" ]; then role_body "$ROLE_BASE_FILE"; echo; fi
  role_body "$ROLE_FILE"
}

role_check_file() { # role file; dies (65) unless the file has frontmatter and its name is the role
  [ "$(sed -n 1p "$2")" = "---" ] || die "role file $2: missing frontmatter"
  [ "$(role_field "$2" name)" = "$1" ] || die "role file $2: 'name' must be '$1'"
}

role_value() { # key; the loaded role's own value, else the base's (empty when neither sets it)
  local v
  v=$(role_field "$ROLE_FILE" "$1")
  if [ -z "$v" ] && [ -n "$ROLE_BASE_FILE" ]; then v=$(role_field "$ROLE_BASE_FILE" "$1"); fi
  echo "$v"
}

_role_read_conflict() { # file tool; access is 'read' but the tool needs write: say where the conflict comes from
  if [ -n "$ROLE_BASE" ] && [ -z "$(role_field "$1" access)" ]; then
    die "role file $1: access 'read' is inherited from '$ROLE_BASE', which forbids tool '$2'; set 'access: write' or remove '$2' from 'tools'"
  fi
  if [ -n "$ROLE_BASE" ] && [ -z "$(role_field "$1" tools)" ]; then
    die "role file $1: tools are inherited from '$ROLE_BASE', and access 'read' forbids '$2'; set 'tools' without edit or write"
  fi
  die "role file $1: access 'read' forbids tool '$2'"
}

# Validates the `models:` list of a role: entries of provider/model, separated by commas or spaces.
# Prints the entries space-separated; on an invalid entry, prints that entry and returns 1.
role_models_list() { # value
  local e out=""
  while IFS= read -r e; do
    [ -n "$e" ] || continue
    case "$e" in */*) ;; *) printf '%s\n' "$e"; return 1 ;; esac
    case "$e" in -*|/*|*/|*[!A-Za-z0-9._:/-]*) printf '%s\n' "$e"; return 1 ;; esac
    # Muse Spark is refused for workers in every spelling, as in spawn --model.
    case "$(lower "$e")" in *muse-spark*) printf '%s\n' "$e"; return 1 ;; esac
    out="${out:+$out }$e"
  done < <(printf '%s\n' "$1" | tr ',' '\n' | tr '\t' '\n' | tr ' ' '\n')
  printf '%s\n' "$out"
}

# rc 0 when the line after `models:` in the frontmatter is a YAML list item (`- ...`). The list
# takes one line, so such a role is refused rather than read without its models.
role_models_items() { # file
  awk 'NR == 1 { next } $0 == "---" { exit } want { if ($0 ~ /^[ \t]*-/) found = 1; exit }
    /^models:/ { want = 1 } END { exit !found }' "$1"
}

# Sets ROLE_FILE ROLE_BASE ROLE_BASE_FILE ROLE_ACCESS ROLE_TOOLS ROLE_TIER ROLE_PROMPT_MODE ROLE_THINKING
# ROLE_MODELS; dies (65) if invalid. 'extends' takes what the role does not set from its base; one level only.
load_role() { # role
  local f t
  f=$(role_file "$1") || die "unknown role '$1' (looked in $PI_PILOT_HOME/roles and <clone>/roles)"
  ROLE_FILE="$f"
  role_check_file "$1" "$f"
  ROLE_BASE=$(role_field "$f" extends)
  ROLE_BASE_FILE=""
  if [ -n "$ROLE_BASE" ]; then
    [ "$ROLE_BASE" != "$1" ] || die "role file $f: a role cannot extend itself"
    ROLE_BASE_FILE=$(role_file "$ROLE_BASE") || die "role file $f: extends unknown role '$ROLE_BASE' (looked in $PI_PILOT_HOME/roles and <clone>/roles)"
    role_check_file "$ROLE_BASE" "$ROLE_BASE_FILE"
    [ -z "$(role_field "$ROLE_BASE_FILE" extends)" ] || die "role file $f: base '$ROLE_BASE' ($ROLE_BASE_FILE) has 'extends' too; only one level of extends is allowed"
  fi
  # A field inherited from the base: one line here, and one in write_meta or cmd_spawn if the run needs it.
  ROLE_ACCESS=$(role_value access)
  ROLE_TOOLS=$(role_value tools)
  ROLE_TIER=$(role_value tier)
  ROLE_PROMPT_MODE=$(role_value prompt_mode)
  ROLE_THINKING=$(role_value thinking)
  # The list is inherited like the other fields. The syntax checks go to the file that gives the
  # value, and a YAML list in the role's own file is always an error, even when it sets nothing.
  local mfile="$f"
  if [ -z "$(role_field "$f" models)" ] && [ -n "$ROLE_BASE_FILE" ]; then mfile="$ROLE_BASE_FILE"; fi
  role_models_items "$f" && die "role file $f: 'models' takes one line, written as 'models: a/x, b/y' (not a YAML list)"
  if [ "$mfile" != "$f" ] && role_models_items "$mfile"; then die "role file $mfile: 'models' takes one line, written as 'models: a/x, b/y' (not a YAML list)"; fi
  # On an invalid entry the assignment leaves that entry in ROLE_MODELS for the message.
  ROLE_MODELS=$(role_models_list "$(role_value models)") || die "role file $mfile: invalid 'models' entry '$ROLE_MODELS' (use provider/model, separated by commas or spaces; no Muse Spark)"
  [ -n "$ROLE_PROMPT_MODE" ] || ROLE_PROMPT_MODE=append
  case "$ROLE_ACCESS" in write|read) ;; *) die "role file $f: access must be 'write' or 'read'" ;; esac
  case "$ROLE_TIER" in mechanical|normal|complex) ;; *) die "role file $f: tier must be mechanical, normal, or complex" ;; esac
  case "$ROLE_PROMPT_MODE" in append|replace) ;; *) die "role file $f: prompt_mode must be 'append' or 'replace'" ;; esac
  [ -n "$ROLE_TOOLS" ] || die "role file $f: 'tools' is required"
  for t in $(printf '%s' "$ROLE_TOOLS" | tr ',' ' '); do
    case "$t" in
      read|bash|grep|find|ls) ;;
      edit|write) [ "$ROLE_ACCESS" = write ] || _role_read_conflict "$f" "$t" ;;
      *) die "role file $f: unknown tool '$t'" ;;
    esac
  done
}

team_dir() { echo "$PI_PILOT_HOME/teams/$1/$2"; } # repo name

valid_name() {
  case "$1" in
    ''|-*|.*|*..*|*.lock|*[!A-Za-z0-9._-]*) return 1 ;;
  esac
  return 0
}

human_size() { # bytes; prints KB/MB
  local bytes="$1" kb mb
  if [ "$bytes" -lt 1024 ]; then
    echo "0KB"
  elif [ "$bytes" -lt 1048576 ]; then
    kb=$(( (bytes + 512) / 1024 ))
    echo "${kb}KB"
  else
    mb=$(( (bytes + 524288) / 1048576 ))
    echo "${mb}MB"
  fi
}

is_protected() { # basename dir_type workers_string
  local base="$1" dtype="$2" workers="$3" worker
  # shellcheck disable=SC2086
  for worker in $workers; do
    case "$dtype" in
      logs)
        case "$base" in
          "$worker".latest|"$worker".pid|"$worker".exit) return 0 ;;
          "$worker"-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9].*) return 0 ;;
        esac ;;
      tasks)
        case "$base" in
          "$worker"-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9].md) return 0 ;;
        esac ;;
      drafts)
        case "$base" in
          "$worker".md) return 0 ;;
        esac ;;
    esac
  done
  return 1
}

# Sets REPO_ROOT and REPO_NAME for the main repository containing $PWD.
resolve_repo() {
  local top common
  top=$(git rev-parse --show-toplevel 2>/dev/null) || die "not inside a git repository"
  common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || die "cannot resolve git common dir"
  case "$common" in
    */.git) REPO_ROOT="${common%/.git}" ;;
    *) die "bare or unusual repository layout is not supported ($common)" ;;
  esac
  if [ -n "${PI_PILOT_WORKER_REPO:-}" ] && [ "$REPO_ROOT" = "$PI_PILOT_WORKER_REPO" ]; then
    die "refusing to act on $REPO_ROOT from inside one of its workers"
  fi
  case "$top" in
    "$PI_PILOT_HOME"/worktrees/*) die "refusing to run inside a worker worktree ($top); run from the main repository" ;;
  esac
  REPO_NAME=$(basename "$REPO_ROOT")
  valid_name "$REPO_NAME" || die "unsupported repository directory name '$REPO_NAME' (use letters, digits, . _ -)"
}

repo_marker() { echo "$PI_PILOT_HOME/logs/$1/.repo-root"; }

# Two repositories with the same directory name would share state; refuse that.
# Records the owner on first use.
claim_repo_name() {
  local marker owner
  marker=$(repo_marker "$REPO_NAME")
  if [ -f "$marker" ]; then
    owner=$(cat "$marker")
    [ "$owner" = "$REPO_ROOT" ] && return 0
    if [ -d "$owner/.git" ]; then
      die "repo name '$REPO_NAME' already belongs to $owner; rename one of the directories (or remove $marker if that repo is gone)"
    fi
    info "repo name '$REPO_NAME' previously belonged to missing path $owner; reassigning to $REPO_ROOT"
  fi
  mkdir -p "$(dirname "$marker")" || die "cannot create $(dirname "$marker")"
  printf '%s\n' "$REPO_ROOT" > "$marker"
}

# Sets REPO_NAME/REPO_ROOT from --repo (via the ownership marker) or the current repository.
resolve_repo_name() {
  if [ -n "${1:-}" ]; then
    valid_name "$1" || die "invalid repo name: $1"
    REPO_NAME="$1"
    local marker
    marker=$(repo_marker "$REPO_NAME")
    [ -f "$marker" ] || die "unknown repo '$REPO_NAME' (no $marker)"
    REPO_ROOT=$(cat "$marker")
  else
    resolve_repo
    local marker
    marker=$(repo_marker "$REPO_NAME")
    if [ -f "$marker" ] && [ "$(cat "$marker")" != "$REPO_ROOT" ]; then
      die "workers named under '$REPO_NAME' belong to $(cat "$marker"), not $REPO_ROOT"
    fi
  fi
}

set_paths() { # repo worker
  WT_DIR="$PI_PILOT_HOME/worktrees/$1/$2"
  TASK_DIR="$PI_PILOT_HOME/tasks/$1"
  LOG_DIR="$PI_PILOT_HOME/logs/$1"
  STATE_PREFIX="$LOG_DIR/$2"
  BRANCH="agent/$2"
  TMUX_SESSION=$(printf 'pi-%s-%s' "$1" "$2" | tr '.:' '__')
}

# The worker contract: PI_PILOT_CONTRACT, the installed skill, or the copy that comes with pi-pilot.
contract_path() {
  local f="$PI_PILOT_CONTRACT" d
  if [ -z "$f" ]; then
    f="$HOME/.claude/skills/pi-pilot/worker-contract.md"
    if [ ! -f "$f" ] && d=$(asset_dir); then f="$d/skill/pi-pilot/worker-contract.md"; fi
  fi
  printf '%s\n' "$f"
}

# ---------------------------------------------------------------- process ownership

pid_alive() { [ -n "${1:-}" ] && kill -0 "$1" 2>/dev/null; }

# True if PID is alive and its command line contains NEEDLE (guards against PID reuse).
pid_owned() { # pid needle
  pid_alive "$1" || return 1
  ps -p "$1" -o command= 2>/dev/null | grep -qF -- "$2"
}

# Sets RUN_META, RUN_SESSION, RUN_PID, PI_PID for the latest run (empty when unknown).
load_run_state() {
  local ts=""
  RUN_META=""; RUN_SESSION=""; RUN_PID=""; PI_PID=""
  [ -f "$STATE_PREFIX.latest" ] && ts=$(cat "$STATE_PREFIX.latest")
  [ -n "$ts" ] || return 0
  RUN_META="$STATE_PREFIX-$ts.meta"
  RUN_SESSION=$(sed -n 's/^SESSION_ID=//p' "$RUN_META" 2>/dev/null | head -n 1)
  [ -n "$RUN_SESSION" ] || RUN_SESSION="pi-$(basename "$STATE_PREFIX")-$ts"
  if [ -f "$STATE_PREFIX.pid" ]; then
    RUN_PID=$(sed -n 1p "$STATE_PREFIX.pid")
    PI_PID=$(sed -n 2p "$STATE_PREFIX.pid")
  fi
}

runner_owned() { [ -n "$RUN_META" ] && pid_owned "$RUN_PID" "$RUN_META"; }
pi_owned() { [ -n "$RUN_SESSION" ] && pid_owned "$PI_PID" "--session-id $RUN_SESSION"; }

file_age() { # seconds since mtime
  local m
  # GNU stat first: on GNU, `stat -f` means filesystem status and would not fail.
  m=$(stat -c %Y "$1" 2>/dev/null) || m=$(stat -f %m "$1" 2>/dev/null) || { echo 999999; return; }
  echo $(( $(date +%s) - m ))
}

# Prints running | starting | finished | dead | none
worker_state() {
  load_run_state
  [ -n "$RUN_META" ] || { echo none; return; }
  [ -f "$STATE_PREFIX.exit" ] && { echo finished; return; }
  if runner_owned || pi_owned; then echo running; return; fi
  if [ "$(file_age "$RUN_META")" -lt "$STARTUP_GRACE_SECONDS" ]; then echo starting; return; fi
  if tmux has-session -t "=$TMUX_SESSION" 2>/dev/null && [ ! -f "$STATE_PREFIX.pid" ]; then
    echo starting; return
  fi
  echo dead
}

# Terminates the worker's Pi process group and runner, waiting briefly for them to exit.
stop_worker() {
  load_run_state
  if pi_owned; then
    kill -TERM -- "-$PI_PID" 2>/dev/null || kill -TERM "$PI_PID" 2>/dev/null
  fi
  if runner_owned; then
    kill -TERM "$RUN_PID" 2>/dev/null
  fi
  local i=0
  while [ $i -lt 20 ] && { pi_owned || runner_owned; }; do sleep 0.25; i=$((i + 1)); done
  if pi_owned; then kill -KILL -- "-$PI_PID" 2>/dev/null || kill -KILL "$PI_PID" 2>/dev/null; fi
  if runner_owned; then kill -KILL "$RUN_PID" 2>/dev/null; fi
  return 0
}

# ---------------------------------------------------------------- policy

# Prints the matched entry (including any @date) and returns 0; returns 1 if not found.
find_in_list() { # needle, space-separated list (case-insensitive, ignores @date)
  local needle item base
  needle=$(lower "$1")
  for item in $2; do
    base="${item%%@*}"
    [ "$(lower "$base")" = "$needle" ] && { printf '%s' "$item"; return 0; }
  done
  return 1
}

in_list() { # needle, space-separated list (case-insensitive, ignores @date)
  find_in_list "$@" >/dev/null
}

is_zdr_repo() { # repo_root repo_name
  load_models_lib
  local haystack item
  haystack=$(lower "$2 $(git -C "$1" config --get-regexp '^remote\..*\.url$' 2>/dev/null | awk '{print $2}' | tr '\n' ' ')")
  for item in $(zdr_repos); do
    case "$haystack" in *"$(lower "$item")"*) return 0 ;; esac
  done
  return 1
}

enforce_retention_policy() { # repo_root repo_name model
  is_zdr_repo "$1" "$2" || return 0
  load_models_lib
  local provider="${3%%/*}" id="${3#*/}" entry date_part today warn_date
  id="${id%%:*}"
  if provider_is_local "$provider"; then return 0; fi
  entry=$(find_in_list "$provider/$id" "$(zdr_models)") && {
    date_part="${entry#*@}"
    if [ "$date_part" != "$entry" ]; then
      today=$(date +%Y-%m-%d)
      if [ "$date_part" \< "$today" ]; then
        die "repo '$2' ZDR allowlist entry for model '$provider/$id' expired on $date_part; zero-retention agreement has expired. Re-check the provider's privacy terms and update PI_PILOT_ZDR_MODELS"
      fi
      warn_date=$(date -d "+7 days" +%Y-%m-%d 2>/dev/null) || warn_date=$(date -v+7d +%Y-%m-%d 2>/dev/null) || warn_date=""
      if [ -n "$warn_date" ] && { [ "$date_part" = "$warn_date" ] || [ "$date_part" \< "$warn_date" ]; }; then
        info "warning: ZDR allowlist entry for model '$provider/$id' expires on $date_part; verify the provider's privacy terms"
      fi
    fi
    return 0
  }
  if [ "$provider" = "opencode-go" ]; then
    entry=$(find_in_list "$id" "$(zdr_models)") && {
      date_part="${entry#*@}"
      if [ "$date_part" != "$entry" ]; then
        today=$(date +%Y-%m-%d)
        if [ "$date_part" \< "$today" ]; then
          die "repo '$2' ZDR allowlist entry for model '$id' expired on $date_part; zero-retention agreement has expired. Re-check the provider's privacy terms and update PI_PILOT_ZDR_MODELS"
        fi
        warn_date=$(date -d "+7 days" +%Y-%m-%d 2>/dev/null) || warn_date=$(date -v+7d +%Y-%m-%d 2>/dev/null) || warn_date=""
        if [ -n "$warn_date" ] && { [ "$date_part" = "$warn_date" ] || [ "$date_part" \< "$warn_date" ]; }; then
          info "warning: ZDR allowlist entry for model '$id' expires on $date_part; verify the provider's privacy terms"
        fi
      fi
      return 0
    }
  fi
  die "repo '$2' is a ZDR repository and requires a zero-data-retention model; '$3' is not in the ZDR allowlist (PI_PILOT_ZDR_MODELS, entries provider/model[@YYYY-MM-DD]) and is not local"
}


# ---------------------------------------------------------------- libraries loaded when needed

load_models_lib() {
  [ -n "${MODELS_LIB_LOADED:-}" ] && return 0
  local repo; repo=$(asset_dir) || die "cannot locate the pi-pilot clone (needed for lib/pi-pilot-models.sh)"
  [ -f "$repo/lib/pi-pilot-models.sh" ] || die "missing $repo/lib/pi-pilot-models.sh; reinstall or update pi-pilot"
  . "$repo/lib/pi-pilot-models.sh"; MODELS_LIB_LOADED=1
}

load_ratings_lib() {
  [ -n "${RATINGS_LIB_LOADED:-}" ] && return 0
  load_models_lib
  local repo; repo=$(asset_dir) || die "cannot locate the pi-pilot clone (needed for lib/pi-pilot-ratings.sh)"
  [ -f "$repo/lib/pi-pilot-ratings.sh" ] || die "missing $repo/lib/pi-pilot-ratings.sh; reinstall or update pi-pilot"
  . "$repo/lib/pi-pilot-ratings.sh"; RATINGS_LIB_LOADED=1
}

load_compare_lib() {
  [ -n "${COMPARE_LIB_LOADED:-}" ] && return 0
  load_ratings_lib
  local repo; repo=$(asset_dir) || die "cannot locate the pi-pilot clone (needed for lib/pi-pilot-compare.sh)"
  [ -f "$repo/lib/pi-pilot-compare.sh" ] || die "missing $repo/lib/pi-pilot-compare.sh; reinstall or update pi-pilot"
  . "$repo/lib/pi-pilot-compare.sh"; COMPARE_LIB_LOADED=1
}

load_handoff_lib() {
  [ -n "${HANDOFF_LIB_LOADED:-}" ] && return 0
  local repo; repo=$(asset_dir) || die "cannot locate the pi-pilot clone (needed for lib/pi-pilot-handoff.sh)"
  [ -f "$repo/lib/pi-pilot-handoff.sh" ] || die "missing $repo/lib/pi-pilot-handoff.sh; reinstall or update pi-pilot"
  . "$repo/lib/pi-pilot-handoff.sh"; HANDOFF_LIB_LOADED=1
}

load_qa_lib() {
  [ -n "${QA_LIB_LOADED:-}" ] && return 0
  load_handoff_lib
  local repo; repo=$(asset_dir) || die "cannot locate the pi-pilot clone (needed for lib/pi-pilot-qa.sh)"
  [ -f "$repo/lib/pi-pilot-qa.sh" ] || die "missing $repo/lib/pi-pilot-qa.sh; reinstall or update pi-pilot"
  . "$repo/lib/pi-pilot-qa.sh"; QA_LIB_LOADED=1
}

load_scope_lib() {
  [ -n "${SCOPE_LIB_LOADED:-}" ] && return 0
  local repo; repo=$(asset_dir) || die "cannot locate the pi-pilot clone (needed for lib/pi-pilot-scope.sh)"
  [ -f "$repo/lib/pi-pilot-scope.sh" ] || die "missing $repo/lib/pi-pilot-scope.sh; reinstall or update pi-pilot"
  . "$repo/lib/pi-pilot-scope.sh"; SCOPE_LIB_LOADED=1
}
