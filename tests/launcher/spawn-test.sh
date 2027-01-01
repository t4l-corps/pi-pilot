#!/bin/bash
# shellcheck disable=SC2086 # $T is a list of options
# shellcheck disable=SC2030,SC2031 # variables set for one subshell only
. "$(dirname "$0")/helper.sh"

echo "== exit code propagation and failure detection (foreground)"
for m in success:0 error0:3 exit7:7 garbage:0 nullcmd:0 length:3 tooluse:3 nosettle:3; do
  mode "${m%%:*}"; w="w-${m%%:*}"
  "$PW" spawn "$w" $T >/dev/null 2>&1
  check "fg ${m%%:*}" "${m#*:}" "$?"
  check "fg ${m%%:*} writes .exit" yes "$(truthy test -f "$(logs)/$w.exit")"
  "$PW" clean "$w" --force >/dev/null 2>&1
done
check "summary fences bash commands" yes "$(truthy grep -q '```bash' "$(logs)"/w-success-*.summary.md)"

echo "== tmpdir per worker"
mode success
expected_tmpdir="$PI_PILOT_HOME/tmp/app/tmpw"
"$PW" spawn tmpw $T >/dev/null 2>&1
check "tmpdir spawn exit 0" 0 "$?"
check "last-tmpdir matches private dir" "$expected_tmpdir" "$(cat "$B/last-tmpdir" 2>/dev/null)"
check "tmpdir directory exists" yes "$(truthy test -d "$expected_tmpdir")"
check "runtime note mentions tmpdir" yes "$(truthy grep -qF "$expected_tmpdir" "$B/last-pi-args")"
"$PW" clean tmpw --force >/dev/null 2>&1
check "clean removes tmpdir" no "$(truthy test -d "$expected_tmpdir")"

echo "== workers are isolated from the live state"
mkdir -p "$PI_PILOT_HOME/state"
printf 'tier\topencode-go/glm-5.3-flash\tmechanical\n' > "$PI_PILOT_HOME/models.conf"
echo keep > "$PI_PILOT_HOME/state/sentinel"
mode wipe
"$PW" spawn iso $T >/dev/null 2>&1; check "iso spawn exit 0" 0 "$?"
check "iso worker home is private" "$PI_PILOT_HOME/tmp/app/iso/pi-pilot-home" "$(sed -n 1p "$B/last-worker-env")"
check "iso live home announced" "$PI_PILOT_HOME" "$(sed -n 2p "$B/last-worker-env")"
check "iso worker repo announced" "$WORK/repos/app" "$(sed -n 3p "$B/last-worker-env")"
check "iso live policy survives" yes "$(truthy test -f "$PI_PILOT_HOME/models.conf")"
check "iso live state survives" keep "$(cat "$PI_PILOT_HOME/state/sentinel" 2>/dev/null)"
mode success
"$PW" send iso --message again >/dev/null 2>&1
check "iso send keeps private home" "$PI_PILOT_HOME/tmp/app/iso/pi-pilot-home" "$(sed -n 1p "$B/last-worker-env")"
"$PW" clean iso --force >/dev/null 2>&1
PI_PILOT_LIVE_HOME="$PI_PILOT_HOME" "$PW" models show >/dev/null 2>&1; check "iso live home refused" 65 "$?"
PI_PILOT_LIVE_HOME="$WORK" "$PW" models show >/dev/null 2>&1; check "iso other home allowed" 0 "$?"
PI_PILOT_WORKER_REPO="$WORK/repos/app" "$PW" spawn iso2 $T >/dev/null 2>&1; check "iso own repo refused" 65 "$?"
check "iso refusal creates no branch" no "$(truthy git rev-parse -q --verify refs/heads/agent/iso2)"
rm -f "$PI_PILOT_HOME/models.conf"; rm -rf "$PI_PILOT_HOME/state"

echo "== argument validation"
timeout_run 5 "$PW" spawn x --task >/dev/null 2>&1; check "spawn with missing option value" 64 "$?"
timeout_run 5 "$PW" clean x --repo >/dev/null 2>&1; check "clean with missing option value" 64 "$?"
"$PW" spawn inj $T --base --output=/tmp/x >/dev/null 2>&1; check "--base starting with '-'" 65 "$?"
"$PW" spawn ../x $T >/dev/null 2>&1; check "worker name with '..'" 65 "$?"
"$PW" spawn m --task "$WORK/task.md" --model opencode-go/muse-spark-1.3-contributor >/dev/null 2>&1; check "muse spark rejected" 65 "$?"
(cd "$WORK" && "$PW" spawn x $T >/dev/null 2>&1); check "outside a git repo" 65 "$?"

