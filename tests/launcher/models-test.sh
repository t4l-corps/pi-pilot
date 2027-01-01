#!/bin/bash
# shellcheck disable=SC2086 # $T is a list of options
. "$(dirname "$0")/helper.sh"

echo "== models integration"
# Start with a clean provider state so the fixture-driven catalog is rebuilt here,
# not with any live models.dev.json cache left by earlier launcher tests.
rm -rf "$PI_PILOT_HOME/state" "$PI_PILOT_HOME/models.conf"
export PI_PILOT_MODELS_DEV_URL="file://$REPO_DIR/tests/fixtures/models.dev.json"
cat > "$B/models.txt" <<'EOF'
opencode-go     glm-5.3-flash                1M       128K     yes       no
opencode-go     kimi-k2.7-code               256K     64K      yes       no
opencode-go     kimi-k3                      1M       1M       yes       no
github-copilot  kimi-k3                      1M       1M       yes       no
github-copilot  gpt-5.3-codex                128K     32K      yes       no
opencode        beam-free                    128K     32K      yes       no
opencode        claude-opus-5-5              200K     64K      yes       no
ollama          llama4                       128K     32K      yes       no
EOF
echo ready > "$B/auth-opencode-go"
echo ready > "$B/auth-github-copilot"
echo ready > "$B/auth-opencode"
mkdir -p "$PI_CODING_AGENT_DIR"
cat > "$PI_CODING_AGENT_DIR/models.json" <<'EOF'
{
  "providers": {
    "ollama": {
      "baseUrl": "http://localhost:11434/v1"
    }
  }
}
EOF
cd "$WORK/repos/app" || exit 1
mode success_nochanges

out=$("$PW" spawn m1 --role researcher --message "test" 2>&1); code=$?
check "default model for researcher" 0 "$code"
check "default model picks opencode-go/glm-5.3-flash" yes "$(truthy grep -qF -- '--model opencode-go/glm-5.3-flash' "$B/last-pi-args")"
check "default model info line" yes "$(truthy grep -q 'model:' <<<"$out")"
"$PW" clean m1 --force >/dev/null 2>&1

out=$("$PW" models approve opencode/beam-free 2>&1); code=$?
check "models approve without flag exits 65" 65 "$code"
check "models approve prints risks" yes "$(truthy grep -q 'routed through third parties' <<<"$out")"

out=$("$PW" spawn m2 --role researcher --message "test" --model opencode/beam-free 2>&1); code=$?
check "unapproved free model rejected" 65 "$code"
check "unapproved free model mentions approve" yes "$(truthy grep -q 'approve' <<<"$out")"

mode success_nochanges
out=$("$PW" spawn m3 --role researcher --message "test" --model opencode/claude-opus-5-5 2>&1); code=$?
check "unrated model warns but runs" 0 "$code"
check "unrated model warning" yes "$(truthy grep -q 'not rated' <<<"$out")"
"$PW" clean m3 --force >/dev/null 2>&1

echo "== ZDR with providers"
mkrepo "$WORK/repos/zdr-provider"
cd "$WORK/repos/zdr-provider" || exit 1
git remote add origin git@github.com:example/Acme-Vault.git
mode success_nochanges
"$PW" models set budget github-copilot none >/dev/null 2>&1
out=$(PI_PILOT_ZDR_MODELS="github-copilot/kimi-k3" "$PW" spawn z1 --role researcher --message "test" --model github-copilot/kimi-k3 2>&1); code=$?
check "ZDR explicit provider/model allowed" 0 "$code"
"$PW" clean z1 --force >/dev/null 2>&1

out=$(PI_PILOT_ZDR_MODELS="github-copilot/kimi-k3" "$PW" spawn z2 --role researcher --message "test" --model opencode-go/kimi-k3 2>&1); code=$?
check "ZDR opencode-go model not on list rejected" 65 "$code"

