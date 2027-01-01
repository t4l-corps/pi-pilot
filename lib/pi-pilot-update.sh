# shellcheck shell=bash
# pi-pilot update library: version, update, pin, unpin, and the session hook.
# Uses pi-pilot-common.sh; loads the models library when it needs it.
# Sourced by bin/pi-pilot. bash 3.2-compatible.

# ---------------------------------------------------------------- version / self-update / hook

PI_PILOT_UPDATE_INTERVAL="${PI_PILOT_UPDATE_INTERVAL:-86400}"
PI_PILOT_FETCH_TIMEOUT="${PI_PILOT_FETCH_TIMEOUT:-15}"
STATE_DIR="$PI_PILOT_HOME/state"
NOTICE_INTERVAL=86400

# The worker contract: PI_PILOT_CONTRACT, the installed skill, or the copy that comes with pi-pilot.
contract_path() {
  local f="$PI_PILOT_CONTRACT" d
  if [ -z "$f" ]; then
    f="$HOME/.claude/skills/pi-pilot/worker-contract.md"
    if [ ! -f "$f" ] && d=$(asset_dir); then f="$d/skill/pi-pilot/worker-contract.md"; fi
  fi
  printf '%s\n' "$f"
}

read_version() { tr -d ' \n' < "$1/VERSION"; } # repo

cmd_version() {
  local repo v sha tag
  repo=$(pw_repo_dir) || die "cannot locate the pi-pilot clone (set PI_PILOT_REPO_DIR or re-run install.sh from it)"
  v=$(read_version "$repo")
  sha=$(git -C "$repo" rev-parse --short HEAD 2>/dev/null) || sha=""
  if [ -n "$sha" ]; then echo "pi-pilot $v ($sha)"; else echo "pi-pilot $v"; fi
  if [ -s "$STATE_DIR/update-status" ]; then
    # Stale when the clone was updated by hand: it already contains the release it names.
    tag=$(sed -n 's/^update available: \(v[^ ]*\) .*/\1/p' "$STATE_DIR/update-status")
    if [ -z "$tag" ] || ! git -C "$repo" merge-base --is-ancestor "refs/tags/$tag" HEAD 2>/dev/null; then
      cat "$STATE_DIR/update-status"
    fi
  fi
  return 0
}

latest_tag() { # repo; highest vX.Y.Z tag
  git -C "$1" tag -l 'v*' --sort=-v:refname | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | head -n 1
}

with_timeout() { # seconds cmd...; SIGALRM survives exec
  local s="$1"; shift
  perl -e 'alarm shift; exec @ARGV' "$s" "$@"
}

fetch_tags() { # repo
  GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh -o BatchMode=yes -o ConnectTimeout=5}" \
    with_timeout "$PI_PILOT_FETCH_TIMEOUT" git -C "$1" fetch --tags --quiet origin >/dev/null 2>&1
}

# A clone is pinned when HEAD is detached exactly at a release tag. There is no other state, so
# releases without `pin` respect it too. Echoes the tag; returns 1 when not pinned.
pinned_tag() { # repo
  local t
  if git -C "$1" symbolic-ref -q HEAD >/dev/null 2>&1; then return 1; fi
  t=$(git -C "$1" tag -l 'v*' --points-at HEAD --sort=-v:refname 2>/dev/null \
    | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | head -n 1)
  [ -n "$t" ] || return 1
  printf '%s\n' "$t"
}

tracked_changes() { # repo; true when tracked files have uncommitted changes
  [ -n "$(git -C "$1" status --porcelain --untracked-files=no)" ]
}