if command -v tmux >/dev/null 2>&1; then
  echo "== tmux mode"
  mode garbage_mid
  "$PW" spawn tm $T --tmux >/dev/null 2>&1; check "tmux spawn" 0 "$?"
  check "status lists tmux worker" yes "$(truthy sh -c "'$PW' status | grep -qE '^app +tm '")"
  timeout_run 60 "$PW" wait tm >/dev/null 2>&1; check "tmux wait exit code" 0 "$?"
  check "tmux log kept every event" 3 "$(grep -c tool_execution_start "$(logs)"/tm-*.jsonl)"
  "$PW" clean tm --force >/dev/null 2>&1
  check "tmux session removed" no "$(truthy tmux has-session -t "=pi-app-tm")"
else
  echo "== tmux mode (skipped: tmux not installed)"
fi

echo "== spawn/wait race"
mode success
( "$PW" spawn race $T >/dev/null 2>&1 & )
timeout_run 30 "$PW" wait race >/dev/null 2>&1; check "wait right after background spawn" 0 "$?"
"$PW" clean race --force >/dev/null 2>&1

echo "== stale PID is never killed"
mode success; "$PW" spawn st $T >/dev/null 2>&1
sleep 300 & victim=$!
rm -f "$(logs)/st.exit"; echo "$victim" > "$(logs)/st.pid"
touch -t 202001010000 "$(logs)"/st-*.meta
check "stale run reported as dead" dead "$("$PW" status | awk '$2=="st"{print $5}')"
"$PW" clean st --force >/dev/null 2>&1
check "unrelated process survives clean --force" yes "$(truthy kill -0 "$victim")"
kill "$victim" 2>/dev/null; wait "$victim" 2>/dev/null

echo "== signals on a foreground run"
mode sleep; "$PW" spawn sig $T >/dev/null 2>&1 & sp=$!
wait_line "$(logs)/sig.pid" 2; pipid=$(sed -n 2p "$(logs)/sig.pid")
check "pi process running before TERM" yes "$(truthy kill -0 "$pipid")"
kill -TERM "$sp"; wait "$sp"; check "runner exits 143 on TERM" 143 "$?"
check ".exit records 143" 143 "$(cat "$(logs)/sig.exit")"
sleep 0.5; check "pi terminated after TERM" no "$(truthy kill -0 "$pipid")"
"$PW" clean sig --force >/dev/null 2>&1

echo "== zero-data-retention policy"
mkrepo "$WORK/repos/acme-api"
(cd "$WORK/repos/acme-api" && "$PW" spawn z --task "$WORK/task.md" --model opencode-go/grok-4.7 >/dev/null 2>&1); check "ZDR repo by name substring" 65 "$?"
mkrepo "$WORK/repos/svc"
cd "$WORK/repos/svc" && git remote add origin git@github.com:example/Acme-Vault.git
"$PW" spawn z --task "$WORK/task.md" --model anthropic/claude-x >/dev/null 2>&1; check "ZDR repo by remote URL" 65 "$?"
mode success
"$PW" spawn z --task "$WORK/task.md" --model opencode-go/kimi-k2.7-code >/dev/null 2>&1; check "ZDR model allowed in ZDR repo" 0 "$?"
"$PW" clean z --force >/dev/null 2>&1

mkrepo "$WORK/repos/listed-app"
"$PW" models set zdr-repo Listed-App on >/dev/null 2>&1; check "zdr-repo set" 0 "$?"
(cd "$WORK/repos/listed-app" && "$PW" spawn z --task "$WORK/task.md" --model opencode-go/grok-4.7 >/dev/null 2>&1); check "zdr-repo rule protects the repo" 65 "$?"
"$PW" models set zdr-repo listed-app off >/dev/null 2>&1; check "zdr-repo off" 0 "$?"
check "zdr-repo rule removed" no "$(truthy grep -q '^zdr-repo' "$PI_PILOT_HOME/models.conf")"

