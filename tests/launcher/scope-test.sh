#!/bin/bash
# The files a worker changed against "Allowed files" and "Forbidden files" of its task.
. "$(dirname "$0")/helper.sh"

M=(--model opencode-go/glm-5.3-flash)
WT="$PI_PILOT_HOME/worktrees/app"
n=0
mkdir -p src/deep "app/[id]" && echo a > src/a.ts && echo b > src/deep/b.ts && echo o > old.ts && echo l > lock.json
echo p > "app/[id]/page.tsx"
git add . && gitc commit -qm files

# task <allowed lines> [forbidden lines]: writes $WORK/scope.md
task() {
  { printf '# Task: t\n\n## Allowed files\n\n%s\n' "$1"; [ -z "${2:-}" ] || printf '\n## Forbidden files\n\n%s\n' "$2"; printf '\n## Constraints\n\n- `none/of/this.ts`\n'; } > "$WORK/scope.md"
}
# What the fake worker does in its worktree
does() { mode script; printf '%s\n' "$1" > "$B/script"; }
# Files reported by the last run, in one line
named() { printf '%s\n' "$out" | sed -n '/^## Contract violation (files/,/^The changes/s/^- `\([^`]*\)`: .*/\1/p' | tr '\n' ' ' | sed 's/ $//'; }
# one <name> <expected exit> <expected files> <worker script> <allowed> [forbidden]
one() {
  n=$((n + 1)); task "$5" "${6:-}"; does "$4"
  out=$("$PW" spawn "s$n" --task "$WORK/scope.md" "${M[@]}" 2>&1); check "$1: exit" "$2" "$?"
  check "$1: files" "$3" "$(named)"
}

echo "== scope: one turn"
one "allowed files" 0 "" 'echo x >> src/a.ts; echo n > src/new.ts' '- `src/a.ts`
- `src/new.ts` (create)'
one "modified outside" 3 "old.ts" 'echo x >> old.ts; echo x >> src/a.ts' '- `src/a.ts`'
check "work stays" yes "$(truthy grep -qx x "$WT/s$n/old.ts")"
check "reason" yes "$(truthy grep -qF -- '- `old.ts`: not in "Allowed files"' <<<"$out")"
check "wait gives the same code" 3 "$("$PW" wait "s$n" >/dev/null 2>&1; echo $?)"
one "new outside" 3 "extra.ts" 'echo x > extra.ts' '- `src/a.ts`'
one "new in a new folder, odd name" 3 "new dir/ñ x.ts" 'mkdir "new dir"; echo x > "new dir/ñ x.ts"' '- `src/a.ts`'
one "deleted outside" 3 "old.ts" 'rm old.ts' '- `src/a.ts`'
one "renamed: both names" 3 "moved.ts old.ts" 'git mv old.ts moved.ts' '- `src/a.ts`'
one "renamed: only the new name allowed" 3 "old.ts" 'git mv old.ts moved.ts' '- `moved.ts`'
one "renamed: both allowed" 0 "" 'git mv old.ts moved.ts' '- `old.ts` → `moved.ts`'
one "committed outside" 3 "old.ts" 'echo x >> old.ts; git -c user.name=t -c user.email=t@t commit -qam c' '- `src/a.ts`'
one "ignored file" 0 "" 'echo "tmp.log" > .gitignore; echo x > tmp.log' '- `.gitignore`'
one "forbidden wins" 3 "src/a.ts" 'echo x >> src/a.ts; echo x >> src/deep/b.ts' '- `src/**`' '- `src/a.ts` (owned by another worker)'
check "reason names the rule" yes "$(truthy grep -qF -- '- `src/a.ts`: in "Forbidden files" (`src/a.ts`)' <<<"$out")"
n=$((n + 1)); printf '# Task\n\n## Forbidden files\n\n- `lock.json`, other lockfiles\n' > "$WORK/f.md"; does 'echo x >> lock.json; echo x >> old.ts'
out=$("$PW" spawn "s$n" --task "$WORK/f.md" "${M[@]}" 2>&1); check "only a forbidden list: exit" 3 "$?"
check "only a forbidden list: files" lock.json "$(named)"

