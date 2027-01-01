# shellcheck shell=bash disable=SC2034 # the test files use these variables
# Shared setup of the launcher tests: bin/pi-pilot with a fake `pi` (no model calls, no cost).
# Everything runs in a throwaway directory with its own PI_PILOT_HOME; the real
# ~/.pi-pilot and Pi state are never touched. tmux runs on a private server (own socket
# dir) and git ignores the global/system config. tmux tests are skipped when tmux is missing.
#
# Source it first; call finish at the end.

set -u

REPO_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
PW="$REPO_DIR/bin/pi-pilot"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/pi-pilot-tests.XXXXXX")
WORK=$(cd "$WORK" && pwd -P)
B="$WORK/fakebin"
TMUX_DIR=$(mktemp -d /tmp/pwt.XXXXXX)  # short path: unix socket paths are length-limited
unset TMUX
export TMUX_TMPDIR="$TMUX_DIR"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
# Only ever targets the private socket, never the user's tmux server.
trap 'tmux -S "$TMUX_DIR/tmux-$(id -u)/default" kill-server 2>/dev/null; cd /; rm -rf "$WORK" "$TMUX_DIR"' EXIT

mkdir -p "$B" "$WORK/repos"
cp "$REPO_DIR/tests/fake-pi" "$B/pi"
chmod +x "$B/pi"
# Use the fixture models.dev.json and a small model list for all launcher tests;
# the models integration section below replaces models.txt with the full fixture.
export PI_PILOT_MODELS_DEV_URL="file://$REPO_DIR/tests/fixtures/models.dev.json"
cat > "$B/models.txt" <<'EOF'
opencode-go     glm-5.3-flash                1M       128K     yes       no
opencode-go     kimi-k2.7-code               256K     64K      yes       no
opencode-go     kimi-k3                      1M       1M       yes       no
EOF

# The suite may itself run inside a worker; do not inherit that worker's settings.
for v in $(env | sed -n 's/^\(PI_PILOT_[A-Z_]*\)=.*/\1/p'); do
  case "$v" in PI_PILOT_MODELS_DEV_URL) ;; *) unset "$v" ;; esac
done
export PI_PILOT_HOME="$WORK/home"
export PI_PILOT_ZDR_REPOS="acme-api acme-vault"
export PI_CODING_AGENT_DIR="$WORK/piagent"
export PI_PILOT_CONTRACT="$REPO_DIR/skill/pi-pilot/worker-contract.md"
export PATH="$B:$PATH"

pass=0; fail=0
check() { if [ "$2" = "$3" ]; then echo "PASS $1"; pass=$((pass + 1)); else echo "FAIL $1: expected '$2', got '$3'"; fail=$((fail + 1)); fi; }
truthy() { if "$@" >/dev/null 2>&1; then echo yes; else echo no; fi; }
mode() { echo "$1" > "$B/mode"; }
# Waits up to 10s for FILE to have a non-empty line N.
wait_line() { local i=0; while [ $i -lt 100 ]; do [ -n "$(sed -n "${2}p" "$1" 2>/dev/null)" ] && return 0; sleep 0.1; i=$((i + 1)); done; return 1; }
timeout_run() { local s="$1"; shift; perl -e 'alarm shift; exec @ARGV' "$s" "$@"; }
gitc() { git -c user.name=t -c user.email=t@t "$@"; }
mkrepo() { mkdir -p "$1" && (cd "$1" && git init -q -b main && echo x > README.md && git add . && gitc commit -qm init); }
logs() { echo "$PI_PILOT_HOME/logs/app"; }

printf '# Task\nDo it\n' > "$WORK/task.md"
T="--task $WORK/task.md --model opencode-go/glm-5.3-flash"
mkrepo "$WORK/repos/app"
cd "$WORK/repos/app" || exit 1

# Prints the totals and exits 1 when a check failed.
finish() {
  echo
  echo "pass=$pass fail=$fail"
  [ "$fail" -eq 0 ]
  exit
}
