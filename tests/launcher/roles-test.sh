#!/bin/bash
# shellcheck disable=SC2086 # $T is a list of options
. "$(dirname "$0")/helper.sh"

# Roles that extend another role: the base gives what the role does not set, and its body comes first.
ROLES="$PI_PILOT_HOME/roles"
mkdir -p "$ROLES"
BODY_IMPL="$WORK/implementer-body.md"
awk '/^---$/ && n < 2 { n++; next } n == 2' "$REPO_DIR/roles/implementer.md" > "$BODY_IMPL"
tj() { jq -r "$2" "$PI_PILOT_HOME/teams/app/$1/teammate.json"; }
mkrole() { cat > "$ROLES/$1.md"; }
body_of() { awk '/^---$/ && n < 2 { n++; next } n == 2' "$1"; }

echo "== roles: extends inherits what the role does not set"
mkrole mine <<'EOF2'
---
name: mine
description: Test role that builds on the implementer
extends: implementer
---
MINE-MARK
EOF2
mode success
"$PW" spawn m1 --role mine --message "do it" >/dev/null 2>&1; check "extends spawn exit 0" 0 "$?"
check "extends records the role" mine "$(tj m1 .role)"
check "extends inherits access" write "$(tj m1 .access)"
check "extends inherits prompt_mode" append "$(tj m1 .prompt_mode)"
check "extends inherits tools" yes "$(truthy grep -qE -- '--tools read,bash,edit,write,grep,find,ls( |$)' "$B/last-pi-args")"
{ cat "$BODY_IMPL"; echo; echo MINE-MARK; } > "$WORK/expect-m1.md"
check "extends prompt is base, empty line, own body" yes "$(truthy cmp -s "$WORK/expect-m1.md" "$PI_PILOT_HOME/teams/app/m1/system.md")"
printf 'EXTRA-TASK\n' > "$WORK/extra-m.md"
"$PW" spawn m2 --role mine --message hi --prompt-file "$WORK/extra-m.md" >/dev/null 2>&1
{ cat "$BODY_IMPL"; echo; echo MINE-MARK; echo; echo EXTRA-TASK; } > "$WORK/expect-m2.md"
check "extends then prompt-file" yes "$(truthy cmp -s "$WORK/expect-m2.md" "$PI_PILOT_HOME/teams/app/m2/system.md")"
"$PW" spawn i3 --role implementer --message hi >/dev/null 2>&1
check "role without extends keeps the exact body" yes "$(truthy cmp -s "$BODY_IMPL" "$PI_PILOT_HOME/teams/app/i3/system.md")"
check "extends model is the base tier model" "$(tj i3 .model)" "$(tj m1 .model)"

