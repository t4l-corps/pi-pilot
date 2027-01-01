#!/bin/bash
# shellcheck disable=SC2086 # $T is a list of options
. "$(dirname "$0")/helper.sh"

echo "== version"
out=$("$PW" version 2>&1); code=$?
check "version exit 0" 0 "$code"
check "version line" "pi-pilot $(tr -d ' \n' < "$REPO_DIR/VERSION") ($(git -C "$REPO_DIR" rev-parse --short HEAD))" "$(printf '%s\n' "$out" | head -n 1)"
lnk="$WORK/linkbin"; mkdir -p "$lnk"; ln -s "$PW" "$lnk/pi-pilot"
check "version via symlink" "$(printf '%s\n' "$out" | head -n 1)" "$("$lnk/pi-pilot" version 2>&1 | head -n 1)"
check "version with bad PI_PILOT_REPO_DIR exits 65" 65 "$(PI_PILOT_REPO_DIR="$WORK/nope" "$PW" version >/dev/null 2>&1; echo $?)"

echo "== self-update"
U="$WORK/upd"; mkdir -p "$U"
git init -q --bare -b main "$U/origin.git"
git clone -q "$U/origin.git" "$U/seed" 2>/dev/null
printf '#!/bin/sh\necho reinstalled > "$(dirname "$0")/.reinstalled"\n' > "$U/seed/install.sh"
chmod +x "$U/seed/install.sh"
release() { # version
  echo "$1" > "$U/seed/VERSION"
  gitc -C "$U/seed" add -A && gitc -C "$U/seed" commit -qm "chore: release $1" \
    && git -C "$U/seed" tag "v$1" && git -C "$U/seed" push -q origin main "v$1" 2>/dev/null
}
release 0.1.0
git clone -q "$U/origin.git" "$U/clone"
C="$U/clone"
upd() { PI_PILOT_REPO_DIR="$C" PI_PILOT_UPDATE_INTERVAL=0 "$PW" self-update "$@"; }
rm -rf "$PI_PILOT_HOME/state"

out=$(upd 2>&1); check "up to date exit 0" 0 "$?"
check "up to date message" yes "$(truthy grep -q 'up to date (0.1.0)' <<<"$out")"

release 0.2.0
out=$(upd --check 2>&1); check "check exit 0" 0 "$?"
check "check reports tag" yes "$(truthy grep -q 'update available: v0.2.0' <<<"$out")"
check "check applies nothing" 0.1.0 "$(cat "$C/VERSION")"

out=$(upd 2>&1); check "update exit 0" 0 "$?"
check "updated to 0.2.0" 0.2.0 "$(cat "$C/VERSION")"
check "update message" yes "$(truthy grep -q 'updated 0.1.0 → 0.2.0' <<<"$out")"
check "still on main" main "$(git -C "$C" symbolic-ref --short HEAD)"
check "version after update" "pi-pilot 0.2.0" "$(PI_PILOT_REPO_DIR="$C" "$PW" version | head -n 1 | sed 's/ (.*//')"

release 0.3.0
echo local >> "$C/install.sh"
upd >/dev/null 2>&1; check "dirty tree refused (65)" 65 "$?"
check "dirty tree untouched" 0.2.0 "$(cat "$C/VERSION")"
check "status recorded" yes "$(truthy grep -q 'v0.3.0' "$PI_PILOT_HOME/state/update-status")"
check "version shows pending update" yes "$(truthy grep -q 'not applied' <<<"$(PI_PILOT_REPO_DIR="$C" "$PW" version)")"
git -C "$C" checkout -q -- install.sh
# The notice is stale once the clone contains that release. Without the network: origin is gone.
mv "$U/origin.git" "$U/gone.git"
old=$(git -C "$C" rev-parse HEAD)
git -C "$C" fetch -q "$U/gone.git" tag v0.3.0 2>/dev/null
check "version shows a fetched release that is not applied" yes "$(truthy grep -q 'not applied' <<<"$(PI_PILOT_REPO_DIR="$C" "$PW" version)")"
git -C "$C" reset -q --hard v0.3.0
check "version hides the notice of an installed release" "pi-pilot 0.3.0 ($(git -C "$C" rev-parse --short HEAD))" "$(PI_PILOT_REPO_DIR="$C" "$PW" version 2>&1)"
git -C "$C" reset -q --hard "$old"
mv "$U/gone.git" "$U/origin.git"
touch "$C/untracked.txt"