# Fake curl for local server checks: no test may depend on a real server.
mkdir -p "$WORK/curlbin"
cat > "$WORK/curlbin/curl" <<'EOF'
#!/bin/sh
case "$*" in
  *up.test*|*localhost:11434*) printf 0.001; exit 0 ;;
  *slow.test*) printf 0.002; exit 28 ;;
  *) printf 0.000000; exit 7 ;;
esac
EOF
chmod +x "$WORK/curlbin/curl"
out=$(PATH="$WORK/curlbin:$PATH" PI_PILOT_ZDR_MODELS="github-copilot/kimi-k3" "$PW" spawn z3 --role researcher --message "test" --model ollama/llama4 2>&1); code=$?
check "ZDR local model allowed" 0 "$code"
"$PW" clean z3 --force >/dev/null 2>&1

cd "$WORK/repos/app" || exit 1

echo "== spawn go-usage 5h warning"
# Plant a fixture cache and bind opencode-go to the go-usage budget.
cat > "$PI_PILOT_HOME/state/go-usage.json" <<'EOF'
{"usage":{"rolling":{"status":"ok","percent":85,"resetsAt":"2099-11-25T14:00:00Z"},"weekly":{"status":"ok","percent":20,"resetsAt":"2099-11-30T00:00:00.000Z"},"monthly":{"status":"ok","percent":50,"resetsAt":"2099-11-30T20:09:27.000Z"}}}
EOF
"$PW" models set budget opencode-go go-usage >/dev/null 2>&1
mode success_nochanges
out=$("$PW" spawn g1 --role researcher --message "test" 2>&1); code=$?
check "spawn go-usage 5h warning exit 0" 0 "$code"
check "spawn go-usage 5h warning printed" yes "$(truthy grep -q '5h window at 85%' <<<"$out")"
check "spawn go-usage warning mentions resets time" yes "$(truthy grep -q 'resets 2099-11-25 14:00 UTC' <<<"$out")"
check "spawn go-usage warning mentions spend" yes "$(truthy grep -q 'this run spends from it' <<<"$out")"
"$PW" clean g1 --force >/dev/null 2>&1

# Lower 5h usage: no warning.
cat > "$PI_PILOT_HOME/state/go-usage.json" <<'EOF'
{"usage":{"rolling":{"status":"ok","percent":50,"resetsAt":"2099-11-25T14:00:00.000Z"},"weekly":{"status":"ok","percent":90,"resetsAt":"2099-11-30T00:00:00.000Z"},"monthly":{"status":"ok","percent":95,"resetsAt":"2099-11-30T20:09:27.000Z"}}}
EOF
out=$("$PW" spawn g2 --role researcher --message "test" 2>&1); code=$?
check "spawn go-usage 50% no 5h warning exit 0" 0 "$code"
check "spawn go-usage 50% no 5h warning" no "$(truthy grep -q '5h window' <<<"$out")"
"$PW" clean g2 --force >/dev/null 2>&1

echo "== spawn go-usage malformed percent"
# Simulate a usage endpoint returning a non-numeric 5h percentage by overriding
# go_usage_windows in a temporary repo clone.
rm -rf "$WORK/mockrepo"; mkdir -p "$WORK/mockrepo/lib"
cp "$REPO_DIR/VERSION" "$WORK/mockrepo/"
cp -R "$REPO_DIR/roles" "$WORK/mockrepo/"
cp "$REPO_DIR/lib/pi-pilot-models.sh" "$WORK/mockrepo/lib/pi-pilot-models.sh"
cp "$REPO_DIR/lib/pi-pilot-ratings.sh" "$WORK/mockrepo/lib/pi-pilot-ratings.sh"
cat >> "$WORK/mockrepo/lib/pi-pilot-models.sh" <<'EOF'

