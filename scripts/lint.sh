#!/usr/bin/env bash
# Runs shellcheck on every shell script of the repository. Options and disabled rules: .shellcheckrc.
set -euo pipefail

cd "$(dirname "$0")/.."
command -v shellcheck >/dev/null || { echo "shellcheck is not installed: https://www.shellcheck.net" >&2; exit 1; }

files=()
while IFS= read -r file; do
  # Scripts without the .sh extension are found by their first line.
  case "$file" in
    *.sh) files+=("$file") ;;
    *) if head -n 1 "$file" | LC_ALL=C grep -aqE '^#!.*[/ ](ba)?sh( |$)'; then files+=("$file"); fi ;;
  esac
done < <(git ls-files)

shellcheck "${files[@]}"
echo "shellcheck: ${#files[@]} files, no warnings"