echo "== scope: how the lists are read"
one "* stays in one folder" 3 "src/deep/b.ts" 'echo x >> src/a.ts; echo x >> src/deep/b.ts' '- `src/*.ts`'
one "** goes deeper" 0 "" 'echo x >> src/a.ts; echo x >> src/deep/b.ts' '- `src/**/*.ts`'
one "folder covers its files" 0 "" 'echo x >> src/a.ts; echo x >> src/deep/b.ts' '- `src/`'
one "a name is not a prefix" 3 "src/a.tsx" 'echo x > src/a.tsx' '- `src/a.ts`'
one "a dot is a dot" 3 "src/aXts" 'echo x > src/aXts' '- `src/a.ts`'
one "brackets are literal" 0 "" 'echo x >> "app/[id]/page.tsx"' '- `app/[id]/page.tsx`'
one "alternatives" 3 "src/c.css" 'echo x > src/c.js; echo x > src/c.ts; echo x > src/c.css' '- `src/c.{js,ts}`'
one "several in one item" 0 "" 'echo x >> src/a.ts; echo x >> old.ts; echo x >> lock.json' '- `src/a.ts` (only the top), `old.ts` and `lock.json`'
one "a path in the explanation does not count" 3 "old.ts" 'echo x >> old.ts' '- `src/a.ts`: same as `old.ts`'
one "paths without backticks" 3 "lock.json" 'echo x >> src/a.ts; echo x >> old.ts; echo x >> lock.json' '- src/a.ts, old.ts
* ./src/deep/'
one "none" 3 "old.ts" 'echo x >> old.ts' '- NONE. Do not change `old.ts` or any other file.'
one "forbidden: everything else" 0 "" 'echo x >> src/a.ts' '- `src/a.ts`' '- Everything else
- `src/` except `src/a.ts`'
one "no readable path" 0 "" 'echo x >> old.ts' '- the files of the parser'
check "says that it did not check" yes "$(truthy grep -q '^## Files not checked' <<<"$out")"

echo "== scope: without lists"
does 'echo x >> old.ts; echo x > extra.ts'
out=$("$PW" spawn nolist --task "$WORK/task.md" "${M[@]}" 2>&1); check "task without lists exits 0" 0 "$?"
check "and says nothing" no "$(truthy grep -qE 'Contract violation|Files not checked' <<<"$out")"
"$PW" spawn nomsg --message "change it" "${M[@]}" >/dev/null 2>&1; check "--message exits 0" 0 "$?"

echo "== scope: failures keep their code"
task '- `src/a.ts`'; does 'echo x >> old.ts; exit 7'
out=$("$PW" spawn fail7 --task "$WORK/scope.md" "${M[@]}" 2>&1); check "pi exit code kept" 7 "$?"
check "and the file is named" old.ts "$(named)"

echo "== scope: later turns"
send() { out=$("$PW" send t1 "$@" 2>&1); code=$?; }
task '- `src/a.ts`'; does 'echo x >> src/a.ts'
"$PW" spawn t1 --task "$WORK/scope.md" "${M[@]}" >/dev/null 2>&1; check "turn 1 exits 0" 0 "$?"
does 'echo x >> old.ts'; send --message "go on"
check "the lists stay for a message: exit" 3 "$code"; check "the lists stay for a message: files" old.ts "$(named)"
mode success_nochanges; send --message "and now?"
check "reported until it is solved: exit" 3 "$code"; check "reported until it is solved: files" old.ts "$(named)"
does 'git checkout -q -- old.ts'; send --message "undo old.ts"
check "undone exits 0" 0 "$code"
task '- `src/deep/b.ts`' '- `src/a.ts`'; does 'echo x >> src/deep/b.ts'; send --file "$WORK/scope.md"
check "work of an earlier turn is not a violation of new lists" 0 "$code"
does 'echo x >> src/a.ts'; send --message "more"
check "but changing it again is: exit" 3 "$code"; check "but changing it again is: files" src/a.ts "$(named)"
task '- `src/**`'; mode success_nochanges; send --file "$WORK/scope.md"
check "a file with wider lists accepts it" 0 "$code"
does 'echo x >> old.ts'; send --message "x"; check "outside again exits 3" 3 "$code"
gitc -C "$WT/t1" commit -qam accepted; mode success_nochanges; send --message "x"
check "a commit accepts it" 0 "$code"

echo "== scope: interrupted turn"
task '- `src/a.ts`'; does 'echo x >> old.ts; touch "$FAKE_DIR/ready"; sleep 30'
"$PW" spawn int1 --task "$WORK/scope.md" "${M[@]}" >/dev/null 2>&1 &
i=0; while [ ! -e "$B/ready" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
kill -TERM "$(sed -n 1p "$(logs)/int1.pid")"; wait
mode success_nochanges; out=$("$PW" send int1 --message "go on" 2>&1); check "its files are reported later: exit" 3 "$?"
check "its files are reported later: files" old.ts "$(named)"

finish