go_usage_windows() {
  printf '5h bad 2099-11-25T14:00:00Z\n'
}
EOF
cat > "$PI_PILOT_HOME/state/go-usage.json" <<'EOF'
{"usage":{"rolling":{"status":"ok","percent":85,"resetsAt":"2099-11-25T14:00:00Z"},"weekly":{"status":"ok","percent":20,"resetsAt":"2099-11-30T00:00:00.000Z"},"monthly":{"status":"ok","percent":50,"resetsAt":"2099-11-30T20:09:27.000Z"}}}
EOF
"$PW" models set budget opencode-go go-usage >/dev/null 2>&1
mode success_nochanges
out=$(PI_PILOT_REPO_DIR="$WORK/mockrepo" "$PW" spawn malformed --role researcher --message "test" 2>&1); code=$?
check "spawn go-usage malformed pct exit 0" 0 "$code"
check "spawn go-usage malformed pct no integer error" no "$(truthy grep -q 'integer.*expected' <<<"$out")"
check "spawn go-usage malformed pct no 5h warning" no "$(truthy grep -q '5h window' <<<"$out")"
"$PW" clean malformed --force >/dev/null 2>&1

echo "== quota detection and failover"
# Run the plain 429 test first, before opencode-go is marked exhausted.
mode ratelimit429
out=$("$PW" spawn q2 --role researcher --message "test" 2>&1); code=$?
check "ratelimit429 exit 3" 3 "$code"
sum=$(echo "$PI_PILOT_HOME/logs/app/q2-"*.summary.md)
check "ratelimit429 summary lacks Provider exhausted" no "$(truthy grep -q 'Provider exhausted' "$sum")"
"$PW" clean q2 --force >/dev/null 2>&1

mode quota402
out=$("$PW" spawn q1 --role researcher --message "test" 2>&1); code=$?
check "quota402 exit 3" 3 "$code"
sum=$(echo "$PI_PILOT_HOME/logs/app/q1-"*.summary.md)
check "quota402 summary mentions Provider exhausted" yes "$(truthy grep -q 'Provider exhausted: opencode-go' "$sum")"
check "quota402 providers.json records opencode-go" yes "$(truthy grep -q '"opencode-go"' "$PI_PILOT_HOME/state/providers.json")"
"$PW" clean q1 --force >/dev/null 2>&1

# After the 402 above, opencode-go is exhausted. github-copilot/kimi-k3 is made
# non-free by the budget none rule, so it qualifies as a family/canonical failover
# pick for the normal tier. Use the implementer role (normal tier) so a real
# failover exists; the researcher tier (mechanical) has no equivalent outside
# opencode-go and would exit 65.
mode success_nochanges
out=$("$PW" spawn q3 --role implementer --message "test" 2>&1); code=$?
check "after 402 failover exits 0" 0 "$code"
check "after 402 failover picks non-opencode-go" yes "$(truthy grep -qvF -- '--model opencode-go/' "$B/last-pi-args")"
"$PW" clean q3 --force >/dev/null 2>&1

echo "== quota false positives"
mkdir -p "$WORK/custompi"
cat > "$WORK/custompi/pi" <<EOF
#!/bin/bash
MAIN_PI="$B/pi"
if [ "\$1" = auth ] || [ "\$1" = --list-models ]; then
  exec "\$MAIN_PI" "\$@"
fi
mode=\$(cat "$B/mode" 2>/dev/null || echo success)
echo "session-20261124-204021-xyz" >&2
printf '%s\n' '{"type":"session","id":"x"}'
printf '%s\n' '{"type":"agent_start"}'
case "\$mode" in
  nonquota)
    printf '%s\n' '{"type":"message_end","message":{"role":"assistant","stopReason":"error","errorMessage":"something went wrong","content":[]}}' ;;
  num402)
    printf '%s\n' '{"type":"message_end","message":{"role":"assistant","stopReason":"error","errorMessage":"error 14025 tokens","content":[]}}' ;;
esac
printf '%s\n' '{"type":"agent_settled"}'
exit 0
EOF
chmod +x "$WORK/custompi/pi"

