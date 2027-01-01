#!/usr/bin/env bash
# Tests for the convention validators (titles, branches, commit messages, PRs).
# Prints "pass=<n> fail=<m>" as its last line and exits 1 when m > 0.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
conventions="$(dirname "$here")/scripts/conventions"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
passes=0; fails=0

# expect <pass|fail> <name> <command...>
expect() {
  local want="$1" name="$2"
  shift 2
  if "$@" >/dev/null 2>&1; then got=pass; else got=fail; fi
  if [[ "$got" != "$want" ]]; then
    echo "FAIL: ${name}: want ${want}, got ${got}"
    fails=$((fails + 1))
  else
    passes=$((passes + 1))
  fi
}

title() { "$conventions/check-title.sh" "$1"; }
branch() { "$conventions/check-branch.sh" "$1"; }
msg() {
  printf '%b' "$1" >"$tmp/msg"
  "$conventions/check-commit-msg.sh" "$tmp/msg"
}
pr() { PR_BASE="$1" PR_HEAD="$2" PR_TITLE="${3:-}" PR_BODY="${4:-}" "$conventions/check-pr.sh"; }

# check_stderr_contains <name> <want> <command...>
# Runs the command, captures its stderr, and requires the want substring to be present.
check_stderr_contains() {
  local name="$1" want="$2"; shift 2
  local out=""
  out="$("$@" 2>&1 >/dev/null)"
  if [[ "$out" == *"$want"* ]]; then
    echo "PASS: ${name}"
    passes=$((passes + 1))
  else
    echo "FAIL: ${name}: stderr missing '$want' (was: ${out})"
    fails=$((fails + 1))
  fi
}

# check_stderr_absent <name> <want> <command...>
# Runs the command, captures its stderr, and requires the want substring to be absent.
check_stderr_absent() {
  local name="$1" want="$2"; shift 2
  local out=""
  out="$("$@" 2>&1 >/dev/null)"
  if [[ "$out" != *"$want"* ]]; then
    echo "PASS: ${name}"
    passes=$((passes + 1))
  else
    echo "FAIL: ${name}: stderr unexpectedly contained '$want' (was: ${out})"
    fails=$((fails + 1))
  fi
}

# --- Titles ---
expect pass "plain type" title "feat: add issue forms"
expect pass "scope" title "fix(models): reject stale sessions"
expect pass "breaking scope" title "feat(api)!: drop legacy routes"
expect pass "breaking no scope" title "refactor!: simplify modules"
expect pass "perf" title "perf(core): speed up queries"
expect pass "test" title "test(ui): cover modal"
expect pass "docs" title "docs: update readme"
expect pass "build" title "build: add cache step"
expect pass "ci" title "ci: fix flaky check"
expect pass "chore release" title "chore(main): release 0.11.1"
expect pass "72 chars" title "feat: $(printf 'a%.0s' {1..66})"
expect fail "73 chars" title "feat: $(printf 'a%.0s' {1..67})"
expect fail "empty" title ""
expect fail "no type" title "add issue forms"
expect fail "unknown type" title "feature: add issue forms"
expect fail "uppercase scope" title "feat(Models): add forms"
expect fail "uppercase desc" title "feat: Add forms"
expect pass "add models example" title "feat(models): rate models from connected accounts"
expect pass "feat scope breaking" title "feat(api)!: drop v0 routes"
expect pass "docs guide" title "docs: add guide"
expect pass "build step" title "build: fix cache step"
expect pass "ci job" title "ci: add lint job"
expect pass "chore bump" title "chore: bump deps"
expect pass "test cases" title "test: cover edge cases"
expect pass "revert undo" title "revert: undo last change"
expect fail "trailing period" title "feat: add forms."

# --- Branches ---
expect pass "main" branch main
expect pass "dev" branch dev
expect pass "release-please branches" branch "release-please--branches--main"
expect pass "release-please notes" branch "release-please--notes"
expect pass "release-please rebase" branch "release-please--rebase-main"
expect pass "feat issue" branch "feat/17-issue-workflow"
expect pass "fix issue" branch "fix/3-a"
expect pass "chore issue" branch "chore/5-cleanup"
expect pass "test issue" branch "test/99-add-cases"
expect pass "hotfix issue" branch "hotfix/20-fix-install"
expect pass "ci issue" branch "ci/42-flaky"
expect pass "build cache" branch "build/1-cache"
expect pass "docs notes" branch "docs/7-notes"
expect pass "perf opt" branch "perf/8-opt"
expect pass "refactor clean" branch "refactor/9-clean"
expect fail "leading zero" branch "feat/017-x"
expect fail "no issue" branch "feat/17"
expect fail "unknown type" branch "feature/17-x"
expect fail "uppercase" branch "feat/17-Issue"
expect fail "underscore" branch "feat/17-x_y"
expect fail "61 chars" branch "feat/1-$(printf 'a%.0s' {1..55})"