UPDATE_AUTO=0
# Reports why an update was not applied. Manual runs exit 65. Under --auto: exit status 0,
# a `dev` branch is skipped silently, and each reason is shown at most once per NOTICE_INTERVAL.
update_refuse() { # reason-key message
  local key="$1" msg="$2" last_key="" last_ts=0 now
  if [ "$UPDATE_AUTO" -eq 0 ]; then echo "$PROG: $msg" >&2; exit 65; fi
  [ "$key" != branch-dev ] || return 0
  now=$(date +%s)
  if [ -f "$STATE_DIR/update-notice" ]; then read -r last_key last_ts < "$STATE_DIR/update-notice"; fi
  case "$last_ts" in ''|*[!0-9]*) last_ts=0 ;; esac
  if [ "$last_key" = "$key" ] && [ $((now - last_ts)) -lt "$NOTICE_INTERVAL" ]; then return 0; fi
  printf '%s %s\n' "$key" "$now" > "$STATE_DIR/update-notice" 2>/dev/null
  echo "pi-pilot: $msg"
}

pending_update() { # tag reason; recorded for `pi-pilot version`
  echo "update available: $1 (not applied: $2)" > "$STATE_DIR/update-status" 2>/dev/null
}

daily_notice() { # key message [interval_seconds]
  local f="$STATE_DIR/notice-$1" now last=0 interval="${3:-$NOTICE_INTERVAL}"
  now=$(date +%s)
  if [ -f "$f" ]; then read -r last < "$f"; fi
  case "$last" in ''|*[!0-9]*) last=0 ;; esac
  [ $((now - last)) -ge "$interval" ] || return 0
  mkdir -p "$STATE_DIR" 2>/dev/null && echo "$now" > "$f" 2>/dev/null
  echo "pi-pilot: $2"
}

_go_resets_human() { # ISO timestamp -> "YYYY-MM-DD HH:MM UTC"
  local out
  out=$(printf '%s' "$1" | sed -n 's/^\([0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}\)T\([0-9]\{2\}:[0-9]\{2\}\):[0-9]\{2\}\(\.[0-9]*\)*Z$/\1 \2 UTC/p')
  printf '%s' "${out:-$1}"
}

_model_notices() {
  load_models_lib 2>/dev/null || return 0
  local PI_PILOT_CATALOG_NO_REBUILD=1
  local n="" notices="" rule prov spec bs spent amount pct reset start reason win winpct winreset
  while read -r rule prov spec; do
    [ "$rule" = budget ] || continue
    [ "$spec" = none ] && continue
    if [ "$spec" = go-usage ]; then
      while read -r win winpct winreset; do
        case "$winpct" in ''|*[!0-9]*) continue ;; esac
        [ "$winpct" -ge 80 ] || continue
        n=$(daily_notice "budget-$prov-$win-$(printf '%s' "$winreset" | tr ':' '-')" "$prov $win window at $winpct% (resets $(_go_resets_human "$winreset"))")
        [ -n "$n" ] && notices="${notices:+$notices
}$n"
      done < <(go_usage_windows 2>/dev/null)
      continue
    fi
    bs=$(budget_status "$prov" 2>/dev/null)
    [ "$bs" = none ] && continue
    read -r spent amount pct reset start < <(echo "$bs")
    [ "$pct" -ge 80 ] || continue
    n=$(daily_notice "budget-$prov" "$prov at $pct% of its $amount USD budget (resets $reset)")
    [ -n "$n" ] && notices="${notices:+$notices
}$n"
  done < <(_policy_rules)
  if [ -f "$STATE_DIR/providers.json" ]; then
    for prov in $(jq -r 'keys[]' "$STATE_DIR/providers.json" 2>/dev/null); do
      if provider_exhausted "$prov" >/dev/null 2>&1; then
        reason=$(provider_exhausted "$prov" 2>/dev/null)
        n=$(daily_notice "exhausted-$prov" "$prov is exhausted ($reason); new teammates fail over automatically")
        [ -n "$n" ] && notices="${notices:+$notices
}$n"
      fi
    done
  fi
  local runs_since
  runs_since=$(date -d "30 days ago" +%Y-%m-%d 2>/dev/null || date -v-30d +%Y-%m-%d 2>/dev/null)
  for prov in $(catalog_rows 2>/dev/null | awk -F'\t' '$3=="ready" && $4!="yes" {print $1}' | sort -u); do
    _policy_budget_spec "$prov" >/dev/null 2>&1 && continue
    if provider_spend "$prov" "$runs_since" 2>/dev/null | awk '{exit ($1+0 > 0 || $2+0 > 0) ? 0 : 1}'; then
      n=$(daily_notice "nobudget-$prov" "$prov has no budget; ask Claude to configure its limits (pi-pilot models set budget …)" $((NOTICE_INTERVAL * 7)))
      [ -n "$n" ] && notices="${notices:+$notices
}$n"
    fi
  done
  printf '%s' "$notices"
}