echo "== extension providers"
# Still in the ZDR repo (remote Acme-Vault). copilot-auto exists only through an extension
# and borrows github-copilot's credentials; pi auth check does not know it.
echo 'export default function () {}' > "$WORK/ext.ts"
mkdir -p "$WORK/ext-dir"
echo not_ready > "$B/auth-copilot-auto"
"$PW" models set extension copilot-auto ext.ts >/dev/null 2>&1; check "extension path must be absolute" 64 "$?"
"$PW" models set extension copilot-auto "$WORK/ext.ts" github-copilot >/dev/null 2>&1; check "extension set" 0 "$?"
"$PW" spawn ex --task "$WORK/task.md" --model copilot-auto/auto >/dev/null 2>&1; check "extension model still needs ZDR in ZDR repo" 65 "$?"
"$PW" models set zdr copilot-auto/auto on >/dev/null 2>&1; check "zdr set" 0 "$?"
"$PW" spawn ex --task "$WORK/task.md" --model copilot-auto/auto >/dev/null 2>&1; check "extension model spawns with auth provider" 0 "$?"
check "extension passed with -e" yes "$(truthy grep -qF -- "--extension $WORK/ext.ts" "$B/last-pi-args")"
check "other extensions still disabled" yes "$(truthy grep -qF -- '--no-extensions' "$B/last-pi-args")"
"$PW" clean ex --force >/dev/null 2>&1
"$PW" spawn exts --task "$WORK/task.md" --model copilot-auto/auto \
  --extension npm:pi-web-access --extension "$WORK/ext-dir" --extension "$WORK/ext.ts" >/dev/null 2>&1
check "worker-specific extensions spawn" 0 "$?"
check "npm extension passed to Pi" yes "$(truthy grep -qF -- '--extension npm:pi-web-access' "$B/last-pi-args")"
check "directory extension passed to Pi" yes "$(truthy grep -qF -- "--extension $WORK/ext-dir" "$B/last-pi-args")"
check "provider extension deduplicated" 1 "$(grep -oF -- "--extension $WORK/ext.ts" "$B/last-pi-args" | wc -l | tr -d ' ')"
check "worker extensions keep defaults disabled" yes "$(truthy grep -qF -- '--no-extensions' "$B/last-pi-args")"
check "worker extension sources persisted as JSON array" yes "$(truthy jq -e --arg dir "$WORK/ext-dir" --arg file "$WORK/ext.ts" '.extensions == ["npm:pi-web-access", $dir, $file]' "$PI_PILOT_HOME/teams/svc/exts/teammate.json")"
"$PW" send exts --message "follow-up" >/dev/null 2>&1
check "send reuses worker extensions" 0 "$?"
check "send passes npm extension again" yes "$(truthy grep -qF -- '--extension npm:pi-web-access' "$B/last-pi-args")"
check "send passes directory extension again" yes "$(truthy grep -qF -- "--extension $WORK/ext-dir" "$B/last-pi-args")"
check "send deduplicates provider extension" 1 "$(grep -oF -- "--extension $WORK/ext.ts" "$B/last-pi-args" | wc -l | tr -d ' ')"
"$PW" clean exts --force >/dev/null 2>&1
"$PW" spawn badext --task "$WORK/task.md" --model opencode-go/kimi-k2.7-code --extension foo:bar >/dev/null 2>&1
check "invalid worker extension exits 64" 64 "$?"
check "invalid worker extension creates no worktree" no "$(truthy test -d "$PI_PILOT_HOME/worktrees/svc/badext")"
check "invalid worker extension creates no branch" no "$(truthy git show-ref --verify --quiet refs/heads/agent/badext)"
# An older installed clone (install.env) must not shadow this launcher's own library.
old="$WORK/old-clone"; mkdir -p "$old/lib"; echo 0.0.1 > "$old/VERSION"
echo 'models_conf_path() { :; }' > "$old/lib/pi-pilot-models.sh"
printf 'REPO_DIR=%s\nMODE=symlink\n' "$old" > "$PI_PILOT_HOME/install.env"
"$PW" spawn ox --task "$WORK/task.md" --model copilot-auto/auto >/dev/null 2>&1; check "own library wins over installed clone" 0 "$?"
rm -f "$PI_PILOT_HOME/install.env"; rm -rf "$old"
"$PW" clean ox --force >/dev/null 2>&1
"$PW" spawn nx --task "$WORK/task.md" --model opencode-go/kimi-k2.7-code >/dev/null 2>&1
check "extension not loaded for other providers" no "$(truthy sh -c 'grep -o -- "--extension [^ ]*" "$1" | grep -v pi-pilot-watchdog' _ "$B/last-pi-args")"
"$PW" clean nx --force >/dev/null 2>&1
mv "$WORK/ext.ts" "$WORK/ext.moved"
"$PW" spawn mx --task "$WORK/task.md" --model copilot-auto/auto >/dev/null 2>&1; check "missing extension file refused" 65 "$?"
mv "$WORK/ext.moved" "$WORK/ext.ts"
"$PW" models set extension copilot-auto none >/dev/null 2>&1
"$PW" spawn na --task "$WORK/task.md" --model copilot-auto/auto >/dev/null 2>&1; check "without the rule its own auth is checked" 65 "$?"
"$PW" models set zdr copilot-auto/auto off >/dev/null 2>&1
check "zdr rule removed" no "$(truthy grep -q '^zdr' "$PI_PILOT_HOME/models.conf")"
rm -f "$B/auth-copilot-auto"