git -C "$C" switch -q -c feature
upd >/dev/null 2>&1; check "other branch refused (65)" 65 "$?"
out=$(upd --auto 2>&1); check "auto other branch exit 0" 0 "$?"
check "auto other branch notice" yes "$(truthy grep -q 'is on feature' <<<"$out")"
check "auto notice not repeated" "" "$(upd --auto 2>&1)"
git -C "$C" switch -q -c dev
rm -f "$PI_PILOT_HOME/state/update-notice"
check "auto on dev is silent" "" "$(upd --auto 2>&1)"
git -C "$C" switch -q main

gitc -C "$C" commit -q --allow-empty -m "local"
upd >/dev/null 2>&1; check "diverged refused (65)" 65 "$?"
git -C "$C" reset -q --hard v0.2.0

out=$(upd 2>&1); check "update with untracked file" 0.3.0 "$(cat "$C/VERSION")"

release 0.4.0
printf 'REPO_DIR=%s\nMODE=copy\n' "$C" > "$PI_PILOT_HOME/install.env"
PI_PILOT_UPDATE_INTERVAL=0 "$PW" self-update >/dev/null 2>&1
check "copy mode updated" 0.4.0 "$(cat "$C/VERSION")"
check "copy mode re-ran install.sh" yes "$(truthy test -f "$C/.reinstalled")"
rm -f "$PI_PILOT_HOME/install.env" "$C/.reinstalled"

mkdir -p "$U/seed/scripts"
printf '#!/bin/sh\necho "$PI_PILOT_FROM_VERSION" > "$PI_PILOT_REPO_DIR/.post-update-ran"\n' > "$U/seed/scripts/post-update"
chmod +x "$U/seed/scripts/post-update"
release 0.5.0
out=$(upd 2>&1); check "post-update update exit 0" 0 "$?"
check "post-update ran with from-version" "0.4.0" "$(cat "$C/.post-update-ran" 2>/dev/null)"
rm -f "$C/.post-update-ran"
printf '#!/bin/sh\nexit 1\n' > "$U/seed/scripts/post-update"
release 0.6.0
out=$(upd 2>&1); check "failing post-update exits 65" 65 "$?"
check "failing post-update still updated" 0.6.0 "$(cat "$C/VERSION")"
check "failing post-update message" yes "$(truthy grep -q 'post-update step failed' <<<"$out")"
out=$(upd --auto 2>&1); check "auto after failing post-update exit 0" 0 "$?"

git -C "$C" remote set-url origin "$U/missing.git"
rm -rf "$PI_PILOT_HOME/state"
upd >/dev/null 2>&1; check "unreachable origin refused (65)" 65 "$?"
out=$(upd --auto 2>&1); check "auto unreachable exit 0" 0 "$?"
check "auto unreachable notice" yes "$(truthy grep -q 'cannot reach origin' <<<"$out")"

rm -rf "$PI_PILOT_HOME/state"
PI_PILOT_REPO_DIR="$C" "$PW" self-update --auto >/dev/null 2>&1
rm -f "$PI_PILOT_HOME/state/update-notice"
check "throttled second auto run is silent" "" "$(PI_PILOT_REPO_DIR="$C" "$PW" self-update --auto 2>&1)"

rm -rf "$PI_PILOT_HOME/state"
check "AUTO_UPDATE=0 silent" "" "$(PI_PILOT_AUTO_UPDATE=0 upd --auto 2>&1)"
check "AUTO_UPDATE=0 no stamp" no "$(truthy test -f "$PI_PILOT_HOME/state/update-check")"
git -C "$C" remote set-url origin "$U/origin.git"

echo "== update / pin / unpin"
rm -rf "$PI_PILOT_HOME/state"
pp() { PI_PILOT_REPO_DIR="$C" PI_PILOT_UPDATE_INTERVAL=0 "$PW" "$@"; }
ver() { cat "$C/VERSION"; }
posts() { wc -l < "$C/.posts" 2>/dev/null | tr -d ' '; }
mkdir -p "$U/seed/bin"
printf '#!/bin/sh\ncmd_unpin() {\n:\n}\n' > "$U/seed/bin/pi-pilot"
printf '#!/bin/sh\necho ran >> "$PI_PILOT_REPO_DIR/.posts"\n' > "$U/seed/scripts/post-update"
release 0.7.0
release 0.8.0