# Runs after the clone's files changed. Returns 1 when the post-update step failed.
finish_update() { # repo old-version new-ref
  local repo="$1" old="$2" ref="$3"
  if [ "$(install_env_get MODE)" = copy ] && ! "$repo/install.sh" --copy --skip-auth --skip-path >/dev/null 2>&1; then
    update_refuse reinstall "updated $repo to $ref but '$repo/install.sh --copy' failed; re-run it"
  fi
  if [ -x "$repo/scripts/post-update" ]; then
    PI_PILOT_FROM_VERSION="$old" PI_PILOT_REPO_DIR="$repo" \
      "$repo/scripts/post-update" >/dev/null 2>&1 || return 1
  fi
  return 0
}

post_update_failed() { # repo old-version
  echo "pi-pilot: post-update step failed; run 'PI_PILOT_FROM_VERSION=$2 $1/scripts/post-update' by hand"
}

require_clone() { # sets CLONE to the pi-pilot clone or exits 65
  CLONE=$(pw_repo_dir) || die "cannot locate the pi-pilot clone; re-run install.sh from it"
  git -C "$CLONE" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
    || die "$CLONE is not a git clone; reinstall from a clone to change versions"
  mkdir -p "$STATE_DIR" || die "cannot create $STATE_DIR"
}