# --- Commit messages ---
expect pass "subject only" msg "feat: add issue forms\n"
expect pass "subject and body" msg "feat: add issue forms\n\nExplain the change and why it matters.\n"
expect pass "scissors diff ignored" msg "feat: add issue forms\n\n# ------------------------ >8 ------------------------\n$(printf 'x%.0s' {1..200})\n"
expect pass "comment line ignored" msg "feat: add issue forms\n# please enter the commit message\n"
expect pass "merge pr" msg "Merge pull request #1 from a/b\n"
expect pass "merge branch" msg "Merge branch 'dev'\n"
expect pass "revert" msg 'Revert "feat: add forms"\n'
expect pass "fixup" msg "fixup! feat: add forms\n"
expect pass "squash" msg "squash! feat: add forms\n"
expect pass "amend" msg "amend! feat: add forms\n"
expect pass "fixup with body" msg "fixup! feat: add forms\n\nMore context about the fix.\n"
# More than a pipe holds (64 KB): a command that stops reading early would break it.
long_body="$(printf 'a line of the body\\n%.0s' {1..8000})"
expect pass "very long body" msg "feat: add issue forms\n\n${long_body}"
expect fail "very long body, long lines" msg "feat: add issue forms\n\n$(printf 'x%.0s' {1..101})\n${long_body}$(printf 'x%.0s' {1..101})\n"
expect fail "no blank line" msg "feat: add issue forms\nbody right below\n"
expect fail "long body line" msg "feat: add issue forms\n\n$(printf 'x%.0s' {1..101})\n"
expect pass "long url body line" msg "fix: handle retries\n\nSee https://example.com/$(printf 'x%.0s' {1..120})\n"

# --- PRs ---
# Bodies are expanded to real newlines with printf '%b' (defined flat, no nesting).
body_good="$(printf '%b' 'Adds the issue forms and the checks.\n\nCloses #17')"
body_fixes="$(printf '%b' 'Adds the issue forms and the checks.\n\nFixes #17')"
body_resolves="$(printf '%b' 'Adds the issue forms and the checks.\n\nresolves #17')"
body_upperfix="$(printf '%b' 'Adds the issue forms and the checks.\n\nFIXES #17')"
body_nocloses="$(printf '%b' 'Adds the issue forms and the checks.\n\nMore text here to be long enough.')"
body_template="$(printf '%b' '## Summary\n<!-- what and why -->\n## Checklist\n- [ ] tests\n\nCloses #17')"
body_hotfix="$(printf '%b' 'Fixes the installer path.\n\nFixes #20')"
body_chore="$(printf '%b' 'Removes dead code.\n\nCloses #5')"
body_test="$(printf '%b' 'Adds more coverage.\n\nCloses #99')"
body_fix="$(printf '%b' 'Tidies the module.\n\nCloses #42')"
body_cat="$(printf '%b' 'Lists products.\n\nCloses #12')"
body_hotfix3="$(printf '%b' 'Stops the loop.\n\nCloses #3')"
body_other="$(printf '%b' 'Body here.\n\nCloses #17')"

expect pass "dev<-feat closes" pr dev feat/17-issue-workflow "feat(issue-forms): add issue forms" "$body_good"
expect pass "dev<-feat fixes" pr dev feat/17-issue-workflow "feat(issue-forms): add issue forms" "$body_fixes"
expect pass "dev<-feat resolves lc" pr dev feat/17-issue-workflow "feat(issue-forms): add issue forms" "$body_resolves"
expect pass "dev<-feat fixes upper" pr dev feat/17-issue-workflow "feat(issue-forms): add issue forms" "$body_upperfix"
expect pass "dev<-chore release" pr dev chore/5-cleanup "chore: cleanup" "$body_chore"
expect pass "dev<-hotfix" pr dev hotfix/20-fix-install "fix(installer): fix path" "$body_hotfix"
expect pass "dev<-test" pr dev test/99-add-cases "test: cover edge" "$body_test"
expect pass "dev<-fix" pr dev fix/42-refactor "fix(refactor): tidy" "$body_fix"
expect pass "dev<-feat 12" pr dev feat/12-catalog "feat(catalog): list products" "$body_cat"
expect pass "dev<-main empty" pr dev main "chore: sync dev with main" ""
expect pass "main<-dev empty" pr main dev "chore: merge dev into main" ""
expect pass "main<-release empty" pr main "release-please--branches--main" "chore(main): release 0.11.1" ""
expect pass "main<-hotfix good" pr main hotfix/20-fix-install "fix(installer): fix path" "$body_hotfix"
expect pass "main<-feat hotfix" pr main hotfix/3-login-loop "fix(identity): stop login loop" "$body_hotfix3"
expect fail "no closes" pr dev feat/17-issue-workflow "feat(issue-forms): add issue forms" "$body_nocloses"
expect fail "closes wrong issue" pr dev feat/17-issue-workflow "feat(issue-forms): add issue forms" "$(printf '%b' 'Adds the issue forms and the checks.\n\nCloses #18')"
expect fail "template too short" pr dev feat/17-issue-workflow "feat(issue-forms): add issue forms" "$body_template"
expect fail "main<-feat" pr main feat/17-x "feat(x): y" "$body_other"
expect fail "staging base" pr staging feat/17-x "feat(x): y" "$body_other"
expect fail "exempt bad title" pr dev dev "Merge dev" ""