# Start with no exhausted-provider state so the default model can be chosen.
rm -f "$PI_PILOT_HOME/state/providers.json"
mode nonquota
out=$(PATH="$WORK/custompi:$PATH" "$PW" spawn fp1 --role researcher --message "test" 2>&1); code=$?
check "non-quota failure with timestamped stderr exits 3" 3 "$code"
check "no providers.json for non-quota failure" no "$(truthy test -f "$PI_PILOT_HOME/state/providers.json")"
"$PW" clean fp1 --force >/dev/null 2>&1

rm -f "$PI_PILOT_HOME/state/providers.json"
mode num402
out=$(PATH="$WORK/custompi:$PATH" "$PW" spawn fp2 --role researcher --message "test" 2>&1); code=$?
check "number 14025 not treated as 402" 3 "$code"
check "no providers.json for 14025 error" no "$(truthy test -f "$PI_PILOT_HOME/state/providers.json")"
"$PW" clean fp2 --force >/dev/null 2>&1

echo "== ended-subscription 403 is exhausted, unrelated 403 is not"
# An ended OpenCode Go subscription (HTTP 403) must mark the provider exhausted,
# exactly like a 402. Use the default fake pi (tests/fake-pi) with its new modes.
rm -f "$PI_PILOT_HOME/state/providers.json"
mode subended403
out=$("$PW" spawn s1 --role researcher --message "test" 2>&1); code=$?
check "subended403 exit 3" 3 "$code"
sum=$(echo "$PI_PILOT_HOME/logs/app/s1-"*.summary.md)
check "subended403 summary mentions Provider exhausted: opencode-go" yes "$(truthy grep -q 'Provider exhausted: opencode-go' "$sum")"
check "subended403 providers.json records opencode-go" yes "$(truthy grep -q '"opencode-go"' "$PI_PILOT_HOME/state/providers.json")"
"$PW" clean s1 --force >/dev/null 2>&1

rm -f "$PI_PILOT_HOME/state/providers.json"
mode denied403
out=$("$PW" spawn d1 --role researcher --message "test" 2>&1); code=$?
check "denied403 exit 3" 3 "$code"
check "denied403 creates no providers.json" no "$(truthy test -f "$PI_PILOT_HOME/state/providers.json")"
"$PW" clean d1 --force >/dev/null 2>&1

echo "== hook budget notice"
mkdir -p "$PI_PILOT_HOME/logs/app"
cat > "$PI_PILOT_HOME/logs/app/b1-20261124-120000.summary.md" <<'EOF'
# Pi worker: b1
- Model: opencode-go/kimi-k2.7-code
- Exit code: 0
- Tokens: in 1000000, out 0
- Cost (USD): 0
EOF
cat > "$PI_PILOT_HOME/logs/app/b2-20261124-130000.summary.md" <<'EOF'
# Pi worker: b2
- Model: opencode-go/kimi-k2.7-code
- Exit code: 0
- Tokens: in 1000000, out 0
- Cost (USD): 0
EOF
"$PW" models set budget opencode-go 0.0001/day >/dev/null 2>&1
rm -f "$PI_PILOT_HOME/state/notice-budget-opencode-go"
out=$(PI_PILOT_AUTO_UPDATE=0 "$PW" hook session-start </dev/null 2>&1)
check "hook budget notice exit 0" 0 "$?"
check "hook budget notice contains at" yes "$(truthy grep -q 'at ' <<<"$(jq -r .hookSpecificOutput.additionalContext <<<"$out")")"
check "hook budget notice contains % of its" yes "$(truthy grep -q '% of its' <<<"$(jq -r .hookSpecificOutput.additionalContext <<<"$out")")"

