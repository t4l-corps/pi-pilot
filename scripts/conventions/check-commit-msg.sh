#!/usr/bin/env bash
# Validates a whole commit message: subject (check-title.sh), blank second line, body width.
# Usage: check-commit-msg.sh <message-file>
set -euo pipefail

file="${1:?usage: check-commit-msg.sh <message-file>}"
here="$(dirname "$0")"
body_max=100

# Drop the diff that `git commit -v` appends and the comment lines git adds in the editor.
msg="$(sed '/^# -\{24\} >8 -\{24\}$/,$d' "$file" | grep -v '^#' || true)"
# No `| head` here: it stops reading early, and with pipefail the broken pipe ends the script.
subject="${msg%%$'\n'*}"

# Messages git writes itself.
case "$subject" in
  "Merge "* | "Revert \""* | "fixup! "* | "squash! "* | "amend! "*) exit 0 ;;
esac

"$here/check-title.sh" "$subject"

if [[ -n "$(printf '%s\n' "$msg" | sed -n 2p)" ]]; then
  echo "invalid commit message: leave a blank line between the subject and the body" >&2
  exit 1
fi

long="$(printf '%s\n' "$msg" | tail -n +3 | awk -v max="$body_max" '!found && length > max && !/https?:\/\// { print; found = 1 }')"
if [[ -n "$long" ]]; then
  echo "invalid commit message: wrap body lines at ${body_max} characters (lines with URLs are exempt):" >&2
  echo "  $long" >&2
  exit 1
fi
