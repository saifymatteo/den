#!/usr/bin/env bash
# Records docs/demo.gif, the demo of the README.
# The `echo` provider plays scripted replies, so no account is used; the tools really run.
#
# Usage: bash tool/demo.sh [path/to/den]
# Default binary: build/cli/<os>_<arch>/bundle/bin/den (run `dart build cli -t bin/den.dart`).
# Needs vhs (https://github.com/charmbracelet/vhs) with ttyd and ffmpeg, git, python3 and the font CaskaydiaCove Nerd Font Mono.
set -euo pipefail
# These reach the real memory and terminal of the caller, past the temporary HOME.
unset HINDSIGHT_CONFIG HERDR_ENV HERDR_PANE_ID HC_SCOPE HC_TERMINAL_ID HC_TERMINAL_SOCKET
cd "$(dirname "$0")/.."
docs=$PWD/docs
den=$(realpath "${1:-$(ls build/cli/*/bundle/bin/den | head -1)}")

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/home/slugify" "$tmp/bin"
ln -s "$den" "$tmp/bin/den"

cd "$tmp/home/slugify"
cat >slug.py <<'EOF'
def slugify(title):
    return title.lower().replace(" ", "-")
EOF
cat >test_slug.py <<'EOF'
import time
import unittest
from slug import slugify


class SlugTest(unittest.TestCase):
    def setUp(self):
        time.sleep(0.8)  # so the viewer sees the tool run

    def test_spaces(self):
        self.assertEqual(slugify("Hello World"), "hello-world")

    def test_punctuation(self):
        self.assertEqual(slugify("Hello, World!"), "hello-world")


unittest.main()
EOF
git init -q -b main

cat >"$tmp/script.json" <<'EOF'
[
  {"thinking": "Run the test first, then read the code.",
   "text": "I run the test and read the code.",
   "tool_calls": [
     {"id": "1", "name": "bash", "input": {"command": "python3 test_slug.py"}},
     {"id": "2", "name": "read", "input": {"path": "slug.py"}}],
   "usage": {"input": 9200, "output": 80}},
  {"text": "`slugify` keeps the punctuation. I fix it and run the test again.",
   "tool_calls": [
     {"id": "3", "name": "edit", "input": {"path": "slug.py", "edits": [
       {"oldText": "def slugify", "newText": "import re\n\n\ndef slugify"},
       {"oldText": "return title.lower().replace(\" \", \"-\")",
        "newText": "return \"-\".join(re.findall(r\"[a-z0-9]+\", title.lower()))"}]}},
     {"id": "4", "name": "bash", "input": {"command": "python3 test_slug.py"}}],
   "usage": {"input": 9900, "output": 160}},
  {"text": "## Fixed\n\nBoth tests pass.\n\n- **Cause:** `slugify` only replaced spaces, so `Hello, World!` became `hello,-world!`.\n- **Fix:** it now joins the runs of letters and digits with `-`.\n\n```python\nreturn \"-\".join(re.findall(r\"[a-z0-9]+\", title.lower()))\n```",
   "usage": {"input": 10400, "output": 120}}
]
EOF

cat >"$tmp/demo.tape" <<EOF
Output "$docs/demo.gif"
Set Shell bash
Set FontFamily "CaskaydiaCove Nerd Font Mono"
Set FontSize 18
Set Width 1100
Set Height 720
Set Padding 16
Set TypingSpeed 45ms
Env HOME "$tmp/home"
Env PATH "$tmp/bin:$PATH"
Env DEN_ECHO_SCRIPT "$tmp/script.json"
Env PS1 "$ "
Hide
Type "cd ~/slugify && clear"
Enter
Show
Type "den --provider echo"
Sleep 400ms
Enter
Sleep 2s
Type "The slug test fails. Fix it."
Sleep 500ms
Enter
Sleep 7s
Ctrl+O
Sleep 4s
EOF
vhs "$tmp/demo.tape"