echo "== hook go-usage notices"
rm -f "$PI_PILOT_HOME/state/notice-budget-opencode-go"*
cat > "$PI_PILOT_HOME/state/go-usage.json" <<'EOF'
{"usage":{"rolling":{"status":"ok","percent":85,"resetsAt":"2099-11-25T14:00:00Z"},"weekly":{"status":"ok","percent":20,"resetsAt":"2099-11-30T00:00:00.000Z"},"monthly":{"status":"ok","percent":50,"resetsAt":"2099-11-30T20:09:27.000Z"}}}
EOF
"$PW" models set budget opencode-go go-usage >/dev/null 2>&1
out=$(PI_PILOT_AUTO_UPDATE=0 "$PW" hook session-start </dev/null 2>&1); code=$?
check "hook go-usage exit 0" 0 "$code"
ctx=$(jq -r .hookSpecificOutput.additionalContext <<<"$out" 2>/dev/null)
check "hook go-usage 5h notice mentions window" yes "$(truthy grep -q 'opencode-go 5h window at 85%' <<<"$ctx")"
check "hook go-usage 5h notice mentions reset" yes "$(truthy grep -q 'resets 2099-11-25 14:00 UTC' <<<"$ctx")"
# Old code reported the binding (highest) window, so a month at 50% would be silent.
check "hook go-usage old code would not warn" no "$(truthy grep -q 'month window at 50%' <<<"$ctx")"
bad=$(find "$PI_PILOT_HOME/state" -maxdepth 1 -name 'notice-budget-opencode-go*' -name '*:*' 2>/dev/null)
check "hook go-usage notice state file has no colon" no "$(truthy test -n "$bad")"
check "hook go-usage notice state file sanitized" yes "$(truthy test -f "$PI_PILOT_HOME/state/notice-budget-opencode-go-5h-2099-11-25T14-00-00Z")"

# Same resetsAt: suppressed by daily_notice.
out2=$(PI_PILOT_AUTO_UPDATE=0 "$PW" hook session-start </dev/null 2>&1)
ctx2=$(jq -r .hookSpecificOutput.additionalContext <<<"$out2" 2>/dev/null)
check "hook go-usage same resetsAt once" no "$(truthy grep -q '5h window at 85%' <<<"$ctx2")"

# New resetsAt for the 5h window: warn again the same day.
rm -f "$PI_PILOT_HOME/state/notice-budget-opencode-go-5h"*
cat > "$PI_PILOT_HOME/state/go-usage.json" <<'EOF'
{"usage":{"rolling":{"status":"ok","percent":85,"resetsAt":"2099-11-25T09:00:00.000Z"},"weekly":{"status":"ok","percent":20,"resetsAt":"2099-11-30T00:00:00.000Z"},"monthly":{"status":"ok","percent":50,"resetsAt":"2099-11-30T20:09:27.000Z"}}}
EOF
out3=$(PI_PILOT_AUTO_UPDATE=0 "$PW" hook session-start </dev/null 2>&1)
ctx3=$(jq -r .hookSpecificOutput.additionalContext <<<"$out3" 2>/dev/null)
check "hook go-usage new resetsAt warns again" yes "$(truthy grep -q '5h window at 85%' <<<"$ctx3")"

# Both 5h and week cross the threshold: two notices, 5h first.
rm -f "$PI_PILOT_HOME/state/notice-budget-opencode-go"*
cat > "$PI_PILOT_HOME/state/go-usage.json" <<'EOF'
{"usage":{"rolling":{"status":"ok","percent":85,"resetsAt":"2099-11-25T05:27:44.000Z"},"weekly":{"status":"ok","percent":90,"resetsAt":"2099-11-30T00:00:00.000Z"},"monthly":{"status":"ok","percent":50,"resetsAt":"2099-11-30T20:09:27.000Z"}}}
EOF
out4=$(PI_PILOT_AUTO_UPDATE=0 "$PW" hook session-start </dev/null 2>&1)
ctx4=$(jq -r .hookSpecificOutput.additionalContext <<<"$out4" 2>/dev/null)
check "hook go-usage 5h mentioned" yes "$(truthy grep -q '5h window at 85%' <<<"$ctx4")"
check "hook go-usage week mentioned" yes "$(truthy grep -q 'week window at 90%' <<<"$ctx4")"
check "hook go-usage 5h notice first" yes "$(truthy sh -c 'printf "%s" "$1" | tr "\n" " " | grep -q "5h window at 85%.*week window at 90%"' _ "$ctx4")"