echo "== roles: the role's own values win, and empty values count as absent"
mkrole fullbase <<'EOF2'
---
name: fullbase
description: Base with every inheritable field
access: write
tools: read,bash,edit,write,grep,find,ls
tier: normal
prompt_mode: replace
thinking: high
---
BASE-MARK
EOF2
mkrole fullchild <<'EOF2'
---
name: fullchild
description: Child that sets nothing
extends: fullbase
---
CHILD-MARK
EOF2
"$PW" spawn f1 --role fullchild --message hi >/dev/null 2>&1; check "full inheritance exit 0" 0 "$?"
check "thinking inherited" yes "$(truthy grep -qF -- '--thinking high' "$B/last-pi-args")"
check "prompt_mode replace inherited" yes "$(truthy grep -qF -- '--system-prompt ' "$B/last-pi-args")"
check "replace inherited: prompt is base, empty line, own body" yes "$(truthy sh -c "printf 'BASE-MARK\n\nCHILD-MARK\n' | cmp -s - '$PI_PILOT_HOME/teams/app/f1/system.md'")"
mkrole fullover <<'EOF2'
---
name: fullover
description: Child that sets its own values
extends: fullbase
access: read
tools: read,grep,find,ls
tier: mechanical
prompt_mode: append
thinking: low
---
OVER-MARK
EOF2
mode success_nochanges
"$PW" spawn f2 --role fullover --message hi >/dev/null 2>&1; check "own values exit 0" 0 "$?"
check "own access wins" read "$(tj f2 .access)"
check "own prompt_mode wins" append "$(tj f2 .prompt_mode)"
check "own tools win" yes "$(truthy grep -qE -- '--tools read,grep,find,ls( |$)' "$B/last-pi-args")"
check "own thinking wins" yes "$(truthy grep -qF -- '--thinking low' "$B/last-pi-args")"
check "own prompt_mode append has no --system-prompt" no "$(truthy grep -qE -- '--system-prompt ' "$B/last-pi-args")"
mkrole emptyown <<'EOF2'
---
name: emptyown
description: Child with empty values
extends: implementer
tools:
tier:
---
EMPTY-MARK
EOF2
mode success
"$PW" spawn e2 --role emptyown --message hi >/dev/null 2>&1; check "empty own values exit 0" 0 "$?"
check "empty tools inherit the base tools" yes "$(truthy grep -qE -- '--tools read,bash,edit,write,grep,find,ls( |$)' "$B/last-pi-args")"
mkrole noext <<'EOF2'
---
name: noext
description: Empty extends is the same as no extends
extends:
tools: read,bash,grep,find,ls
access: read
tier: mechanical
---
NOEXT-MARK
EOF2
mode success_nochanges
"$PW" spawn n1 --role noext --message hi >/dev/null 2>&1; check "empty extends exit 0" 0 "$?"
check "empty extends: prompt is the own body only" yes "$(truthy sh -c "printf 'NOEXT-MARK\n' | cmp -s - '$PI_PILOT_HOME/teams/app/n1/system.md'")"
mkrole noext2 <<'EOF2'
---
name: noext2
description: A comment after an empty extends
extends:   # no base
tools: read,bash,grep,find,ls
access: read
tier: mechanical
---
NOEXT2-MARK
EOF2
"$PW" spawn n2 --role noext2 --message hi >/dev/null 2>&1; check "extends with only a comment exit 0" 0 "$?"
check "comment-only extends: prompt is the own body only" yes "$(truthy sh -c "printf 'NOEXT2-MARK\n' | cmp -s - '$PI_PILOT_HOME/teams/app/n2/system.md'")"
mkrole commented <<'EOF2'
---
name: commented
description: A trailing comment after the base name
extends: implementer   # the base role
---
COMMENTED-MARK
EOF2
"$PW" spawn c1 --role commented --message hi >/dev/null 2>&1; check "trailing comment exit 0" 0 "$?"
check "trailing comment: base is found and its tools are inherited" yes "$(truthy grep -qE -- '--tools read,bash,edit,write,grep,find,ls( |$)' "$B/last-pi-args")"
mkrole nobody <<'EOF2'
---
name: nobody
description: Child with an empty body
extends: implementer
---
EOF2
"$PW" spawn b1 --role nobody --message hi >/dev/null 2>&1; check "empty body exit 0" 0 "$?"
{ cat "$BODY_IMPL"; echo; } > "$WORK/expect-b1.md"
check "empty body: prompt is the base body and an empty line" yes "$(truthy cmp -s "$WORK/expect-b1.md" "$PI_PILOT_HOME/teams/app/b1/system.md")"

echo "== roles: errors happen before anything starts"
mkrole ghostchild <<'EOF2'
---
name: ghostchild
description: Extends a role that does not exist
extends: nosuchbase
---
GHOST-MARK
EOF2
rm -f "$B/last-pi-args"
"$PW" spawn e1 --role ghostchild --message hi >"$WORK/e1.out" 2>&1; check "unknown base exits 65" 65 "$?"
check "unknown base names the role file" yes "$(truthy grep -qF -- "$ROLES/ghostchild.md" "$WORK/e1.out")"
check "unknown base creates no worktree" no "$(truthy test -e "$PI_PILOT_HOME/worktrees/app/e1")"
check "unknown base creates no branch" no "$(truthy git -C "$WORK/repos/app" show-ref --verify -q refs/heads/agent/e1)"
check "unknown base creates no teammate" no "$(truthy test -e "$PI_PILOT_HOME/teams/app/e1")"
check "unknown base starts no pi" no "$(truthy test -e "$B/last-pi-args")"
mkrole selfish <<'EOF2'
---
name: selfish
description: Extends itself
extends: selfish
---
SELF-MARK
EOF2
"$PW" spawn e3 --role selfish --message hi >"$WORK/e3.out" 2>&1; check "self extends exits 65" 65 "$?"
check "self extends names the role file" yes "$(truthy grep -qF -- "$ROLES/selfish.md" "$WORK/e3.out")"
check "self extends creates no branch" no "$(truthy git -C "$WORK/repos/app" show-ref --verify -q refs/heads/agent/e3)"
mkrole mid <<'EOF2'
---
name: mid
description: One level of inheritance
extends: implementer
---
MID-MARK
EOF2
mkrole deep <<'EOF2'
---
name: deep
description: Two levels of inheritance
extends: mid
---
DEEP-MARK
EOF2
rm -f "$B/last-pi-args"
"$PW" spawn e4 --role deep --message hi >"$WORK/e4.out" 2>&1; check "two levels exit 65" 65 "$?"
check "two levels says one level" yes "$(truthy grep -qF -- "one level" "$WORK/e4.out")"
check "two levels names the role file" yes "$(truthy grep -qF -- "$ROLES/deep.md" "$WORK/e4.out")"
check "two levels starts no pi" no "$(truthy test -e "$B/last-pi-args")"
printf 'just text, no frontmatter\n' > "$ROLES/plainbase.md"
mkrole plainchild <<'EOF2'
---
name: plainchild
description: Extends a base without frontmatter
extends: plainbase
---
PLAIN-MARK
EOF2
"$PW" spawn e5 --role plainchild --message hi >"$WORK/e5.out" 2>&1; check "invalid base exits 65" 65 "$?"
check "invalid base names the base file" yes "$(truthy grep -qF -- "$ROLES/plainbase.md" "$WORK/e5.out")"
check "invalid base creates no branch" no "$(truthy git -C "$WORK/repos/app" show-ref --verify -q refs/heads/agent/e5)"

