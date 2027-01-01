#!/bin/bash
# The guide and AGENTS.md name only files, functions and links that exist.
set -u
cd "$(dirname "$0")/.." || exit 1

pass=0; fail=0
check() { if [ "$2" -eq 0 ]; then pass=$((pass + 1)); else echo "FAIL $1"; fail=$((fail + 1)); fi; }

docs="docs/internals.md AGENTS.md"
# shellcheck disable=SC2086 # a list of files
while IFS= read -r name; do
  case "$name" in
    *'()') grep -qE "^ *${name%??}\(\)" bin/pi-pilot lib/*.sh tests/launcher/helper.sh; check "function $name" "$?" ;;
    bin/*|lib/*|docs/*|roles/*|skill/*|scripts/*|extensions/*|tests/*|install.sh|get.sh|models.default.conf)
      [ "$name" = tests/launcher/hello-test.sh ] && continue # the example
      test -e "${name%% *}"; check "file $name" "$?" ;;
  esac
done < <(sed '/^ *```/,/^ *```/d' $docs | grep -oE '`[^`]+`' | tr -d '`' | sort -u)

for doc in $docs; do
  while IFS= read -r link; do
    test -e "$(dirname "$doc")/$link"; check "link $link in $doc" "$?"
  done < <(grep -oE '\]\([^)#:]+' "$doc" | cut -c3-)
done

# Each library and top folder with code is in the guide.
for name in lib/*.sh; do grep -qF "$name" docs/internals.md; check "$name is in the guide" "$?"; done

echo
echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