echo "== an old go-usage reading"
rm -f "$PI_PILOT_HOME/state/notice-budget-opencode-go"*
cat > "$PI_PILOT_HOME/state/go-usage.json" <<'EOF'
{"usage":{"rolling":{"status":"ok","percent":10,"resetsAt":"2026-12-01T05:27:44.000Z"},"weekly":{"status":"ok","percent":20,"resetsAt":"2026-12-07T00:00:00.000Z"},"monthly":{"status":"ok","percent":90,"resetsAt":"2026-12-08T20:09:27.000Z"}}}
EOF
out=$(PI_PILOT_CATALOG_NO_REBUILD=1 "$PW" usage 2>&1)
check "usage says there is no current reading" yes "$(truthy grep -q '^opencode-go  go-usage  no current reading (5h ?%, week ?%, month ?% (old reading: ' <<<"$out")"
out=$(PI_PILOT_AUTO_UPDATE=0 "$PW" hook session-start </dev/null 2>&1)
check "hook does not warn about a window that was reset" no "$(truthy grep -q 'window at 90%' <<<"$out")"
rm -f "$PI_PILOT_HOME/state/go-usage.json"
check "usage says there is no reading" yes "$(truthy grep -q '^opencode-go  go-usage  no reading$' <<<"$(PI_PILOT_CATALOG_NO_REBUILD=1 "$PW" usage 2>&1)")"

echo "== hook does not rebuild catalog"
rm -rf "$PI_PILOT_HOME/state" "$PI_PILOT_HOME/models.conf"
: > "$B/pi-calls"
out=$(PI_PILOT_AUTO_UPDATE=0 "$PW" hook session-start </dev/null 2>&1); code=$?
check "hook no catalog exit 0" 0 "$code"
check "hook no catalog makes no pi calls" 0 "$(wc -l < "$B/pi-calls" | tr -d ' ')"
check "hook no catalog output valid or empty" yes "$( [ -z "$out" ] || jq -e . <<<"$out" >/dev/null 2>&1 && echo yes || echo no)"

echo "== spawn uses suggest"
rm -rf "$PI_PILOT_HOME/state"; rm -f "$B"/mode-* "$B"/auth-opencode-go
mode success_nochanges
cat > "$PI_PILOT_HOME/models.conf" <<'EOF'
tier      opencode-go/glm-5.3-flash      normal
tier      opencode-go/kimi-k2.7-code     normal
tier      opencode-go/kimi-k3            normal
block     */muse-spark-*
failover  normal   auto
EOF
rm -f "$PI_PILOT_HOME/state/catalog.tsv"
SV="$PI_PILOT_HOME/ratings/verdicts.jsonl"; mkdir -p "$PI_PILOT_HOME/ratings"; cp "$SV" "$WORK/verdicts.bak" 2>/dev/null; : > "$SV"
out=$("$PW" spawn sg0 --role implementer --message "hi" 2>&1)
check "spawn no ratings uses tier default" opencode-go/glm-5.3-flash "$(jq -r .model "$PI_PILOT_HOME/teams/app/sg0/teammate.json")"
check "spawn no ratings no suggest note" no "$(printf '%s' "$out" | grep -q 'suggest:' && echo yes || echo no)"
i=0; while [ $i -lt 5 ]; do i=$((i + 1))
  printf '{"id":"app/sp%s#1","repo":"app","kind":"compare","role":"implementer","group":"sp%s","ranking":[["opencode-go/kimi-k3"],["opencode-go/kimi-k2.7-code"],["opencode-go/glm-5.3-flash"]]}\n' $i $i >> "$SV"