cmd_pin() { # [X.Y.Z|vX.Y.Z]
  local repo version tag old branch current
  UPDATE_AUTO=0
  [ $# -le 1 ] || usage_die "pin takes at most one version"
  case "${1:-}" in -h|--help) usage; exit 0 ;; esac
  version="${1-}"; version="${version#v}"
  if [ $# -eq 1 ] && ! printf '%s\n' "$version" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$'; then
    usage_die "invalid version: $1 (expected X.Y.Z)"
  fi
  require_clone; repo="$CLONE"
  [ -n "$version" ] || version=$(read_version "$repo")
  tag="v$version"
  current=$(pinned_tag "$repo") || current=""
  if [ "$current" = "$tag" ]; then echo "pi-pilot: already pinned to $tag"; return 0; fi
  branch=$(git -C "$repo" symbolic-ref --short -q HEAD) || branch=""
  if [ -z "$current" ] && [ "$branch" != main ]; then
    die "not pinned: $repo is on ${branch:-a detached HEAD}; run 'git -C $repo switch main' first"
  fi
  if tracked_changes "$repo"; then die "not pinned: $repo has local changes; commit or stash them first"; fi
  if ! git -C "$repo" rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
    fetch_tags "$repo" || die "cannot reach origin of $repo; check 'git -C $repo fetch'"
    git -C "$repo" rev-parse -q --verify "refs/tags/$tag" >/dev/null || die "no release $tag"
  fi
  git -C "$repo" cat-file -e "$tag:bin/pi-pilot" 2>/dev/null || die "$tag has no pi-pilot launcher; pin a later release"
  old=$(read_version "$repo")
  git -C "$repo" checkout --quiet --detach "$tag" 2>/dev/null || die "could not check out $tag in $repo"
  rm -f "$STATE_DIR/update-status" "$STATE_DIR/update-notice"
  echo "pi-pilot: pinned to $tag"
  if ! grep -q '^cmd_unpin()' "$repo/bin/pi-pilot"; then
    echo "pi-pilot: $tag has no 'unpin' command; to go back run 'git -C $repo switch main'"
  fi
  if ! finish_update "$repo" "$old" "$tag"; then post_update_failed "$repo" "$old"; exit 65; fi
}

cmd_unpin() {
  local repo pinned old latest problem="" post_ok=1
  UPDATE_AUTO=0
  case "${1:-}" in -h|--help) usage; exit 0 ;; esac
  [ $# -eq 0 ] || usage_die "unpin takes no arguments"
  require_clone; repo="$CLONE"
  pinned=$(pinned_tag "$repo") || { echo "pi-pilot: not pinned"; return 0; }
  if tracked_changes "$repo"; then die "not unpinned: $repo has local changes; commit or stash them first"; fi
  old=$(read_version "$repo")
  git -C "$repo" switch --quiet main 2>/dev/null || die "could not switch $repo to main"
  if fetch_tags "$repo"; then
    latest=$(latest_tag "$repo")
    if [ -n "$latest" ] && ! git -C "$repo" merge-base --is-ancestor "$latest" HEAD 2>/dev/null \
      && ! git -C "$repo" merge --ff-only --quiet "$latest" >/dev/null 2>&1; then
      problem="main in $repo cannot fast-forward to $latest; reconcile manually"
    fi
  else
    problem="cannot reach origin of $repo, so newer releases were not applied; run '$PROG update' later"
  fi
  finish_update "$repo" "$old" main || post_ok=0
  rm -f "$STATE_DIR/update-status" "$STATE_DIR/update-notice"
  echo "pi-pilot: unpinned from $pinned; now on $(read_version "$repo")"
  if [ "$post_ok" -eq 0 ]; then post_update_failed "$repo" "$old"; exit 65; fi
  [ -z "$problem" ] || die "$problem"
}

cmd_self_update() {
  local check=0 repo tag old new branch post_ok pinned
  UPDATE_AUTO=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --auto) UPDATE_AUTO=1 ;;
      --check) check=1 ;;
      -h|--help) usage; exit 0 ;;
      *) usage_die "unknown argument: $1" ;;
    esac
    shift
  done
  if [ "$UPDATE_AUTO" -eq 1 ]; then
    [ "${PI_PILOT_AUTO_UPDATE:-1}" != 0 ] || return 0
    if repo=$(pw_repo_dir) && pinned_tag "$repo" >/dev/null; then return 0; fi
    mkdir -p "$STATE_DIR" 2>/dev/null || return 0
    if [ "$PI_PILOT_UPDATE_INTERVAL" -gt 0 ] && [ -f "$STATE_DIR/update-check" ] \
      && [ "$(file_age "$STATE_DIR/update-check")" -lt "$PI_PILOT_UPDATE_INTERVAL" ]; then
      return 0
    fi
    touch "$STATE_DIR/update-check" 2>/dev/null
  else
    mkdir -p "$STATE_DIR" || die "cannot create $STATE_DIR"
  fi

  repo=$(pw_repo_dir) || { update_refuse no-clone "cannot locate the pi-pilot clone; re-run install.sh from it"; return 0; }
  git -C "$repo" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
    || { update_refuse no-git "$repo is not a git clone; reinstall from a clone to receive updates"; return 0; }
  if ! fetch_tags "$repo"; then
    update_refuse fetch "cannot reach origin of $repo; check 'git -C $repo fetch' (SSH key, credentials, network)"
    return 0
  fi

  tag=$(latest_tag "$repo")
  if [ -z "$tag" ] || git -C "$repo" merge-base --is-ancestor "$tag" HEAD 2>/dev/null; then
    rm -f "$STATE_DIR/update-status"
    [ "$UPDATE_AUTO" -eq 1 ] || echo "pi-pilot is up to date ($(read_version "$repo"))"
    return 0
  fi
  pinned=$(pinned_tag "$repo") || pinned=""
  if [ "$check" -eq 1 ]; then
    if [ -n "$pinned" ]; then echo "update available: $tag (pinned to $pinned; run '$PROG unpin')"; else echo "update available: $tag (run '$PROG update')"; fi
    return 0
  fi
  if [ -n "$pinned" ]; then update_refuse pinned "pinned to $pinned; run '$PROG unpin' to update to $tag"; return 0; fi

  branch=$(git -C "$repo" symbolic-ref --short -q HEAD) || branch=""
  if [ "$branch" != main ]; then
    pending_update "$tag" "clone is on ${branch:-a detached HEAD}"
    update_refuse "branch-${branch:-detached}" "update $tag not applied: $repo is on ${branch:-a detached HEAD}; run 'git -C $repo switch main' to receive updates"
    return 0
  fi
  if tracked_changes "$repo"; then
    pending_update "$tag" "local changes in $repo"
    update_refuse dirty "update $tag not applied: $repo has local changes; commit or stash them, then run '$PROG update'"
    return 0
  fi
  if ! git -C "$repo" merge-base --is-ancestor HEAD "$tag"; then
    pending_update "$tag" "main diverged"
    update_refuse diverged "update $tag not applied: main in $repo has commits not in $tag; reconcile manually"
    return 0
  fi

  old=$(read_version "$repo")
  if ! git -C "$repo" merge --ff-only --quiet "$tag" >/dev/null 2>&1; then
    pending_update "$tag" "fast-forward failed"
    update_refuse merge "fast-forward of $repo to $tag failed; run 'git -C $repo merge --ff-only $tag'"
    return 0
  fi
  post_ok=1
  finish_update "$repo" "$old" "$tag" || post_ok=0
  new=$(read_version "$repo")
  rm -f "$STATE_DIR/update-status" "$STATE_DIR/update-notice"
  echo "pi-pilot: updated $old → $new"
  if [ "$post_ok" -eq 0 ]; then
    post_update_failed "$repo" "$old"
    [ "$UPDATE_AUTO" -eq 1 ] || exit 65
  fi
}

