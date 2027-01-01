#!/bin/bash
# shellcheck disable=SC2086 # $T is a list of options
. "$(dirname "$0")/helper.sh"

echo "== prune"
setup_prune() {
  local h="$PI_PILOT_HOME"
  mkdir -p "$h/logs/pruneapp" "$h/tasks/pruneapp" "$h/drafts/pruneapp" \
           "$h/worktrees/pruneapp/worker-with-wt" "$h/logs/other"
  echo "root" > "$h/logs/pruneapp/.repo-root"
  echo "old log" > "$h/logs/pruneapp/old.log"
  echo "recent log" > "$h/logs/pruneapp/recent.log"
  echo "old jsonl" > "$h/logs/pruneapp/worker-with-wt-20260101-000000.jsonl"
  echo "latest" > "$h/logs/pruneapp/worker-with-wt.latest"
  echo "other" > "$h/logs/pruneapp/worker-with-wt-other.jsonl"
  echo "old task" > "$h/tasks/pruneapp/old-20260101-000000.md"
  echo "recent task" > "$h/tasks/pruneapp/recent-20261024-000000.md"
  echo "old draft" > "$h/drafts/pruneapp/old.md"
  echo "recent draft" > "$h/drafts/pruneapp/recent.md"
  echo "other old log" > "$h/logs/other/other.log"
  touch -t 202501010000 "$h/logs/pruneapp/old.log" \
    "$h/logs/pruneapp/worker-with-wt-20260101-000000.jsonl" \
    "$h/logs/pruneapp/worker-with-wt-other.jsonl" \
    "$h/tasks/pruneapp/old-20260101-000000.md" \
    "$h/drafts/pruneapp/old.md" \
    "$h/logs/other/other.log"
}
setup_prune
out=$("$PW" prune --repo pruneapp --older-than 30 --dry-run 2>&1)
check "prune dry-run keeps old.log" yes "$(truthy test -f "$PI_PILOT_HOME/logs/pruneapp/old.log")"
check "prune dry-run lists old.log" yes "$(truthy grep -q 'old.log' <<< "$out")"
check "prune dry-run lists would be reclaimed" yes "$(truthy grep -q 'would be reclaimed' <<< "$out")"
out=$("$PW" prune --repo pruneapp --older-than 30 2>&1)
check "prune removes old.log" no "$(truthy test -f "$PI_PILOT_HOME/logs/pruneapp/old.log")"
check "prune keeps recent.log" yes "$(truthy test -f "$PI_PILOT_HOME/logs/pruneapp/recent.log")"
check "prune keeps .repo-root" yes "$(truthy test -f "$PI_PILOT_HOME/logs/pruneapp/.repo-root")"
check "prune keeps worker jsonl" yes "$(truthy test -f "$PI_PILOT_HOME/logs/pruneapp/worker-with-wt-20260101-000000.jsonl")"
check "prune keeps worker .latest" yes "$(truthy test -f "$PI_PILOT_HOME/logs/pruneapp/worker-with-wt.latest")"
check "prune removes worker-other.jsonl" no "$(truthy test -f "$PI_PILOT_HOME/logs/pruneapp/worker-with-wt-other.jsonl")"
check "prune removes old task" no "$(truthy test -f "$PI_PILOT_HOME/tasks/pruneapp/old-20260101-000000.md")"
check "prune keeps recent task" yes "$(truthy test -f "$PI_PILOT_HOME/tasks/pruneapp/recent-20261024-000000.md")"
check "prune removes old draft" no "$(truthy test -f "$PI_PILOT_HOME/drafts/pruneapp/old.md")"
check "prune keeps recent draft" yes "$(truthy test -f "$PI_PILOT_HOME/drafts/pruneapp/recent.md")"
check "prune reports reclaimed" yes "$(truthy grep -q 'reclaimed' <<< "$out")"
check "prune --repo scoping" yes "$(truthy test -f "$PI_PILOT_HOME/logs/other/other.log")"
"$PW" prune --older-than bad >/dev/null 2>&1; check "prune invalid older-than" 64 "$?"