done
out=$("$PW" spawn sg1 --role implementer --message "hi" 2>&1)
check "spawn qualified uses suggest" opencode-go/kimi-k3 "$(jq -r .model "$PI_PILOT_HOME/teams/app/sg1/teammate.json")"
check "spawn says suggest" yes "$(printf '%s' "$out" | grep -q 'model: opencode-go/kimi-k3 (suggest:' && echo yes || echo no)"
out=$("$PW" models suggest implementer 2>&1); check "models suggest cli rc" 0 "$?"
check "models suggest cli pick" "pick: opencode-go/kimi-k3" "$(printf '%s\n' "$out" | head -n 1)"
# CI runners and some launchers ignore SIGPIPE: a rule lookup that stops early must not print an error.
check "no broken pipe error with SIGPIPE ignored" "" "$(trap '' PIPE; "$PW" models suggest implementer 2>&1 | grep -i 'broken pipe')"
check "models --role table" yes "$("$PW" models --role implementer 2>/dev/null | awk -F'\t' '$1 == "opencode-go/kimi-k3" && $2 == "normal" { f = 1 } END { exit !f }' && echo yes || echo no)"
mkdir -p "$WORK/oldclone"; echo 0.0.1 > "$WORK/oldclone/VERSION"
[ -f "$PI_PILOT_HOME/install.env" ] && cp "$PI_PILOT_HOME/install.env" "$WORK/install.env.bak"
printf 'REPO_DIR=%s\n' "$WORK/oldclone" > "$PI_PILOT_HOME/install.env"
"$PW" models suggest implementer >/dev/null 2>&1; check "libraries come from the running launcher" 0 "$?"
if [ -f "$WORK/install.env.bak" ]; then mv "$WORK/install.env.bak" "$PI_PILOT_HOME/install.env"; else rm -f "$PI_PILOT_HOME/install.env"; fi
printf 'loc             lm1                          128K     32K      yes       no\n' >> "$B/models.txt"
"$PW" models set local loc on >/dev/null 2>&1; "$PW" models set tier loc/lm1 normal >/dev/null 2>&1
rm -f "$PI_PILOT_HOME/state/catalog.tsv"
"$PW" spawn sg2 --role implementer --message "hi" >/dev/null 2>&1
check "spawn prefers local without games" loc/lm1 "$(jq -r .model "$PI_PILOT_HOME/teams/app/sg2/teammate.json")"
"$PW" models set prefer-local off >/dev/null 2>&1
"$PW" spawn sg3 --role implementer --message "hi" >/dev/null 2>&1
check "spawn prefer-local off uses ratings" opencode-go/kimi-k3 "$(jq -r .model "$PI_PILOT_HOME/teams/app/sg3/teammate.json")"
"$PW" spawn sg4 --role implementer --message "hi" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "spawn explicit model wins" opencode-go/glm-5.3-flash "$(jq -r .model "$PI_PILOT_HOME/teams/app/sg4/teammate.json")"
for w in sg2 sg3 sg4; do "$PW" clean "$w" --force >/dev/null 2>&1; done
"$PW" clean sg0 --force >/dev/null 2>&1; "$PW" clean sg1 --force >/dev/null 2>&1
rm -f "$PI_PILOT_HOME/models.conf" "$PI_PILOT_HOME/state/catalog.tsv"
if [ -f "$WORK/verdicts.bak" ]; then mv "$WORK/verdicts.bak" "$SV"; else rm -f "$SV"; fi

