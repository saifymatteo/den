#!/usr/bin/env bash
# Opens the TUI on a scripted session that shows each kind of block: prompts, a skill, tool calls, code, tables,
# widgets and status items. The `echo` provider answers, in a temporary home, so no account or session is touched.
set -euo pipefail
unset HINDSIGHT_CONFIG HERDR_ENV HERDR_PANE_ID HC_SCOPE HC_TERMINAL_ID HC_TERMINAL_SOCKET OSC7577_TOKEN PI_CODING_AGENT_DIR
cd "$(dirname "$0")/.."
dart build cli -t bin/den.dart >/dev/null
den=$(ls -d "$PWD"/build/cli/*/bundle/bin/den | head -1)

tmp=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/home/project/lib" "$tmp/home/project/.agents/skills/grill" "$tmp/data" "$tmp/demo"
printf -- '---\nname: grill\ndescription: Ask hard questions about a plan.\n---\nAsk one question at a time.\n' \
  >"$tmp/home/project/.agents/skills/grill/SKILL.md"
echo '{"name": "demo", "capabilities": ["prompt"]}' >"$tmp/demo/extension.json"
cat >"$tmp/demo/init.lua" <<'EOF'
den.on("session_start", function()
  den.ui.status("memory", "● Memory · 10 recalled", { color = "good" })
  den.ui.widget("usage", { title = "Usage", summary = "5h 45%", rows = {
    { label = "5 hours", values = { "45%", "2h18m" } }, { bar = 0.45, color = "accent" },
    { label = "7 days", values = { "61%", "3d4h" } }, { bar = 0.61, color = "accent" } } })
  den.ui.widget("agents", { title = "Subagents", count = "1", summary = "1 agent", rows = {
    { mark = "●", color = "good", label = "scout: find the callers", since = den.now() - 42000 } } })
end)
-- Messages of an extension to the model, as the end of a job or the report of a subagent.
den.command("job", function()
  den.prompt("Background job 1 ended with exit code 1.\n\nExpected: 3 rows\n  Actual: 2 rows", { note = "job 1 failed: dart test" })
end)
den.command("report", function()
  den.prompt("The footer has two callers: `tui.dart` and `cli.dart`.", { note = "report of subagent scout" })
end)
EOF
cat >"$tmp/script.json" <<'EOF'
[
  {"text": "The footer is drawn in `tui.dart`, together with the header and the input.", "usage": {"input": 9200, "output": 80, "model": "claude-opus-5-6"}},
  {"thinking": "Let me look at the files first.", "text": "I look at the project first.",
   "tool_calls": [
     {"id": "1", "name": "bash", "input": {"command": "pwd; date"}},
     {"id": "2", "name": "read", "input": {"path": "lib/footer.dart"}}],
   "usage": {"input": 9900, "output": 80}},
  {"text": "## The footer has its own file\n\nI moved the footer code out of `tui.dart`. The tests pass.\n\n| Part | File | Lines | What it does |\n|---|---|---:|---|\n| Header | `header.dart` | 40 | Shows the folder, the branch and the name of the session, and cuts a long path at its start |\n| Footer | `footer.dart` | 120 | Shows the **model** and the context |\n\n```dart\nComponent build(BuildContext context) =>\n    Column(children: [header, Expanded(child: transcript), footer]);\n```\n\n1. Build it:\n   ```sh\n   dart build cli -t bin/den.dart\n   ```\n2. Try it in a narrow terminal too.",
   "usage": {"input": 64000, "output": 220}},
  {"text": "One test expects three rows. I look at it.",
   "tool_calls": [{"id": "4", "name": "read", "input": {"path": "test/footer_test.dart"}}], "usage": {"input": 64200, "output": 20}},
  {"text": "That test file does not exist here, so the tool call above shows how a failure looks.", "usage": {"input": 64300, "output": 20}},
  {"text": "The subagent found two callers. Both still work.", "usage": {"input": 64400, "output": 20}},
  {"text": "First question: who reads the footer on a narrow screen?", "usage": {"input": 64500, "output": 20}},
  {"text": "I run one slow command, so you can see the working state.",
   "tool_calls": [{"id": "3", "name": "bash", "input": {"command": "for i in 1 2 3 4 5; do echo step $i; sleep 1; done"}}],
   "usage": {"input": 65000, "output": 20}},
  {"text": "Done. **Ctrl+P** hides the sidebar. **/theme** changes the colors.", "usage": {"input": 66000, "output": 20}},
  {"text": "The script has no more replies after this one.", "usage": {"input": 66500, "output": 20}}
]
EOF
export HOME="$tmp/home" DEN_ECHO_SCRIPT="$tmp/script.json"
cd "$HOME/project"
git init -q -b main
printf 'one\ntwo\nthree\n' >lib/footer.dart
run() { "$den" --data-dir "$tmp/data" "$@"; }
run --provider echo --level high -p "Where is the footer drawn?" >/dev/null 2>&1
run --continue -p "Move the footer code to its own file." >/dev/null 2>&1
run --continue --extension "$tmp/demo" -p "/job" >/dev/null 2>&1
run --continue --extension "$tmp/demo" -p "/report" >/dev/null 2>&1
run --continue -p "Is the plan good? /skill:grill" >/dev/null 2>&1
run --continue --extension "$tmp/demo" || true
while read -r -p "Enter opens den again: a prompt that you did not send comes back. Ctrl+C ends the demo. "; do
  run --continue --extension "$tmp/demo" || true
done