echo "== env-configured local provider"
# llama.cpp is configured only through env vars: pi auth check answers provider_not_found.
echo not_ready > "$B/auth-llama.cpp"
echo provider_not_found > "$B/auth-reason-llama.cpp"
"$PW" spawn lc --task "$WORK/task.md" --model llama.cpp/ornith-1.0-9b >/dev/null 2>&1; check "local provider_not_found refused while not local" 65 "$?"
"$PW" models set local llama.cpp on >/dev/null 2>&1
"$PW" spawn lc --task "$WORK/task.md" --model llama.cpp/ornith-1.0-9b >/dev/null 2>&1; check "local provider_not_found spawns" 0 "$?"
"$PW" clean lc --force >/dev/null 2>&1
# The provider itself is a Pi built-in extension, which --no-extensions turns off.
"$PW" models set extension llama.cpp builtin: >/dev/null 2>&1; check "empty builtin source refused" 64 "$?"
"$PW" models set extension llama.cpp builtin:llama.cpp >/dev/null 2>&1; check "builtin extension source accepted" 0 "$?"
"$PW" spawn lcb --task "$WORK/task.md" --model llama.cpp/ornith-1.0-9b >/dev/null 2>&1; check "builtin extension provider spawns" 0 "$?"
check "builtin extension passed to Pi" yes "$(truthy grep -qF -- '--extension builtin:llama.cpp' "$B/last-pi-args")"
check "builtin extension keeps defaults disabled" yes "$(truthy grep -qF -- '--no-extensions' "$B/last-pi-args")"
"$PW" clean lcb --force >/dev/null 2>&1

echo "== worker extensions (every worker)"
"$PW" models set worker-extension relative.ts on >/dev/null 2>&1; check "worker-extension relative path refused" 64 "$?"
"$PW" models set worker-extension npm:pi-lens maybe >/dev/null 2>&1; check "worker-extension bad value refused" 64 "$?"
"$PW" models set worker-extension npm:pi-lens on >/dev/null 2>&1; check "worker-extension set" 0 "$?"
"$PW" models set worker-extension npm:pi-lens on >/dev/null 2>&1
check "worker-extension rule written once" 1 "$(grep -c '^worker-extension	npm:pi-lens$' "$PI_PILOT_HOME/models.conf")"
"$PW" spawn lcl --task "$WORK/task.md" --model llama.cpp/ornith-1.0-9b >/dev/null 2>&1; check "worker-extension local spawn" 0 "$?"
check "worker-extension passed on local" yes "$(truthy grep -qF -- '--extension npm:pi-lens' "$B/last-pi-args")"
check "pi-lens retains injections on local" yes "$(truthy grep -qF -- '--lens-retain-injections' "$B/last-pi-args")"
"$PW" clean lcl --force >/dev/null 2>&1
"$PW" spawn lcc --task "$WORK/task.md" --model opencode-go/glm-5.3-flash >/dev/null 2>&1; check "worker-extension cloud spawn" 0 "$?"
check "worker-extension passed on cloud" yes "$(truthy grep -qF -- '--extension npm:pi-lens' "$B/last-pi-args")"
check "pi-lens no retain flag on cloud" no "$(truthy grep -qF -- '--lens-retain-injections' "$B/last-pi-args")"
"$PW" clean lcc --force >/dev/null 2>&1
"$PW" spawn lcd --task "$WORK/task.md" --model opencode-go/glm-5.3-flash --extension npm:pi-lens >/dev/null 2>&1
check "worker-extension not duplicated by --extension" 1 "$(grep -o -- '--extension npm:pi-lens' "$B/last-pi-args" | wc -l | tr -d ' ')"
"$PW" clean lcd --force >/dev/null 2>&1
"$PW" models set worker-extension npm:pi-lens off >/dev/null 2>&1; check "worker-extension off" 0 "$?"
check "worker-extension rule removed" no "$(truthy grep -q '^worker-extension' "$PI_PILOT_HOME/models.conf")"
"$PW" spawn lco --task "$WORK/task.md" --model llama.cpp/ornith-1.0-9b >/dev/null 2>&1
check "no pi-lens after off" no "$(truthy grep -qF -- 'pi-lens' "$B/last-pi-args")"
"$PW" clean lco --force >/dev/null 2>&1
"$PW" models set extension llama.cpp none >/dev/null 2>&1
echo auth_failed > "$B/auth-reason-llama.cpp"
"$PW" spawn lc2 --task "$WORK/task.md" --model llama.cpp/ornith-1.0-9b >/dev/null 2>&1; check "local not_ready for another reason refused" 65 "$?"
"$PW" models set local llama.cpp off >/dev/null 2>&1
rm -f "$B/auth-llama.cpp" "$B/auth-reason-llama.cpp"

