#!/usr/bin/env bash
# Manual check of TUI input that only a real terminal sends (Shift+Enter,
# Ctrl+J, mouse clicks, the wheel), of the keys of lists, and of the tty restore on exit. It drives den in tmux
# with the echo provider and checks the screen and the event log.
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

# start <extended-keys> [echo script]: starts den in a new tmux server, waits
# for the prompt.
start() {
  tmux -L "$sock" kill-server 2>/dev/null || true
  rm -rf "$tmp/data" "$tmp/work"
  mkdir -p "$tmp/data" "$tmp/work"
  local script='[{"text": "ok"}]'
  printf '%s' "${2:-$script}" >"$tmp/script.json"
  tmux -L "$sock" -f /dev/null new-session -d -x 100 -y 20 \
    "DEN_ECHO_SCRIPT='$tmp/script.json' '$den' --provider echo --data-dir '$tmp/data' --cwd '$tmp/work'"
  tmux -L "$sock" set -g extended-keys "$1"
  tmux -L "$sock" set -g extended-keys-format csi-u 2>/dev/null || true
  wait_for 'echo • medium'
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

# Text and Enter in one burst send the prompt, as after a paste (#62).
start off
tmux -L "$sock" send-keys 'burst' Enter
sleep 1
if grep -qF '"text":"burst"' "$tmp"/data/sessions/*; then
  echo "PASS: text and Enter in one burst send the prompt"
else
  echo "FAIL: text and Enter in one burst send the prompt"
  tmux -L "$sock" capture-pane -p | grep -v '^\s*$'
  failed=1
fi

screen() { tmux -L "$sock" capture-pane -p; }

# absent <text>: fails when the text is on the screen.
absent() {
  if screen | grep -qF -- "$1"; then
    echo "FAIL: '$1' still on the screen"
    screen
    exit 1
  fi
}

# click <text>: left click on the first match of the text (SGR mouse, 1-based).
click() {
  local row col
  row=$(screen | grep -nF -- "$1" | head -1 | cut -d: -f1)
  col=$(screen | sed -n "${row}p" | awk -v t="$1" '{print index($0, t)}')
  tmux -L "$sock" send-keys -l $'\e[<0;'"$col;$row"'M'$'\e[<0;'"$col;$row"'m'
  sleep 0.2
}

# A click opens and closes a tool group and a call (#46).
start off '[{"tool_calls":[{"id":"c1","name":"read","input":{"path":"a.txt"}},{"id":"c2","name":"nope","input":{}}]},{"text":"Done."}]'
echo alpha >"$tmp/work/a.txt"
tmux -L "$sock" send-keys -l go
sleep 0.3
tmux -L "$sock" send-keys Enter
wait_for 'Done.'
wait_for 'Read 1 file, called 1 tool'
wait_for 'unknown tool "nope"' # a failed call shows in a closed group
absent 'read a.txt'
click 'Read 1 file, called 1 tool'
wait_for 'read a.txt'
absent 'alpha'
click 'read a.txt'
wait_for 'alpha'
click 'read a.txt'
absent 'alpha'
click 'Read 1 file, called 1 tool'
absent 'read a.txt'
echo "PASS: a click opens and closes a tool group and a call"

# Up shows the previous prompt, also after a restart in the same directory (#43).
start off '[{"text":"one"},{"text":"two"}]'
tmux -L "$sock" send-keys -l 'remember me'
sleep 0.3
tmux -L "$sock" send-keys Enter
wait_for 'one'
tmux -L "$sock" kill-server 2>/dev/null || true
tmux -L "$sock" -f /dev/null new-session -d -x 100 -y 20 \
  "DEN_ECHO_SCRIPT='$tmp/script.json' '$den' --provider echo --data-dir '$tmp/data' --cwd '$tmp/work'"
wait_for 'echo • medium'
tmux -L "$sock" send-keys Up
wait_for 'remember me'
tmux -L "$sock" send-keys Down
sleep 0.3
absent 'remember me'
echo "PASS: up shows the prompt of the last run; down goes back to the draft"

# A / opens the command popup; Tab completes the marked name (#44, #69).
start off
tmux -L "$sock" send-keys -l '/n'
sleep 0.3
wait_for '→ name'
tmux -L "$sock" send-keys Down
wait_for '→ new'
tmux -L "$sock" send-keys Tab
wait_for '/new'
absent '→'
tmux -L "$sock" send-keys C-c # else the next den restores it as a draft
wait_for '/ for commands'
echo "PASS: the command popup opens, moves and completes"

# The keys of a list: Enter and Ctrl+X in /jobs, and Ctrl+R in /mcp.
start off '[{"tool_calls":[{"id":"j1","name":"bash","input":{"command":"echo one-is-up; sleep 60","background":true}},{"id":"j2","name":"bash","input":{"command":"while [ ! -e go ]; do sleep 0.1; done","background":true}}]},{"text":"Started."},{"text":"Noted."}]'
tmux -L "$sock" send-keys -l go
sleep 0.3
tmux -L "$sock" send-keys Enter
wait_for 'Started.'
tmux -L "$sock" send-keys -l /jobs
sleep 0.3
tmux -L "$sock" send-keys Enter
wait_for 'enter output · ctrl+x stop · esc closes'
wait_for '› ⚙ 1: echo'
tmux -L "$sock" send-keys Enter
wait_for '[job 1 still runs'
tmux -L "$sock" send-keys C-x
wait_for 'stopped'
tmux -L "$sock" send-keys C-x
wait_for 'job 1 is over'
touch "$tmp/work/go"
wait_for '✓ 2: while'
tmux -L "$sock" send-keys -l while
wait_for '› ✓ 2: while'
absent '1: echo'
tmux -L "$sock" send-keys Escape
sleep 0.3
absent 'type to filter'
echo '{"mcpServers": {"gone": {"command": "no-such-program-here"}}}' >"$tmp/data/mcp.json"
tmux -L "$sock" send-keys -l /reload
sleep 0.3
tmux -L "$sock" send-keys Enter
wait_for 'Reloaded'
tmux -L "$sock" send-keys -l /mcp
sleep 0.3
tmux -L "$sock" send-keys Enter
wait_for '› ✗ gone: '
tmux -L "$sock" send-keys C-r
wait_for 'gone: failed'
tmux -L "$sock" send-keys Enter
wait_for '› ○ gone'
echo "PASS: the keys of /jobs and /mcp run their actions, and the list follows"

# After a scroll up a label shows; Ctrl+End goes back to the end (#70).
lines=$(printf 'line %s\\n\\n' $(seq 30))
start off "[{\"text\":\"${lines}the end\"}]"
tmux -L "$sock" send-keys -l go
sleep 0.3
tmux -L "$sock" send-keys Enter
wait_for 'the end'
tmux -L "$sock" send-keys PageUp
wait_for 'Jump to latest message'
absent 'the end'
tmux -L "$sock" send-keys C-End
wait_for 'the end'
absent 'Jump to latest message'
echo "PASS: ctrl+end goes back to the newest text"

# wheel <up|down> <text>: turns the wheel over the first match of the text.
wheel() {
  local row col button=64
  [[ $1 == down ]] && button=65
  row=$(screen | grep -nF -- "$2" | head -1 | cut -d: -f1)
  col=$(screen | sed -n "${row}p" | awk -v t="$2" '{print index($0, t)}')
  tmux -L "$sock" send-keys -l $'\e[<'"$button;$col;$row"'M'
  sleep 0.2
}

# The wheel scrolls the preview of an option, and not the conversation.
start off '[{"text":"ok"}]'
mkdir -p "$tmp/data/extensions/asker"
echo '{"name": "asker"}' >"$tmp/data/extensions/asker/extension.json"
cat >"$tmp/data/extensions/asker/init.lua" <<'LUA'
local lines = {}
for i = 1, 40 do lines[i] = "row " .. i .. "." end
den.command("ask", function()
  den.ui.form({ questions = { { id = "q", prompt = "Which?", options = {
    { value = "a", preview = { text = table.concat(lines, "\n") } },
  } } } })
end)
LUA
tmux -L "$sock" send-keys -l '/reload'
sleep 0.3
tmux -L "$sock" send-keys Enter
sleep 1
tmux -L "$sock" send-keys -l '/ask'
sleep 0.3
tmux -L "$sock" send-keys Enter
wait_for 'd/u scroll the preview'
wheel down 'row 1.'
absent 'row 1.'
wait_for 'row 4.'
absent 'Jump to latest message'
wheel up 'row 4.'
wait_for 'row 1.'
echo "PASS: the wheel scrolls the preview of an option"

# den turns off icrnl while it runs. Each way out must turn it back on.
tmux -L "$sock" kill-server 2>/dev/null || true
for quit in 'C-c C-c' C-d TERM; do
  sock=den-tui-check-$$-${quit// /}
  rm -f "$tmp/stty"
  tmux -L "$sock" -f /dev/null new-session -d -x 100 -y 20 "bash --norc"
  sleep 0.5
  tmux -L "$sock" send-keys "DEN_ECHO_SCRIPT='$tmp/script.json' '$den' --provider echo --data-dir '$tmp/data' --cwd '$tmp/work'" Enter
  wait_for 'echo • medium'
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
