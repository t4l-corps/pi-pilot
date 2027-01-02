# shellcheck shell=bash
# pi-pilot QA library: another teammate checks the work of a worker against its task.
# Uses pi-pilot-common.sh and pi-pilot-handoff.sh, and runs `pi-pilot spawn` and `clean`.
# Sourced by bin/pi-pilot. bash 3.2-compatible.
#
# teams/<repo>/<worker>/qa.json: {status, error, worker, snapshot, base, model, task, summary,
# created, handoff}. status: PASS, FAIL or UNKNOWN. It is only valid for the commit in snapshot.
# handoff is the block of the QA teammate (see pi-pilot-handoff.sh).

# Commits everything in the worktree on agent/<worker> and prints the commit; HEAD without changes.
# It never leaves this machine, so the hooks and the signature of the repository do not apply: they
# could reject the name of the branch or change the work.
qa_snapshot() { # worktree branch worker
  local wt="$1" branch="$2" head tree new
  [ "$(git -C "$wt" symbolic-ref --quiet HEAD)" = "refs/heads/$branch" ] || die "$wt is not on $branch"
  head=$(git -C "$wt" rev-parse HEAD) || die "cannot read HEAD of $wt"
  git -C "$wt" add -A || die "git add failed in $wt"
  tree=$(git -C "$wt" write-tree) || die "git write-tree failed in $wt"
  if [ "$tree" = "$(git -C "$wt" rev-parse 'HEAD^{tree}')" ]; then echo "$head"; return 0; fi
  new=$(GIT_AUTHOR_NAME=pi-pilot GIT_AUTHOR_EMAIL=pi-pilot@localhost \
    GIT_COMMITTER_NAME=pi-pilot GIT_COMMITTER_EMAIL=pi-pilot@localhost \
    git -C "$wt" commit-tree "$tree" -p "$head" -m "chore: snapshot of $3 for QA") || die "git commit-tree failed in $wt"
  git -C "$wt" update-ref -m "pi-pilot qa: snapshot" "refs/heads/$branch" "$new" "$head" || die "cannot move $branch"
  echo "$new"
}

_qa_section() { # file title: the text of a section
  awk -v title="$2" '
    /^ *(```|~~~)/ { fence = !fence }
    !fence && /^## / { inside = index(tolower($0), "## " tolower(title)) == 1; next }
    inside' "$1"
}

# The commands of "Required commands", one per line, without comments.
_qa_commands() { # task
  _qa_section "$1" "Required commands" | awk '/^ *(```|~~~)/ { f = !f; next } f' \
    | sed -e 's/[[:space:]]#.*$//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' | grep -Ev '^(#|$)'
}

QA_DIFF_MAX=60000 # bytes of diff inside the task; a longer one is read with git

_qa_task() { # task worktree base snapshot worker
  local task="$1" wt="$2" base="$3" snap="$4" title found=0 diff
  echo "# QA: $5"
  echo
  echo "Check this work against its task. Your working tree is the finished work, commit ${snap:0:12}."
  for title in "Objective" "Acceptance criteria" "Contracts" "Allowed files" "Forbidden files" "Required commands" "Available tooling" "Constraints"; do
    [ -n "$(_qa_section "$task" "$title")" ] || continue
    found=1; echo; echo "## $title"; _qa_section "$task" "$title"
  done
  # A message instead of a task file.
  if [ "$found" -eq 0 ]; then echo; echo "## Objective"; echo; cat "$task"; fi
  echo; echo "## Diff"; echo
  echo "From \`git diff $base $snap\`."; echo
  diff=$(git -C "$wt" diff --stat "$base" "$snap" --)
  if [ -z "$diff" ]; then echo "The work does not change any file."; return 0; fi
  if [ "$(git -C "$wt" diff "$base" "$snap" -- | wc -c)" -le "$QA_DIFF_MAX" ]; then diff=$(git -C "$wt" diff "$base" "$snap" --)
  else echo "It is too long for this file; read it by parts with \`git diff $base $snap -- <path>\`."; echo; fi
  echo '~~~~~~~~diff'; printf '%s\n' "$diff"; echo '~~~~~~~~'
}

# The newest task of a worker that says what is wanted, else its first message.
_qa_task_file() { # teammate.json worker
  local ts first=""
  for ts in $(jq -r '.turn_ts | reverse[]' "$1"); do
    first="$TASK_DIR/$2-$ts.md"
    if [ -n "$(_qa_section "$first" "Objective" 2>/dev/null)$(_qa_section "$first" "Acceptance criteria" 2>/dev/null)" ]; then break; fi
  done
  [ -f "$first" ] || die "the task of '$2' is missing: $first"
  echo "$first"
}