echo "== repo name collision"
mkrepo "$WORK/repos/other/app"
cd "$WORK/repos/other/app" || exit 1
"$PW" spawn col $T >/dev/null 2>&1; check "second repo with same name refused" 65 "$?"
check "no branch created on refusal" no "$(truthy git show-ref --verify --quiet refs/heads/agent/col)"

echo "== ZDR expiry dates"
mkrepo "$WORK/repos/zdr-test"
cd "$WORK/repos/zdr-test" || exit 1
env PI_PILOT_ZDR_REPOS="zdr-test" PI_PILOT_ZDR_MODELS="glm-5.3-flash@2000-01-01" "$PW" spawn exp --task "$WORK/task.md" --model opencode-go/glm-5.3-flash >/dev/null 2>"$WORK/exp.err"
check "expired ZDR entry rejected" 65 "$?"
check "expired stderr mentions expired" yes "$(truthy grep -q 'expired' "$WORK/exp.err")"
env PI_PILOT_ZDR_REPOS="zdr-test" PI_PILOT_ZDR_MODELS="glm-5.3-flash@2999-12-31" "$PW" spawn fut --task "$WORK/task.md" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "future ZDR entry allowed" 0 "$?"
"$PW" clean fut --force >/dev/null 2>&1
env PI_PILOT_ZDR_REPOS="zdr-test" PI_PILOT_ZDR_MODELS="glm-5.3-flash" "$PW" spawn nod --task "$WORK/task.md" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "dateless ZDR entry allowed" 0 "$?"
"$PW" clean nod --force >/dev/null 2>&1
mkrepo "$WORK/repos/safe"
cd "$WORK/repos/safe" || exit 1
env PI_PILOT_ZDR_REPOS="zdr-test" PI_PILOT_ZDR_MODELS="glm-5.3-flash@2000-01-01" "$PW" spawn unprot --task "$WORK/task.md" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "expired entry in unprotected repo allowed" 0 "$?"
"$PW" clean unprot --force >/dev/null 2>&1

echo "== read-only research tasks"
printf '\n\n# Research: test\nFind things\n' > "$WORK/research-task.md"
printf '# Task\nDo it\n' > "$WORK/change-task.md"
cd "$WORK/repos/app" || exit 1
mode research_modify
"$PW" spawn rv --task "$WORK/research-task.md" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "research run with changes exits 3" 3 "$?"
rsum=$(echo "$(logs)"/rv-*.summary.md)
check "research summary reports contract violation" yes "$(truthy grep -qi 'contract violation' "$rsum")"
"$PW" clean rv --force >/dev/null 2>&1
mode success_nochanges
"$PW" spawn rc --task "$WORK/research-task.md" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "research run with no changes exits 0" 0 "$?"
"$PW" clean rc --force >/dev/null 2>&1
mode success
"$PW" spawn cv --task "$WORK/change-task.md" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "change run with changes exits 0" 0 "$?"
csum=$(echo "$(logs)"/cv-*.summary.md)
check "change summary has no contract violation" no "$(truthy grep -qi 'contract violation' "$csum")"
"$PW" clean cv --force >/dev/null 2>&1
mode success_nochanges
env PI_PILOT_TOOLS="read,bash,edit,write,grep,find,ls" "$PW" spawn rt --task "$WORK/research-task.md" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "research run invoked" 0 "$?"
check "research tools restricted" yes "$(truthy grep -qE -- '--tools read,bash,grep,find,ls( |$)' "$B/last-pi-args")"
"$PW" clean rt --force >/dev/null 2>&1