echo "== local server down"
rm -rf "$PI_PILOT_HOME/state"; rm -f "$B"/mode-*; mode success
cp "$B/models.txt" "$WORK/models.txt.bak"; cp "$PI_CODING_AGENT_DIR/models.json" "$WORK/models.json.bak" 2>/dev/null
grep -q '^loc  *lm1 ' "$B/models.txt" || printf 'loc             lm1                          128K     32K      yes       no\n' >> "$B/models.txt"
printf 'loc2            lm9                          128K     32K      yes       no\n' >> "$B/models.txt"
ldconf() { # extra policy lines on stdin
  { printf 'tier\topencode-go/glm-5.3-flash\tnormal\ntier\tloc/lm1\tnormal\nlocal\tloc\ton\nblock\t*/muse-spark-*\n'; cat; } > "$PI_PILOT_HOME/models.conf"
  rm -f "$PI_PILOT_HOME/state/catalog.tsv"
}
ldurl() { jq -n --arg a "$1" --arg b "$2" '{providers: {loc: {baseUrl: $a}, loc2: {baseUrl: $b}}}' > "$PI_CODING_AGENT_DIR/models.json"; }
ldmodel() { jq -r .model "$PI_PILOT_HOME/teams/app/$1/teammate.json" 2>/dev/null; }
ldconf </dev/null; ldurl http://127.0.0.1:9/v1 http://127.0.0.1:9/v1
out=$("$PW" spawn ld1 --role implementer --message "hi" 2>&1); check "local down exits 75" 75 "$?"
check "local down names the next option" yes "$(truthy grep -q -- '--model opencode-go/glm-5.3-flash' <<<"$out")"
check "local down creates no branch" no "$(truthy git -C "$WORK/repos/app" rev-parse -q --verify refs/heads/agent/ld1)"
check "local down leaves no task copy" 0 "$(find "$PI_PILOT_HOME/tasks/app" -name 'ld1-*' | wc -l | tr -d ' ')"
"$PW" spawn ld2 --role implementer --message "hi" --model loc/lm1 >/dev/null 2>&1; check "explicit local down exits 75" 75 "$?"
"$PW" spawn ld3 --role implementer --message "hi" --model opencode-go/glm-5.3-flash >/dev/null 2>&1; check "chosen option runs" 0 "$?"
ldurl http://up.test/v1 http://up.test/v1
PATH="$WORK/curlbin:$PATH" "$PW" spawn ld4 --role implementer --message "hi" >/dev/null 2>&1; check "local up is used" loc/lm1 "$(ldmodel ld4)"
ldurl http://slow.test/v1 http://slow.test/v1
PATH="$WORK/curlbin:$PATH" "$PW" spawn ld5 --role implementer --message "hi" >/dev/null 2>&1; check "slow local counts as up" loc/lm1 "$(ldmodel ld5)"
ldconf <<<"$(printf 'tier\tloc2/lm9\tnormal\nlocal\tloc2\ton')"; ldurl http://down.test/v1 http://up.test/v1
out=$(PATH="$WORK/curlbin:$PATH" "$PW" spawn ld6 --role implementer --message "hi" 2>&1); check "another local model is used" loc2/lm9 "$(ldmodel ld6)"
check "another local model warns" yes "$(truthy grep -q 'using another local model' <<<"$out")"
ldconf <<<"$(printf 'failover\tnormal\tlocal')"; ldurl http://127.0.0.1:9/v1 http://127.0.0.1:9/v1
out=$("$PW" spawn ld7 --role implementer --message "hi" 2>&1); check "no other model exits 75" 75 "$?"
check "no other model says so" yes "$(truthy grep -q 'no other model is ready' <<<"$out")"
ldconf <<<"$(printf 'prefer-local\tall\toff')"
"$PW" spawn ld8 --role implementer --message "hi" >/dev/null 2>&1; check "prefer-local off ignores the down server" opencode-go/glm-5.3-flash "$(ldmodel ld8)"
for w in ld1 ld2 ld3 ld4 ld5 ld6 ld7 ld8; do "$PW" clean "$w" --force >/dev/null 2>&1; done
mv "$WORK/models.txt.bak" "$B/models.txt"
if [ -f "$WORK/models.json.bak" ]; then mv "$WORK/models.json.bak" "$PI_CODING_AGENT_DIR/models.json"; else rm -f "$PI_CODING_AGENT_DIR/models.json"; fi
rm -f "$PI_PILOT_HOME/models.conf"; rm -rf "$PI_PILOT_HOME/state"

finish
