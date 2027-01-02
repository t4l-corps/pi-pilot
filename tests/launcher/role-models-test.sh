#!/bin/bash
# shellcheck disable=SC2086 # $T is a list of options
# The models list of a role (issue #42): the first usable model of the list is chosen before the
# rating suggestion and the tier order, --model skips it, and leaving a local model still asks.
. "$(dirname "$0")/helper.sh"

REPO_APP="$WORK/repos/app"
mkdir -p "$PI_PILOT_HOME/roles" "$PI_PILOT_HOME/state" "$PI_PILOT_HOME/ratings"
cat > "$B/models.txt" <<'EOF'
opencode-go     glm-5.3-flash                1M       128K     yes       no
opencode-go     kimi-k2.7-code               256K     64K      yes       no
opencode-go     kimi-k3                      1M       1M       yes       no
github-copilot  kimi-k3                      1M       1M       yes       no
github-copilot  gpt-5.3-codex                128K     32K      yes       no
opencode        beam-free                    128K     32K      yes       no
loc             lm1                          128K     32K      yes       no
loc2            lm9                          128K     32K      yes       no
EOF
# The policy: the hosted models rated in the normal tier (github-copilot has a budget, so it is not
# free), two local providers that are not rated (so the tier order is the hosted one), Muse Spark
# blocked. setpolicy adds the lines of its stdin.
setpolicy() {
  {
    printf 'tier\topencode-go/glm-5.3-flash\tnormal\ntier\topencode-go/kimi-k2.7-code\tnormal\n'
    printf 'tier\topencode-go/kimi-k3\tnormal\ntier\tgithub-copilot/kimi-k3\tnormal\n'
    printf 'tier\tgithub-copilot/gpt-5.3-codex\tnormal\n'
    printf 'local\tloc\ton\nlocal\tloc2\ton\nblock\t*/muse-spark-*\n'
    printf 'budget\tgithub-copilot\t20/month\n'
    cat
  } > "$PI_PILOT_HOME/models.conf"
  rm -rf "$PI_PILOT_HOME/state/catalog.tsv"
}
# authset provider state: the fake Pi's login state; the catalog is rebuilt as after a real login.
authset() { echo "$2" > "$B/auth-$1"; rm -f "$PI_PILOT_HOME/state/catalog.tsv"; }
# role NAME [frontmatter line ...]: writes a write role with the given extra lines.
role() {
  local name="$1"; shift
  {
    printf -- '---\nname: %s\ndescription: test role\naccess: write\n' "$name"
    printf 'tools: read,bash,edit,write,grep,find,ls\ntier: normal\nprompt_mode: append\n'
    local line; for line in "$@"; do printf '%s\n' "$line"; done
    printf -- '---\nDo the task.\n'
  } > "$PI_PILOT_HOME/roles/$name.md"
}
model_of() { jq -r .model "$PI_PILOT_HOME/teams/${2:-app}/$1/teammate.json" 2>/dev/null; }
# Fake curl: up.test answers, anything else is a server that does not respond.
mkdir -p "$WORK/curlbin"
cat > "$WORK/curlbin/curl" <<'EOF'
#!/bin/sh
case "$*" in
  *up.test*) printf 0.001; exit 0 ;;
  *) printf 0.000000; exit 7 ;;
esac
EOF
chmod +x "$WORK/curlbin/curl"
setlocal() { # loc-url loc2-url
  mkdir -p "$PI_CODING_AGENT_DIR"
  jq -n --arg a "$1" --arg b "$2" '{providers: {loc: {baseUrl: $a}, loc2: {baseUrl: $b}}}' > "$PI_CODING_AGENT_DIR/models.json"
}
cd "$REPO_APP" || exit 1
mode success_nochanges
setpolicy </dev/null