echo "== auth failure hints"
cd "$WORK/repos/app" || exit 1
mode authexpired
"$PW" spawn ahe --task "$WORK/task.md" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "auth expired run exits 3" 3 "$?"
asum=$(echo "$(logs)"/ahe-*.summary.md)
check "auth expired summary has Credentials" yes "$(truthy grep -q 'Credentials:' "$asum")"
check "auth expired summary mentions expired" yes "$(truthy grep -q 'expired' "$asum")"
"$PW" clean ahe --force >/dev/null 2>&1
mode authinvalid
"$PW" spawn ahi --task "$WORK/task.md" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "auth invalid run exits 3" 3 "$?"
aisum=$(echo "$(logs)"/ahi-*.summary.md)
check "auth invalid summary has Credentials" yes "$(truthy grep -q 'Credentials:' "$aisum")"
check "auth invalid summary mentions invalid" yes "$(truthy grep -q 'invalid' "$aisum")"
"$PW" clean ahi --force >/dev/null 2>&1

echo "== state directory"
NH="$WORK/newhome"; mkdir -p "$NH"
check "default state dir" "$NH/.pi-pilot" "$(env -u PI_PILOT_HOME HOME="$NH" "$PW" _home)"
check "PI_PILOT_HOME honoured" "$WORK/otherhome" "$(PI_PILOT_HOME="$WORK/otherhome" "$PW" _home)"

echo "== worker contract without the skill"
mode success
contract_used() { # label; spawns and sends with HOME="$CH"
  (unset PI_PILOT_CONTRACT; HOME="$CH" "$2" spawn "$1" $T >/dev/null 2>&1); check "contract $1 spawn" 0 "$?"
  grep -oE -- '--append-system-prompt [^ ]*worker-contract.md' "$B/last-pi-args" | sed 's/.* //'
}
CH="$WORK/contract-home"; mkdir -p "$CH"
shipped="$REPO_DIR/skill/pi-pilot/worker-contract.md"
out=$(contract_used noskill "$PW"); check "no skill uses the shipped contract" "PASS contract noskill spawn
$shipped" "$out"
(unset PI_PILOT_CONTRACT; HOME="$CH" "$PW" send noskill --message "more" >/dev/null 2>&1); check "send without the skill" 0 "$?"
check "send uses the shipped contract" yes "$(truthy grep -qF -- "--append-system-prompt $shipped" "$B/last-pi-args")"
# A --copy install: the launcher is not in the clone, install.env says where the clone is.
mkdir -p "$CH/bin"; cp "$PW" "$CH/bin/pi-pilot"
saved_env=$(cat "$PI_PILOT_HOME/install.env" 2>/dev/null)
printf 'REPO_DIR=%s\n' "$REPO_DIR" > "$PI_PILOT_HOME/install.env"
out=$(contract_used copied "$CH/bin/pi-pilot"); check "copied launcher uses the shipped contract" "PASS contract copied spawn
$shipped" "$out"
if [ -n "$saved_env" ]; then printf '%s\n' "$saved_env" > "$PI_PILOT_HOME/install.env"; else rm -f "$PI_PILOT_HOME/install.env"; fi
mkdir -p "$CH/.claude/skills/pi-pilot"; cp "$shipped" "$CH/.claude/skills/pi-pilot/"
out=$(contract_used skill "$PW"); check "the installed skill comes first" "PASS contract skill spawn
$CH/.claude/skills/pi-pilot/worker-contract.md" "$out"
cp "$shipped" "$WORK/my-worker-contract.md"
(export PI_PILOT_CONTRACT="$WORK/my-worker-contract.md"; HOME="$CH" "$PW" spawn own $T >/dev/null 2>&1)
check "PI_PILOT_CONTRACT wins" yes "$(truthy grep -qF -- "--append-system-prompt $WORK/my-worker-contract.md" "$B/last-pi-args")"
(export PI_PILOT_CONTRACT="$WORK/nope.md"; "$PW" spawn nocontract $T >/dev/null 2>&1); check "a missing PI_PILOT_CONTRACT is an error" 65 "$?"
check "the contract names no orchestrator" no "$(truthy grep -qi 'claude' "$shipped")"
for w in noskill copied skill own; do "$PW" clean "$w" --force >/dev/null 2>&1; done

finish