DELEGATE_REMINDER='is installed. Default: delegate broad reading, research, inventories, and file edits in this repository to Pi workers. Load the `pi-pilot` skill before exploring or editing.'

local_notes() {
  local notes_file="$PI_PILOT_HOME/notes.md" content size
  [ -f "$notes_file" ] || return 0
  content=$(head -c 4000 "$notes_file" 2>/dev/null) || content=""
  [ -n "$content" ] || return 0
  size=$(wc -c < "$notes_file" 2>/dev/null) || size=0
  if [ "$size" -gt 4000 ]; then
    printf 'pi-pilot local notes (%s):\n%s\n(truncated: %s is longer than 4000 bytes)' "$notes_file" "$content" "$notes_file"
  else
    printf 'pi-pilot local notes (%s):\n%s' "$notes_file" "$content"
  fi
}

cmd_hook() {
  local event="${1:-}" input="" cwd="" outcome="" ctx="" repo v=""
  [ "$event" = session-start ] || { echo "$PROG: unknown hook: ${event:-<none>}" >&2; return 0; }
  if [ ! -t 0 ]; then input=$(cat 2>/dev/null) || input=""; fi
  cwd=$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null) || cwd=""
  [ -n "$cwd" ] && [ -d "$cwd" ] || cwd="$PWD"
  outcome=$("$0" self-update --auto 2>/dev/null) || outcome=""
  local notices
  notices=$(_model_notices 2>/dev/null)
  if [ -n "$notices" ]; then
    outcome="${outcome:+$outcome
}$notices"
  fi
  if git -C "$cwd" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    if repo=$(pw_repo_dir); then v="v$(read_version "$repo") "; fi
    ctx="pi-pilot ${v}$DELEGATE_REMINDER"
  fi
  if [ -n "$outcome" ]; then
    if [ -n "$ctx" ]; then ctx="$ctx
$outcome"; else ctx="$outcome"; fi
  fi
  local notes
  notes=$(local_notes)
  if [ -n "$notes" ]; then
    ctx="${ctx:+$ctx
}$notes"
  fi
  [ -n "$ctx" ] || return 0
  jq -n --arg c "$ctx" '{hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: $c}}' 2>/dev/null
  return 0
}