echo "== first usable model of the list"
role listed "models: opencode-go/kimi-k2.7-code, opencode-go/glm-5.3-flash"
out=$("$PW" spawn r1 --role listed --message hi 2>&1); check "list first choice exits 0" 0 "$?"
check "list first choice is chosen" opencode-go/kimi-k2.7-code "$(model_of r1)"
check "list first choice says so" yes "$(truthy grep -qF 'model: opencode-go/kimi-k2.7-code (role list, 1st choice)' <<<"$out")"

echo "== the list: a comma-free space list and a comment at the end of the line"
role spaced "models: opencode-go/kimi-k2.7-code opencode-go/glm-5.3-flash  # first, then the fallback"
"$PW" spawn r2 --role spaced --message hi >/dev/null 2>&1
check "space-separated list with a comment" opencode-go/kimi-k2.7-code "$(model_of r2)"

echo "== the next usable model when earlier ones are skipped"
setpolicy <<'EOF'
block	opencode-go/kimi-k3
EOF
role blocked "models: opencode-go/kimi-k3, opencode-go/glm-5.3-flash"
out=$("$PW" spawn r3 --role blocked --message hi 2>&1); check "blocked first entry exits 0" 0 "$?"
check "blocked first entry: next one chosen" opencode-go/glm-5.3-flash "$(model_of r3)"
check "blocked first entry says why" yes "$(truthy grep -qF 'role list, 2nd choice; skipped opencode-go/kimi-k3: blocked' <<<"$out")"

setpolicy </dev/null
echo ready > "$B/auth-github-copilot"
echo '{"github-copilot":{"exhausted_until":4102444800,"reason":"quota","quota_errors":[]}}' > "$PI_PILOT_HOME/state/providers.json"
role exhausted "models: github-copilot/gpt-5.3-codex, opencode-go/glm-5.3-flash"
out=$("$PW" spawn r4 --role exhausted --message hi 2>&1); check "exhausted first entry exits 0" 0 "$?"
check "exhausted first entry: next one chosen" opencode-go/glm-5.3-flash "$(model_of r4)"
check "exhausted first entry says why" yes "$(truthy grep -qF 'skipped github-copilot/gpt-5.3-codex: exhausted' <<<"$out")"
rm -f "$PI_PILOT_HOME/state/providers.json"

authset github-copilot missing
role notconnected "models: github-copilot/kimi-k3, opencode-go/glm-5.3-flash"
out=$("$PW" spawn r5 --role notconnected --message hi 2>&1); check "not connected first entry exits 0" 0 "$?"
check "not connected first entry: next one chosen" opencode-go/glm-5.3-flash "$(model_of r5)"
check "not connected first entry says why" yes "$(truthy grep -qF 'skipped github-copilot/kimi-k3: not connected' <<<"$out")"
authset github-copilot ready

role free "models: opencode/beam-free, opencode-go/glm-5.3-flash"
out=$("$PW" spawn r6 --role free --message hi 2>&1); check "free entry without approval exits 0" 0 "$?"
check "free entry without approval: next one chosen" opencode-go/glm-5.3-flash "$(model_of r6)"
check "free entry without approval says why" yes "$(truthy grep -qF 'skipped opencode/beam-free: free without approval' <<<"$out")"

echo "== ZDR repository"
mkrepo "$WORK/repos/acme-api"
cd "$WORK/repos/acme-api" || exit 1
role zdr "models: opencode-go/kimi-k3, opencode-go/glm-5.3-flash"
out=$(PI_PILOT_ZDR_MODELS="opencode-go/glm-5.3-flash" "$PW" spawn z1 --role zdr --message hi 2>&1); check "ZDR not allowed first entry exits 0" 0 "$?"
check "ZDR not allowed first entry: next one chosen" opencode-go/glm-5.3-flash "$(model_of z1 acme-api)"
check "ZDR not allowed first entry says why" yes "$(truthy grep -qF 'skipped opencode-go/kimi-k3: not ZDR' <<<"$out")"
out=$(PI_PILOT_ZDR_MODELS="opencode-go/kimi-k3@2020-01-01 opencode-go/glm-5.3-flash" "$PW" spawn z2 --role zdr --message hi 2>&1); check "ZDR expired entry exits 0" 0 "$?"
check "ZDR expired entry: next one chosen" opencode-go/glm-5.3-flash "$(model_of z2 acme-api)"
check "ZDR expired entry says why" yes "$(truthy grep -qF 'skipped opencode-go/kimi-k3: ZDR expired' <<<"$out")"
cd "$REPO_APP" || exit 1

