#!/usr/bin/env bash
# Manual check of TUI keys that only a real terminal sends. It drives den in
# tmux with the echo provider and checks the event log.
#
# Usage: bash tool/tui-check.sh [path/to/den]
# Default binary: build/cli/<os>_<arch>/bundle/bin/den (run `dart build cli -t bin/den.dart`).
# Needs tmux 3.2 or later (for extended-keys).
set -euo pipefail

den=${1:-$(ls build/cli/*/bundle/bin/den 2>/dev/null | head -1)}
[[ -x $den ]] || { echo "no den binary: build it, or pass its path" >&2; exit 2; }
den=$(realpath "$den")

tmp=$(mktemp -d)
sock=den-tui-check-$$
trap 'tmux -L "$sock" kill-server 2>/dev/null || true; rm -rf "$tmp"' EXIT
failed=0

# start <extended-keys>: starts den in a new tmux server, waits for the prompt.
start() {
  tmux -L "$sock" kill-server 2>/dev/null || true
  rm -rf "$tmp/data" "$tmp/work"
  mkdir -p "$tmp/data" "$tmp/work"
  echo '[{"text": "ok"}]' >"$tmp/script.json"
  tmux -L "$sock" -f /dev/null new-session -d -x 100 -y 20 \
    "DEN_ECHO_SCRIPT='$tmp/script.json' '$den' --provider echo --data-dir '$tmp/data' --cwd '$tmp/work'"
  tmux -L "$sock" set -g extended-keys "$1"
  tmux -L "$sock" set -g extended-keys-format csi-u 2>/dev/null || true
  wait_for 'prompt, or /command'
}

# wait_for <text>: waits up to 5 s for the text on the tmux screen.
wait_for() {
  for _ in $(seq 50); do
    tmux -L "$sock" capture-pane -p | grep -qF "$1" && return
    sleep 0.1
  done
  echo "timeout: no '$1' on the screen" >&2
  tmux -L "$sock" capture-pane -p >&2
  exit 1
}

# check <name> <newline key>: types two lines split by the key, sends them and
# checks that the event log has one prompt with both lines.
check() {
  start "$1"
  tmux -L "$sock" send-keys -l 'line one'
  tmux -L "$sock" send-keys "$2"
  tmux -L "$sock" send-keys -l 'line two'
  sleep 0.3
  tmux -L "$sock" send-keys Enter
  sleep 1
  if grep -qF '"text":"line one\nline two"' "$tmp"/data/sessions/*; then
    echo "PASS: $2 adds a new line (extended-keys $1)"
  else
    echo "FAIL: $2 adds a new line (extended-keys $1)"
    tmux -L "$sock" capture-pane -p | grep -v '^\s*$'
    failed=1
  fi
}

check off C-j
check on S-Enter

# den turns off icrnl while it runs. Each way out must turn it back on.
tmux -L "$sock" kill-server 2>/dev/null || true
for quit in 'C-c C-c' C-d TERM; do
  sock=den-tui-check-$$-${quit// /}
  rm -f "$tmp/stty"
  tmux -L "$sock" -f /dev/null new-session -d -x 100 -y 20 "bash --norc"
  sleep 0.5
  tmux -L "$sock" send-keys "DEN_ECHO_SCRIPT='$tmp/script.json' '$den' --provider echo --data-dir '$tmp/data' --cwd '$tmp/work'" Enter
  wait_for 'prompt, or /command'
  if [[ $quit == TERM ]]; then
    pkill -TERM -f "^$den --provider echo --data-dir $tmp/data" || true
  else
    # One key per read: two keys in one read count as one key press.
    for key in $quit; do tmux -L "$sock" send-keys "$key"; sleep 0.3; done
  fi
  sleep 1.5
  tmux -L "$sock" send-keys "stty -a > '$tmp/stty.part'; mv '$tmp/stty.part' '$tmp/stty'" Enter
  for _ in $(seq 50); do [[ -f $tmp/stty ]] && break; sleep 0.1; done
  if [[ ! -f $tmp/stty ]] || grep -qw -- '-icrnl' "$tmp/stty" || ! grep -qw icrnl "$tmp/stty"; then
    echo "FAIL: the terminal has icrnl after $quit"
    failed=1
  else
    echo "PASS: the terminal has icrnl after $quit"
  fi
  tmux -L "$sock" kill-server 2>/dev/null || true
done
exit "$failed"