echo "== prune with no worktrees directory"
rm -rf "$PI_PILOT_HOME/worktrees"
mkdir -p "$PI_PILOT_HOME/logs/nowt" "$PI_PILOT_HOME/tasks/nowt" "$PI_PILOT_HOME/drafts/nowt"
echo "root" > "$PI_PILOT_HOME/logs/nowt/.repo-root"
echo "old orphan log" > "$PI_PILOT_HOME/logs/nowt/orphan.log"
echo "old orphan task" > "$PI_PILOT_HOME/tasks/nowt/orphan-20260101-000000.md"
echo "old orphan draft" > "$PI_PILOT_HOME/drafts/nowt/orphan.md"
touch -t 202501010000 "$PI_PILOT_HOME/logs/nowt/orphan.log" \
  "$PI_PILOT_HOME/tasks/nowt/orphan-20260101-000000.md" \
  "$PI_PILOT_HOME/drafts/nowt/orphan.md"
"$PW" prune --repo nowt --older-than 30 >/dev/null 2>&1; check "prune no worktrees exit" 0 "$?"
check "prune no worktrees removes orphan log" no "$(truthy test -f "$PI_PILOT_HOME/logs/nowt/orphan.log")"
check "prune no worktrees removes orphan task" no "$(truthy test -f "$PI_PILOT_HOME/tasks/nowt/orphan-20260101-000000.md")"
check "prune no worktrees removes orphan draft" no "$(truthy test -f "$PI_PILOT_HOME/drafts/nowt/orphan.md")"

echo "== usage"
usage_home=$(mktemp -d)
export PI_PILOT_HOME="$usage_home"
mkdir -p "$PI_PILOT_HOME/logs/usageapp" "$PI_PILOT_HOME/logs/usageother"
cat > "$PI_PILOT_HOME/logs/usageapp/w1-20260901-120000.summary.md" <<'EOF'
# Pi worker: w1
- Repo: usageapp
- Model: opencode-go/glm-5.3-flash
- Exit code: 0
- Tokens: in 10, out 5
- Cost (USD): 0.0001
EOF
cat > "$PI_PILOT_HOME/logs/usageapp/w2-20261015-120000.summary.md" <<'EOF'
# Pi worker: w2
- Model: opencode-go/kimi-k2.7-code
- Exit code: 3
- Tokens: in 20, out 10
- Cost (USD): 0.0002
EOF
cat > "$PI_PILOT_HOME/logs/usageother/w3-20261020-120000.summary.md" <<'EOF'
# Pi worker: w3
- Model: opencode-go/glm-5.3-flash
- Exit code: 7
- Tokens: in 30, out 15
- Cost (USD): 0.0003
EOF
out=$("$PW" usage 2>&1)
check "usage total runs" 3 "$(echo "$out" | awk '$1=="total" {print $2}')"
check "usage total in" 60 "$(echo "$out" | awk '$1=="total" {print $3}')"
check "usage total out" 30 "$(echo "$out" | awk '$1=="total" {print $4}')"
check "usage total cost" 0.0006 "$(echo "$out" | awk '$1=="total" {print $5}')"
check "usage repo usageapp runs" 2 "$(echo "$out" | awk '$1=="usageapp" {print $2}')"
check "usage model glm-5.3-flash runs" 2 "$(echo "$out" | awk '$1=="opencode-go/glm-5.3-flash" {print $2}')"
check "usage month 2026-10 runs" 2 "$(echo "$out" | awk '$1=="2026-10" {print $2}')"
check "usage failures exit 3" 1 "$(echo "$out" | awk '/^exit 3:/ {print $3}')"
check "usage failures exit 7" 1 "$(echo "$out" | awk '/^exit 7:/ {print $3}')"
out=$("$PW" usage --since 2026-10-01 2>&1)
check "usage since total runs" 2 "$(echo "$out" | awk '$1=="total" {print $2}')"
check "usage since total in" 50 "$(echo "$out" | awk '$1=="total" {print $3}')"
check "usage since no 2026-09" '' "$(echo "$out" | awk '$1=="2026-09" {print $2}')"
out=$("$PW" usage --repo usageapp 2>&1)
check "usage repo filter total runs" 2 "$(echo "$out" | awk '$1=="total" {print $2}')"
check "usage repo filter no usageother" '' "$(echo "$out" | awk '$1=="usageother" {print $2}')"
check "usage repo filter failures exit 3" 1 "$(echo "$out" | awk '/^exit 3:/ {print $3}')"
check "usage repo filter no exit 7" '' "$(echo "$out" | awk '/^exit 7:/ {print $3}')"