echo "== none usable: the tier order applies"
role plain
"$PW" spawn p0 --role plain --message hi >/dev/null 2>&1; plain_model=$(model_of p0)
check "plain role picks from the tier" opencode-go/glm-5.3-flash "$plain_model"
setpolicy <<'EOF'
block	opencode-go/kimi-k3
EOF
role none "models: opencode-go/kimi-k3"
out=$("$PW" spawn n1 --role none --message hi 2>&1); check "none usable exits 0" 0 "$?"
check "none usable: tier order model" "$plain_model" "$(model_of n1)"
check "none usable says so once" 1 "$(grep -c 'no entry is usable' <<<"$out")"
check "none usable names the skipped entry" yes "$(truthy grep -qF 'opencode-go/kimi-k3: blocked' <<<"$out")"
setpolicy </dev/null

echo "== --model wins"
role listed_again "models: opencode-go/kimi-k2.7-code, opencode-go/glm-5.3-flash"
out=$("$PW" spawn m1 --role listed_again --model opencode-go/kimi-k3 --message hi 2>&1); check "--model exits 0" 0 "$?"
check "--model beats the list" opencode-go/kimi-k3 "$(model_of m1)"
check "--model prints no list line" no "$(truthy grep -q 'role list[,:]' <<<"$out")"

echo "== roles without a list, and an empty list"
"$PW" spawn p1 --role plain --message hi >"$WORK/p1.out" 2>&1
check "role without list prints no list line" no "$(truthy grep -q 'role list[,:]' "$WORK/p1.out")"
check "role without list same model" "$plain_model" "$(model_of p1)"
role emptylist "models:"
out=$("$PW" spawn e1 --role emptylist --message hi 2>&1); check "empty models exits 0" 0 "$?"
check "empty models: same as no list" "$plain_model" "$(model_of e1)"
check "empty models prints no list line" no "$(truthy grep -q 'role list[,:]' <<<"$out")"

echo "== invalid entries exit 65 and name the role file"
role badnoslash "models: gpt5"
out=$("$PW" spawn b1 --role badnoslash --message hi 2>&1); check "entry without provider exits 65" 65 "$?"
check "entry without provider names the file" yes "$(truthy grep -qF "role file $PI_PILOT_HOME/roles/badnoslash.md" <<<"$out")"
role badspace "models: opencode-go/glm-5.3-flash, opencode-go/kimi k3"
"$PW" spawn b2 --role badspace --message hi >/dev/null 2>&1; check "entry with a space exits 65" 65 "$?"
role badchar "models: opencode-go/glm\$x"
"$PW" spawn b3 --role badchar --message hi >/dev/null 2>&1; check "entry with an invalid character exits 65" 65 "$?"
role badempty "models: /glm-5.3-flash"
"$PW" spawn b4 --role badempty --message hi >/dev/null 2>&1; check "entry with an empty provider exits 65" 65 "$?"
role badmuse "models: opencode-go/muse-spark-1"
"$PW" spawn b5 --role badmuse --message hi >/dev/null 2>&1; check "Muse Spark entry exits 65" 65 "$?"
role badmuse_case "models: OpenCode-Go/Muse-Spark-1"
"$PW" spawn b6 --role badmuse_case --message hi >/dev/null 2>&1; check "Muse Spark in any case exits 65" 65 "$?"
check "invalid entries start no worker" no "$(truthy test -d "$PI_PILOT_HOME/teams/app/b1")"