out=$(pp update --check 2>&1); check "update --check exit 0" 0 "$?"
check "update --check reports tag" yes "$(truthy grep -q 'update available: v0.8.0 (run' <<<"$out")"
check "update --check applies nothing" 0.6.0 "$(ver)"

out=$(pp update 2>&1); check "update exit 0" 0 "$?"
check "updated to 0.8.0" 0.8.0 "$(ver)"
out=$(pp update 2>&1); check "update again exit 0" 0 "$?"
check "up to date message" yes "$(truthy grep -q 'up to date' <<<"$out")"

pp pin 1.2 >/dev/null 2>&1; check "pin 1.2 exits 64" 64 "$?"
pp pin abc >/dev/null 2>&1; check "pin abc exits 64" 64 "$?"
pp pin 0.7.0 0.8.0 >/dev/null 2>&1; check "pin two versions exits 64" 64 "$?"
pp pin "" >/dev/null 2>&1; check "pin empty exits 64" 64 "$?"
pp unpin x >/dev/null 2>&1; check "unpin with arg exits 64" 64 "$?"

out=$(pp pin 9.9.9 2>&1); check "pin 9.9.9 exits 65" 65 "$?"
check "pin 9.9.9 no release" yes "$(truthy grep -q 'no release v9.9.9' <<<"$out")"
out=$(pp pin 0.2.0 2>&1); check "pin 0.2.0 exits 65" 65 "$?"
check "pin 0.2.0 no launcher" yes "$(truthy grep -q 'no pi-pilot launcher' <<<"$out")"
check "branch still main" main "$(git -C "$C" symbolic-ref --short HEAD)"
check "VERSION still 0.8.0" 0.8.0 "$(ver)"

echo x >> "$C/install.sh"
pp pin 0.7.0 >/dev/null 2>&1; check "pin dirty exits 65" 65 "$?"
check "VERSION still 0.8.0" 0.8.0 "$(ver)"
git -C "$C" checkout -q -- install.sh

git -C "$C" switch -q -c topic
pp pin 0.7.0 >/dev/null 2>&1; check "pin on topic exits 65" 65 "$?"
git -C "$C" switch -q main
git -C "$C" branch -D topic

out=$(pp unpin 2>&1); check "unpin not pinned exit 0" 0 "$?"
check "unpin not pinned message" yes "$(truthy grep -q 'not pinned' <<<"$out")"

rm -f "$C/.posts"
out=$(pp pin v0.7.0 2>&1); check "pin v0.7.0 exit 0" 0 "$?"
check "pinned to v0.7.0" yes "$(truthy grep -q 'pinned to v0.7.0' <<<"$out")"
check "VERSION 0.7.0" 0.7.0 "$(ver)"
check "HEAD detached" no "$(truthy git -C "$C" symbolic-ref -q HEAD)"
check "posts is 1" 1 "$(posts)"

out=$(pp pin 0.7.0 2>&1); check "pin already pinned exit 0" 0 "$?"
check "already pinned message" yes "$(truthy grep -q 'already pinned' <<<"$out")"
check "posts still 1" 1 "$(posts)"

out=$(pp update --check 2>&1); check "update --check pinned exit 0" 0 "$?"
check "update --check pinned message" yes "$(truthy grep -q 'pinned to v0.7.0' <<<"$out")"
pp update >/dev/null 2>&1; check "update pinned exits 65" 65 "$?"
check "VERSION still 0.7.0" 0.7.0 "$(ver)"

git -C "$C" remote set-url origin "$U/missing.git"
out=$(pp self-update --auto 2>&1); check "auto pinned unreachable exit 0" 0 "$?"
check "auto pinned unreachable silent" "" "$out"
out=$(pp pin 0.8.0 2>&1); check "pin 0.8.0 while pinned exit 0" 0 "$?"
check "VERSION 0.8.0" 0.8.0 "$(ver)"
git -C "$C" remote set-url origin "$U/origin.git"

echo x >> "$C/install.sh"
pp unpin >/dev/null 2>&1; check "unpin dirty exits 65" 65 "$?"
check "HEAD still detached" no "$(truthy git -C "$C" symbolic-ref -q HEAD)"
git -C "$C" checkout -q -- install.sh

pp pin 0.7.0 >/dev/null 2>&1
release 0.9.0
rm -f "$C/.posts"
out=$(pp unpin 2>&1); check "unpin exit 0" 0 "$?"
check "unpin message" yes "$(truthy grep -q 'unpinned from v0.7.0; now on 0.9.0' <<<"$out")"
check "branch main" main "$(git -C "$C" symbolic-ref --short HEAD)"
check "VERSION 0.9.0" 0.9.0 "$(ver)"
check "posts is 1" 1 "$(posts)"