echo "== roles: access read cannot get edit or write, also by inheritance"
mkrole readown <<'EOF2'
---
name: readown
description: Read role that would inherit edit
access: read
extends: implementer
---
READOWN-MARK
EOF2
"$PW" spawn x1 --role readown --message hi >"$WORK/x1.out" 2>&1; check "read access with inherited edit exits 65" 65 "$?"
check "read access with inherited edit says to set tools" yes "$(truthy grep -qF -- "set 'tools'" "$WORK/x1.out")"
check "read access with inherited edit creates no branch" no "$(truthy git -C "$WORK/repos/app" show-ref --verify -q refs/heads/agent/x1)"
mkrole readfromr <<'EOF2'
---
name: readfromr
description: Extends a read role and adds edit
extends: researcher
tools: read,edit
---
READFROMR-MARK
EOF2
"$PW" spawn x2 --role readfromr --message hi >"$WORK/x2.out" 2>&1; check "inherited read access with edit exits 65" 65 "$?"
check "inherited read access says where it came from" yes "$(truthy grep -qF -- "inherited from 'researcher'" "$WORK/x2.out")"
check "inherited read access creates no branch" no "$(truthy git -C "$WORK/repos/app" show-ref --verify -q refs/heads/agent/x2)"
mkrole readok <<'EOF2'
---
name: readok
description: Extends a read role and keeps read tools
extends: researcher
tools: read,grep,find,ls
---
READOK-MARK
EOF2
mode success_nochanges
"$PW" spawn x3 --role readok --message hi >/dev/null 2>&1; check "read role with read tools exits 0" 0 "$?"
check "read role with read tools keeps read access" read "$(tj x3 .access)"
mkrole writeover <<'EOF2'
---
name: writeover
description: Extends a read role and becomes a write role
extends: researcher
access: write
tools: read,edit,write,grep,find,ls,bash
---
WRITEOVER-MARK
EOF2
mode success
"$PW" spawn x4 --role writeover --message hi >/dev/null 2>&1; check "own write access over read base exits 0" 0 "$?"
check "own write access is recorded" write "$(tj x4 .access)"

echo "== roles: the built-in backend, frontend and devops roles"
for r in backend frontend devops; do
  mode success
  "$PW" spawn "b-$r" --role "$r" --message hi >/dev/null 2>&1; check "$r spawns" 0 "$?"
  check "$r records the role" "$r" "$(tj "b-$r" .role)"
  check "$r inherits implementer access" write "$(tj "b-$r" .access)"
  check "$r inherits implementer tools" yes "$(truthy grep -qE -- '--tools read,bash,edit,write,grep,find,ls( |$)' "$B/last-pi-args")"
  # Not `cmp -n`: macOS does not have it.
  head -c "$(wc -c < "$BODY_IMPL" | tr -d ' ')" "$PI_PILOT_HOME/teams/app/b-$r/system.md" > "$WORK/prompt-start"
  check "$r prompt starts with the implementer body" yes "$(truthy cmp -s "$BODY_IMPL" "$WORK/prompt-start")"
  check "$r has a description" yes "$(truthy grep -q '^description: .' "$REPO_DIR/roles/$r.md")"
  check "$r extends implementer" yes "$(truthy grep -qx 'extends: implementer' "$REPO_DIR/roles/$r.md")"
  n=$(body_of "$REPO_DIR/roles/$r.md" | wc -l | tr -d ' ')
  check "$r own prompt is 4 to 8 lines" yes "$(truthy sh -c "[ $n -ge 4 ] && [ $n -le 8 ]")"