echo "== local server down"
setlocal http://127.0.0.1:9/v1 http://up.test/v1
setpolicy </dev/null
role localfirst "models: loc/lm1, opencode-go/glm-5.3-flash"
rm -f "$B/pi-calls"
out=$(PATH="$WORK/curlbin:$PATH" "$PW" spawn lo1 --role localfirst --message hi 2>&1); check "local down then hosted exits 75" 75 "$?"
check "local down then hosted names the next option" yes "$(truthy grep -qF 'next option: opencode-go/glm-5.3-flash' <<<"$out")"
check "local down then hosted starts no turn" no "$(truthy test -s "$B/pi-calls")"
check "local down then hosted creates no branch" no "$(truthy git -C "$REPO_APP" rev-parse -q --verify refs/heads/agent/lo1)"
out=$(PATH="$WORK/curlbin:$PATH" "$PW" spawn lo2 --role localfirst --model opencode-go/glm-5.3-flash --message hi 2>&1); check "chosen hosted option runs" 0 "$?"
"$PW" clean lo2 --force >/dev/null 2>&1

role localtwo "models: loc/lm1, loc2/lm9"
setlocal http://127.0.0.1:9/v1 http://up.test/v1
out=$(PATH="$WORK/curlbin:$PATH" "$PW" spawn lo3 --role localtwo --message hi 2>&1); check "local down then local moves" 0 "$?"
check "local down then local: the other local model" loc2/lm9 "$(model_of lo3)"
check "local down then local warns" yes "$(truthy grep -qF 'using another local model' <<<"$out")"

echo "== one line only: a YAML list is an error"
role yamlempty "models:" "- opencode-go/glm-5.3-flash" "- opencode-go/kimi-k3"
out=$("$PW" spawn y1 --role yamlempty --message hi 2>&1); check "empty models then list items exits 65" 65 "$?"
check "YAML list error names the role file" yes "$(truthy grep -qF "role file $PI_PILOT_HOME/roles/yamlempty.md" <<<"$out")"
check "YAML list error shows the one-line syntax" yes "$(truthy grep -qF 'models: a/x, b/y' <<<"$out")"
role yamlvalue "models: opencode-go/kimi-k3" "- opencode-go/glm-5.3-flash"
"$PW" spawn y2 --role yamlvalue --message hi >/dev/null 2>&1; check "models value then list item exits 65" 65 "$?"
check "YAML list error starts no worker" no "$(truthy test -d "$PI_PILOT_HOME/teams/app/y1")"

echo "== local servers down: the loop ends"
setlocal http://127.0.0.1:9/v1 http://127.0.0.1:9/v1
role alldown "models: loc/lm1, loc2/lm9, loc/lm1"
out=$(PATH="$WORK/curlbin:$PATH" timeout_run 60 "$PW" spawn ad1 --role alldown --message hi 2>&1); check "every entry local and down ends with exit 75" 75 "$?"
check "every entry local and down names a next option" yes "$(truthy grep -qF 'next option:' <<<"$out")"
role repeatdown "models: loc/lm1, loc/lm1, opencode-go/glm-5.3-flash"
out=$(PATH="$WORK/curlbin:$PATH" timeout_run 60 "$PW" spawn ad2 --role repeatdown --message hi 2>&1); check "repeated down entry ends with exit 75" 75 "$?"
check "repeated down entry names the hosted entry" yes "$(truthy grep -qF 'next option: opencode-go/glm-5.3-flash' <<<"$out")"
setlocal http://127.0.0.1:9/v1 http://up.test/v1
role repeatup "models: loc/lm1, loc/lm1, loc2/lm9"
out=$(PATH="$WORK/curlbin:$PATH" timeout_run 60 "$PW" spawn ad3 --role repeatup --message hi 2>&1); check "repeated down entry then up local exits 0" 0 "$?"
check "repeated down entry then up local is used" loc2/lm9 "$(model_of ad3)"