out=$(pp pin 2>&1); check "pin no arg exit 0" 0 "$?"
check "pinned to v0.9.0" yes "$(truthy grep -q 'pinned to v0.9.0' <<<"$out")"
out=$(pp update 2>&1); check "update pinned latest exit 0" 0 "$?"
check "up to date" yes "$(truthy grep -q 'up to date' <<<"$out")"

git -C "$C" remote set-url origin "$U/missing.git"
out=$(pp unpin 2>&1); check "unpin unreachable exit 65" 65 "$?"
check "unpin unreachable message" yes "$(truthy grep -q 'cannot reach origin' <<<"$out")"
check "branch main" main "$(git -C "$C" symbolic-ref --short HEAD)"
git -C "$C" remote set-url origin "$U/origin.git"

rm -rf "$PI_PILOT_HOME/state"; rm -f "$C/.posts"

echo "== hook session-start"
mkdir -p "$WORK/notgit"
hook() { printf '{"cwd":"%s"}' "$1" | PI_PILOT_REPO_DIR="$C" "$PW" hook session-start; }
out=$(PI_PILOT_AUTO_UPDATE=0 hook "$C"); check "hook exit 0" 0 "$?"
check "hook event name" SessionStart "$(jq -r .hookSpecificOutput.hookEventName <<<"$out" 2>/dev/null)"
check "hook reminder" yes "$(truthy grep -q 'Default: delegate' <<<"$(jq -r .hookSpecificOutput.additionalContext <<<"$out")")"
check "hook reminder has version" yes "$(truthy grep -q "pi-pilot v$(cat "$C/VERSION") is installed" <<<"$out")"
check "hook outside git silent" "" "$(PI_PILOT_AUTO_UPDATE=0 hook "$WORK/notgit")"

git -C "$C" remote set-url origin "$U/missing.git"
rm -rf "$PI_PILOT_HOME/state"
out=$(PI_PILOT_UPDATE_INTERVAL=0 hook "$WORK/notgit")
check "hook outside git reports update problem" yes "$(truthy grep -q 'cannot reach origin' <<<"$(jq -r .hookSpecificOutput.additionalContext <<<"$out")")"
check "hook outside git has no reminder" no "$(truthy grep -q 'Default: delegate' <<<"$out")"
git -C "$C" remote set-url origin "$U/origin.git"

out=$(printf 'not json' | PI_PILOT_REPO_DIR="$WORK/nope" PI_PILOT_AUTO_UPDATE=0 "$PW" hook session-start); check "hook bad input exit 0" 0 "$?"
check "hook bad input valid or empty" yes "$( [ -z "$out" ] || jq -e . <<<"$out" >/dev/null 2>&1 && echo yes || echo no)"
(cd "$C" && PI_PILOT_AUTO_UPDATE=0 PI_PILOT_REPO_DIR="$C" "$PW" hook session-start </dev/null) >"$WORK/hook-pwd.out"
check "hook falls back to PWD" yes "$(truthy grep -q 'Default: delegate' "$WORK/hook-pwd.out")"

printf 'NOTE-XYZ' > "$PI_PILOT_HOME/notes.md"
out=$(PI_PILOT_AUTO_UPDATE=0 hook "$C")
check "hook local notes header" yes "$(truthy grep -q 'pi-pilot local notes (' <<<"$(jq -r .hookSpecificOutput.additionalContext <<<"$out")")"
check "hook local notes content" yes "$(truthy grep -q 'NOTE-XYZ' <<<"$(jq -r .hookSpecificOutput.additionalContext <<<"$out")")"
rm -f "$PI_PILOT_HOME/notes.md"
out=$(PI_PILOT_AUTO_UPDATE=0 hook "$C")
check "hook no local notes" no "$(truthy grep -q 'pi-pilot local notes' <<<"$(jq -r .hookSpecificOutput.additionalContext <<<"$out")")"
yes | head -c 5000 > "$PI_PILOT_HOME/notes.md"
out=$(PI_PILOT_AUTO_UPDATE=0 hook "$C")
check "hook truncated notes" yes "$(truthy grep -q '(truncated:' <<<"$(jq -r .hookSpecificOutput.additionalContext <<<"$out")")"
rm -f "$PI_PILOT_HOME/notes.md"

finish