echo "== usage --json and --sort"
# A run without a model or tokens, and a model that is first by name but not by runs or cost.
printf '# w\n- Exit code: 12\n' > "$PI_PILOT_HOME/logs/usageother/w4-20261021-120000.summary.md"
printf 'budget\tgithub-copilot\t10/month\nbudget\topencode-go\tgo-usage\n' > "$PI_PILOT_HOME/models.conf"
export PI_PILOT_CATALOG_NO_REBUILD=1
uj() { "$PW" usage --json "$@" 2>/dev/null | jq -c "$q"; }
q='.total | [.runs, .input_tokens, .output_tokens, .cost_usd * 10000 | round]'; check "usage json total" '[4,60,30,6]' "$(uj)"
q='[.repos[] | [.name, .runs]]'; check "usage json repos" '[["usageapp",2],["usageother",2]]' "$(uj)"
q='[.models[].name]'
check "usage json unknown model is null" '[null,"opencode-go/glm-5.3-flash","opencode-go/kimi-k2.7-code"]' "$(uj)"
check "usage json sort runs, ties by name" '["opencode-go/glm-5.3-flash",null,"opencode-go/kimi-k2.7-code"]' "$(uj --sort runs)"
check "usage json sort cost" '["opencode-go/glm-5.3-flash","opencode-go/kimi-k2.7-code",null]' "$(uj --sort cost)"
q='[.months[].name]'; check "usage json months stay in order" '["2026-09","2026-10"]' "$(uj --sort runs)"
q='[.failures[] | [.exit_code, .runs]]'; check "usage json failures" '[[3,1],[7,1],[12,1]]' "$(uj)"
q='[.budgets[] | [.provider, .kind, .percent, .amount_usd]]'
check "usage json budgets" '[["github-copilot","usd",0,10],["opencode-go","go-usage",null,null]]' "$(uj)"
q='[.filters.repo, .filters.since, .total.runs]'; check "usage json filters" '["usageapp","2026-10-01",1]' "$(uj --repo usageapp --since 2026-10-01)"
check "usage text sort runs" opencode-go/glm-5.3-flash "$("$PW" usage --sort runs | awk '/^model /{getline; print $1}')"
"$PW" usage --sort size >/dev/null 2>&1; check "usage bad sort" 64 "$?"
unset PI_PILOT_CATALOG_NO_REBUILD
tmp=$(mktemp -d)
check "usage json without runs" '[0,[]]' "$(PI_PILOT_HOME="$tmp" "$PW" usage --json 2>&1 | jq -c '[.total.runs, .repos]')"
mkdir "$tmp/logs"; check "usage json with an empty logs folder" '[0,[]]' "$(PI_PILOT_HOME="$tmp" "$PW" usage --json 2>&1 | jq -c '[.total.runs, .repos]')"
PI_PILOT_HOME="$tmp" "$PW" usage >/dev/null 2>&1; check "usage empty exit" 0 "$?"
out=$(PI_PILOT_HOME="$tmp" "$PW" usage 2>&1)
check "usage empty says no runs" yes "$(truthy grep -q '^no runs$' <<< "$out")"
rm -rf "$tmp" "$usage_home"
export PI_PILOT_HOME="$WORK/home"

echo "== usage --provider"
out=$("$PW" usage --provider opencode-go 2>&1); code=$?
check "usage --provider opencode-go exit 0" 0 "$code"

finish