echo "== rating suggestion comes after the list"
SV="$PI_PILOT_HOME/ratings/verdicts.jsonl"
for rr in rated_listed rated_unusable; do
  i=0; while [ $i -lt 5 ]; do i=$((i + 1))
    printf '{"id":"app/%s%s#1","repo":"app","kind":"compare","role":"%s","group":"%s%s","ranking":[["opencode-go/kimi-k3"],["opencode-go/kimi-k2.7-code"],["opencode-go/glm-5.3-flash"]]}\n' \
      "$rr" $i "$rr" "$rr" $i >> "$SV"
  done
done
role rated_listed "models: opencode-go/glm-5.3-flash, opencode-go/kimi-k2.7-code"
"$PW" spawn ra1 --role rated_listed --message hi >/dev/null 2>&1
check "list beats the rating suggestion" opencode-go/glm-5.3-flash "$(model_of ra1)"
role rated_unusable "models: opencode/beam-free"
out=$("$PW" spawn ra2 --role rated_unusable --message hi 2>&1)
check "no usable list entry: the suggestion applies" yes "$(truthy grep -qF 'suggest:' <<<"$out")"
rm -f "$SV"

echo "== compare and qa"
setpolicy </dev/null
role cmp_listed "models: opencode-go/kimi-k2.7-code"
printf '# Task: hello\n\nSay hello.\n' > "$WORK/cmp-task.md"
"$PW" compare cg1 --role cmp_listed --task "$WORK/cmp-task.md" --models opencode-go/glm-5.3-flash,opencode-go/kimi-k3 >/dev/null 2>&1
check "compare ignores the list" "opencode-go/glm-5.3-flash opencode-go/kimi-k3" \
  "$(jq -r '[.contestants[].model] | join(" ")' "$PI_PILOT_HOME/groups/app/cg1/group.json")"

role qa "models: opencode-go/kimi-k3, opencode-go/glm-5.3-flash"
"$PW" spawn qw --role implementer --model opencode-go/glm-5.3-flash --message hi >/dev/null 2>&1
"$PW" qa qw >/dev/null 2>&1
check "qa uses the list of the qa role" opencode-go/kimi-k3 "$(jq -r .model "$PI_PILOT_HOME/teams/app/qw/qa.json")"
role qa "models: opencode-go/kimi-k3"
"$PW" qa qw --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "qa --model beats the qa list" opencode-go/glm-5.3-flash "$(jq -r .model "$PI_PILOT_HOME/teams/app/qw/qa.json")"