# Description error messages (checked on stderr).
check_stderr_contains "no closes link" "link the issue with 'Closes #<issue>'" pr dev feat/17-issue-workflow "feat: add x" "Adds the issue forms and the checks for pull requests."
check_stderr_absent "no unbound variable" "unbound variable" pr dev feat/17-issue-workflow "feat: add x" "Adds the issue forms and the checks for pull requests."
check_stderr_contains "wrong issue" "implements #17 but the description closes #18" pr dev feat/17-issue-workflow "feat: add x" "$(printf '%b' 'Adds the issue forms and the checks.\n\nCloses #18')"

# close-issues.sh, with a gh that answers from files and logs the issues it closes.
mkdir "$tmp/bin"
cat >"$tmp/bin/gh" <<'SH'
#!/usr/bin/env bash
if [[ "$1" == issue ]]; then
  echo "$3" >>"$FAKE/closed"
  exit 0
fi
case "$2" in
  */pulls) file="$FAKE/pulls.json" ;;
  *) file="$FAKE/issue-${2##*/}.json" ;;
esac
[[ -f "$file" ]] || exit 1
jq -r "$4" "$file"
SH
chmod +x "$tmp/bin/gh"

# closes <name> <want> <exit> <pulls json>: want is the issues closed, separated by spaces.
closes() {
  local name="$1" want="$2" want_rc="$3" rc=0 got=""
  printf '%s' "$4" >"$tmp/pulls.json"
  : >"$tmp/closed"
  PATH="$tmp/bin:$PATH" FAKE="$tmp" REPO=o/r SHA=abc "$conventions/close-issues.sh" >/dev/null 2>&1 || rc=$?
  got="$(paste -sd ' ' - <"$tmp/closed")"
  if [[ "$got" == "$want" && "$rc" == "$want_rc" ]]; then
    passes=$((passes + 1))
  else
    echo "FAIL: ${name}: want '${want}' exit ${want_rc}, got '${got}' exit ${rc}"
    fails=$((fails + 1))
  fi
}
# pull <branch> [base] [merge commit] [merged at]
pull() {
  printf '{"number":9,"head":{"ref":"%s"},"base":{"ref":"%s"},"merge_commit_sha":"%s","merged_at":%s}' \
    "$1" "${2:-dev}" "${3:-abc}" "${4:-\"2027-01-01T00:00:00Z\"}"
}
echo '{"state":"open"}' >"$tmp/issue-17.json"
echo '{"state":"closed"}' >"$tmp/issue-18.json"
echo '{"state":"open","pull_request":{}}' >"$tmp/issue-19.json"

closes "closes the issue of the branch" "17" 0 "[$(pull feat/17-issue-workflow)]"
closes "leaves a closed issue" "" 0 "[$(pull fix/18-crash)]"
closes "leaves a pull request" "" 0 "[$(pull fix/19-crash)]"
closes "ignores a branch without an issue" "" 0 "[$(pull release-please--branches--main)]"
closes "ignores a merge into main" "" 0 "[$(pull feat/17-issue-workflow main)]"
closes "ignores an open pull request" "" 0 "[$(pull feat/17-issue-workflow dev abc null)]"
closes "ignores a merge of another commit" "" 0 "[$(pull feat/17-issue-workflow dev other)]"
closes "ignores a push without a pull request" "" 0 "[]"
closes "fails when the issue cannot be read" "" 1 "[$(pull feat/404-missing)]"

echo
echo "pass=$passes fail=$fails"
[ "$fails" -eq 0 ]