# A PASS that the events of the turn do not support: prints why, or nothing.
_qa_doubt() { # events.jsonl task
  local ran cmd why
  ran=$(handoff_ran "$1")
  while IFS= read -r cmd; do
    why=$(printf '%s\n' "$ran" | jq -r --arg c "$cmd" '
      ([.[] | select((.command | gsub("^\\s+|\\s+$"; "")) == $c)] | last) as $alone
      | if $alone != null then (if $alone.exit != 0 then "QA says PASS, but `\($c)` ended with exit \($alone.exit)" else empty end)
        elif any(.[]; .command | contains($c)) then empty
        else "QA says PASS, but never ran `\($c)`" end')
    if [ -n "$why" ]; then printf '%s\n' "$why"; return 0; fi
  done < <(_qa_commands "$2")
}

cmd_qa() {
  local worker="" repo_opt="" file
  local -a options=()
  [ $# -gt 0 ] && case "$1" in -*) ;; *) worker="$1"; shift ;; esac
  while [ $# -gt 0 ]; do
    case "$1" in
      --model|--thinking|--limits) need_val "$@"; options+=("$1" "$2"); shift ;;
      --repo) need_val "$@"; repo_opt="$2"; shift ;;
      -h|--help) usage; exit 0 ;;
      *) usage_die "unknown argument: $1" ;;
    esac
    shift
  done
  [ -n "$worker" ] || usage_die "missing <worker>"
  valid_name "$worker" || die "invalid worker name: $worker"
  require_cmd git; require_cmd jq
  resolve_repo_name "$repo_opt"
  set_paths "$REPO_NAME" "$worker"
  local dir tj state code
  dir=$(team_dir "$REPO_NAME" "$worker"); tj="$dir/teammate.json"
  [ -f "$tj" ] || die "no teammate '$worker' in $REPO_NAME"
  [ -d "$WT_DIR" ] || die "worktree missing: $WT_DIR"
  [ "$(jq -r .access "$tj")" = write ] || die "'$worker' has a read role: there is no work to check"
  state=$(worker_state)
  case "$state" in running|starting) die "'$worker' is $state; wait for it first" ;; esac
  # The snapshot would accept these files, and only the orchestrator can do that.
  while IFS= read -r file; do
    [ -z "$(git --no-optional-locks -C "$WT_DIR" status --porcelain -- ":(literal)$file" 2>/dev/null)" ] \
      || die "'$worker' changed $file, which is outside its task: undo it, commit it, or allow it with '$PROG send $worker --file'"
  done < <(sed -n -E 's/^(outside|forbidden)	([^	]*).*/\2/p' "$dir/scope" 2>/dev/null)
  code=$(cat "$STATE_PREFIX.exit" 2>/dev/null)
  [ "${code:-1}" = 0 ] || info "warning: the last turn of '$worker' ended with exit ${code:-unknown}"

  # Another QA of the same work replaces the last one.
  local qa="qa-$worker" self
  self=$(self_path)
  cd "$REPO_ROOT" || die "cannot enter $REPO_ROOT"
  if [ -d "$PI_PILOT_HOME/worktrees/$REPO_NAME/$qa" ]; then
    (set_paths "$REPO_NAME" "$qa"; case "$(worker_state)" in running|starting) exit 1 ;; esac) || die "'$qa' is still running"
    /bin/bash "$self" clean "$qa" --force 2>/dev/null || die "cannot clean the last QA; run '$PROG clean $qa --force'"
  fi
  rm -f "$dir/qa.json"

  local task snapshot base draft
  task=$(_qa_task_file "$tj" "$worker") || exit
  snapshot=$(qa_snapshot "$WT_DIR" "$BRANCH" "$worker") || exit
  base=$(jq -r '.base | sub("^.*@"; "")' "$tj")
  draft="$dir/qa-task.md"
  _qa_task "$task" "$WT_DIR" "$base" "$snapshot" "$worker" > "$draft" || die "cannot write $draft"

  /bin/bash "$self" spawn "$qa" --role qa --base "$snapshot" --task "$draft" ${options[@]+"${options[@]}"} >/dev/null
  code=$?
  local qa_tj ts prefix data status error
  qa_tj="$(team_dir "$REPO_NAME" "$qa")/teammate.json"
  [ -f "$qa_tj" ] || exit "$code" # it did not start, and spawn said why
  ts=$(jq -r '.turn_ts | last' "$qa_tj"); prefix="$LOG_DIR/$qa-$ts"
  data=$(cat "$prefix.handoff.json" 2>/dev/null); [ -n "$data" ] || data=$(handoff_read "$prefix.jsonl")
  status=$(printf '%s\n' "$data" | jq -r .status); error=$(printf '%s\n' "$data" | jq -r '.error // ""')
  if [ "$code" -ne 0 ]; then
    status=UNKNOWN
    error="the QA run ended with exit $code${error:+; $error}"
    if [ -n "$(git --no-optional-locks -C "$PI_PILOT_HOME/worktrees/$REPO_NAME/$qa" status --porcelain 2>/dev/null)" ]; then error="$error; files changed during QA"; fi
  elif [ "$status" = BLOCKED ]; then
    status=UNKNOWN; error="QA could not check the work"
  elif [ "$status" = PASS ]; then
    error=$(_qa_doubt "$prefix.jsonl" "$task")
    [ -z "$error" ] || status=UNKNOWN
  fi
  data=$(printf '%s\n' "$data" | jq --arg status "$status" --arg error "$error" --arg worker "$worker" --arg snapshot "$snapshot" \
    --arg base "$base" --arg model "$(jq -r .model "$qa_tj")" --arg task "$task" --arg summary "$prefix.summary.md" \
    --arg created "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '
    {$status, error: (if $error == "" then null else $error end), $worker, $snapshot, $base, $model, $task, $summary, $created, handoff: .}') \
    || die "cannot read the result of QA: $prefix.summary.md"
  # shellcheck disable=SC2015 # both failures end here
  printf '%s\n' "$data" > "$dir/qa.json.tmp" && mv "$dir/qa.json.tmp" "$dir/qa.json" || die "cannot write $dir/qa.json"
  /bin/bash "$self" clean "$qa" --force 2>/dev/null || info "warning: cannot clean '$qa'"

  printf '%s\n' "$data" | jq '.handoff + {status, error}' | handoff_print "$worker  QA of ${snapshot:0:12}" "$prefix.summary.md"
  case "$status" in PASS) exit 0 ;; FAIL) exit 1 ;; *) exit 3 ;; esac
}