echo "== write_summary suggests the next usable model of the list"
setlocal http://127.0.0.1:9/v1 http://up.test/v1
setpolicy </dev/null
mode quota402
role failover "models: opencode-go/glm-5.3-flash, github-copilot/gpt-5.3-codex"
"$PW" spawn fo1 --role failover --message hi >/dev/null 2>&1
sum=$(echo "$PI_PILOT_HOME/logs/app/fo1-"*.summary.md)
check "failover pick comes from the list" yes "$(truthy grep -qF 'Failover pick from role list: github-copilot/gpt-5.3-codex' "$sum")"
rm -f "$PI_PILOT_HOME/state/providers.json"
role failover_tier "models: opencode-go/glm-5.3-flash"
"$PW" spawn fo2 --role failover_tier --message hi >/dev/null 2>&1
sum=$(echo "$PI_PILOT_HOME/logs/app/fo2-"*.summary.md)
check "failover falls back to the tier when the list has none" yes "$(truthy grep -qF 'Failover pick for tier normal:' "$sum")"
# The list comes from the run file, not the role file: the role file changes during the turn.
rm -f "$PI_PILOT_HOME/state/providers.json"
role failover_meta "models: opencode-go/glm-5.3-flash, github-copilot/gpt-5.3-codex"
cat > "$B/script" <<SCRIPT
P="$PI_PILOT_HOME/roles/failover_meta.md"
grep -v '^models:' "\$P" > "\$P.tmp" && mv "\$P.tmp" "\$P"
echo '{"type":"message_end","message":{"role":"assistant","stopReason":"error","errorMessage":"402 Payment Required: monthly usage limit exceeded","content":[]}}'
SCRIPT
mode quota402_script
"$PW" spawn fo3 --role failover_meta --message hi >/dev/null 2>&1
sum=$(echo "$PI_PILOT_HOME/logs/app/fo3-"*.summary.md)
check "failover list survives a role file change" yes "$(truthy grep -qF 'Failover pick from role list: github-copilot/gpt-5.3-codex' "$sum")"
check "run file keeps the list" yes "$(truthy grep -q '^ROLE_MODELS=' "$PI_PILOT_HOME/logs/app/fo3-"*.meta)"
echo "== models inherited through extends"
mode success_nochanges
rm -f "$PI_PILOT_HOME/state/providers.json"
role base_l "models: opencode-go/kimi-k2.7-code, opencode-go/glm-5.3-flash"
role child_inherit "extends: base_l"
out=$("$PW" spawn xi1 --role child_inherit --message hi 2>&1); check "inherited list exits 0" 0 "$?"
check "inherited list is used" opencode-go/kimi-k2.7-code "$(model_of xi1)"
check "inherited list says role list" yes "$(truthy grep -qF 'role list, 1st choice' <<<"$out")"
role child_own "extends: base_l" "models: opencode-go/glm-5.3-flash"
"$PW" spawn xi2 --role child_own --message hi >/dev/null 2>&1
check "own list wins over the base list" opencode-go/glm-5.3-flash "$(model_of xi2)"
role child_empty "extends: base_l" "models:"
"$PW" spawn xi3 --role child_empty --message hi >/dev/null 2>&1
check "empty own models keeps the base list" opencode-go/kimi-k2.7-code "$(model_of xi3)"
role child_tier "extends: base_l" "tier: normal"
"$PW" spawn xi4 --role child_tier --message hi >/dev/null 2>&1
check "own tier does not drop the inherited list" opencode-go/kimi-k2.7-code "$(model_of xi4)"
role base_fo "models: opencode-go/glm-5.3-flash, github-copilot/gpt-5.3-codex"
role child_fo "extends: base_fo"
mode quota402
"$PW" spawn xi5 --role child_fo --message hi >/dev/null 2>&1
sum=$(echo "$PI_PILOT_HOME/logs/app/xi5-"*.summary.md)
check "failover after quota uses the inherited list" yes "$(truthy grep -qF 'Failover pick from role list: github-copilot/gpt-5.3-codex' "$sum")"
mode success_nochanges
rm -f "$PI_PILOT_HOME/state/providers.json"
role base_bad "models: gpt5"
role child_bad "extends: base_bad"
out=$("$PW" spawn xb1 --role child_bad --message hi 2>&1); check "wrong base list exits 65" 65 "$?"
check "wrong base list names the base file" yes "$(truthy grep -qF "role file $PI_PILOT_HOME/roles/base_bad.md" <<<"$out")"
check "wrong base list does not blame the child" no "$(truthy grep -qF "role file $PI_PILOT_HOME/roles/child_bad.md" <<<"$out")"
role base_yaml "models:" "- opencode-go/glm-5.3-flash"
role child_yaml "extends: base_yaml"
out=$("$PW" spawn xb2 --role child_yaml --message hi 2>&1); check "YAML list in base exits 65" 65 "$?"
check "YAML list in base names the base file" yes "$(truthy grep -qF "role file $PI_PILOT_HOME/roles/base_yaml.md" <<<"$out")"
role child_yaml_own "extends: base_l" "models:" "- opencode-go/glm-5.3-flash"
out=$("$PW" spawn xb3 --role child_yaml_own --message hi 2>&1); check "YAML list in own file exits 65" 65 "$?"
check "YAML list in own file names the own file" yes "$(truthy grep -qF "role file $PI_PILOT_HOME/roles/child_yaml_own.md" <<<"$out")"

mode success_nochanges

finish