done

echo "== roles: a user role wins over the built-in one"
mkrole implementer <<'EOF2'
---
name: implementer
description: User override of the implementer
access: write
tools: read,bash,edit,write,grep,find,ls
tier: normal
---
USER-IMPL-MARK
EOF2
"$PW" spawn up1 --role backend --message hi >/dev/null 2>&1; check "backend over a user implementer exits 0" 0 "$?"
{ echo USER-IMPL-MARK; echo; body_of "$REPO_DIR/roles/backend.md"; } > "$WORK/expect-up1.md"
check "backend extends the user's implementer" yes "$(truthy cmp -s "$WORK/expect-up1.md" "$PI_PILOT_HOME/teams/app/up1/system.md")"
mkrole implementer <<'EOF2'
---
name: implementer
description: User role that extends its own name
extends: implementer
---
SELF-USER-MARK
EOF2
"$PW" spawn up2 --role implementer --message hi >"$WORK/up2.out" 2>&1; check "user role extending its own name exits 65" 65 "$?"
check "self-named user role says it cannot extend itself" yes "$(truthy grep -qF -- "cannot extend itself" "$WORK/up2.out")"
check "self-named user role names its file" yes "$(truthy grep -qF -- "$ROLES/implementer.md" "$WORK/up2.out")"
check "self-named user role creates no branch" no "$(truthy git -C "$WORK/repos/app" show-ref --verify -q refs/heads/agent/up2)"
rm -f "$ROLES/implementer.md"

echo "== roles: a teammate that extends a role keeps working"
mode success
"$PW" send m1 --message "again" >/dev/null 2>&1; check "send to an extends role exit 0" 0 "$?"
check "send keeps the inherited tools" yes "$(truthy grep -qE -- '--tools read,bash,edit,write,grep,find,ls( |$)' "$B/last-pi-args")"

echo "== roles: the run file records the tier the role ended with"
mkrole tierown <<'EOF2'
---
name: tierown
description: Sets its own tier over the implementer's
extends: implementer
tier: complex
---
TIEROWN-MARK
EOF2
mode success
"$PW" spawn t1 --role tierown --message hi --model opencode-go/glm-5.3-flash >/dev/null 2>&1; check "own tier exit 0" 0 "$?"
check "own tier wins over the base tier" yes "$(truthy grep -qx 'ROLE_TIER=complex' "$(logs)"/t1-*.meta)"
mkrole tierbase <<'EOF2'
---
name: tierbase
description: Inherits the mechanical tier of the researcher
extends: researcher
---
TIERBASE-MARK
EOF2
mode success_nochanges
"$PW" spawn t2 --role tierbase --message hi >/dev/null 2>&1; check "inherited mechanical tier exit 0" 0 "$?"
check "inherited tier is the base's, not normal" yes "$(truthy grep -qx 'ROLE_TIER=mechanical' "$(logs)"/t2-*.meta)"

echo "== roles: a failover pick uses the inherited tier"
mkrole qt <<'EOF2'
---
name: qt
description: Extends the implementer and gets its tier
extends: implementer
---
QT-MARK
EOF2
# A second provider, connected and with no budget limit, gives the failover something to pick once
# opencode-go is exhausted (the same setup as the failover checks of models-test.sh).
printf 'github-copilot  kimi-k3                      1M       1M       yes       no\n' >> "$B/models.txt"
echo ready > "$B/auth-github-copilot"
"$PW" models set budget github-copilot none >/dev/null 2>&1
mode quota402
"$PW" spawn q1 --role qt --message hi >/dev/null 2>&1
check "quota on an extends role exit 3" 3 "$?"
check "summary suggests a failover pick for the inherited tier" yes "$(truthy grep -q 'Failover pick for tier normal' "$(logs)"/q1-*.summary.md)"

finish
