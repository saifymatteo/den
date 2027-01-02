# AGENTS.md

den is a minimal agent harness in Dart. Read `DESIGN.md` before any change: it holds every settled decision. A change that contradicts it needs a new ADR in `docs/adr/` first.

Core rule: the core stays a room. A feature that one extension can supply (a tool, a provider, a UI point) belongs in an extension, not in the core.

Platforms: Linux and macOS are first class. Windows must keep working. Code that touches paths, processes or native libraries handles all three.

## Rules

Learned on milestone 1. Each rule has its reason after the dash.

- Read `ARCHITECTURE.md` before you change a subsystem — it lists the invariants a change must keep.
- A merge is done only when CI is green on the merge commit — Linux green alone hid a Windows-only regex bug for a day.
- After any provider change, run one live call and record `cache_read` and `cache_write` — a cache bug once cost about 4x tokens, and fixture tests cannot see it (method: ADR 0003, "How cost is measured").
- When you change a shared API (`extension.json`, host functions, `prelude.lua`, den modules), grep every Lua file in `extensions/` for its uses — bundled extensions break silently.
- A change that a user sees adds a line under `## [Unreleased]` in `CHANGELOG.md` — den shows that text after an update, and the release workflow fails without it (ADR 0020).
- Give an option with several names the type `list`, and one with a number for each name the type `numbers`; `text` holds one value — users could not see or spell the names in a text with commas (ADR 0035).
- In a menu or a list, `ctrl+d` deletes the marked row and `ctrl+x` stops it; a delete asks for a second press, in Lua with `confirm = true` — one slip must not lose something, and the keys mean the same everywhere (ADR 0036).
- Keep tokens (Hindsight `apiToken`, Claude auth headers) out of output, logs, the event log and commits — the repo is public, and git history keeps a leak forever.
- Tests reach only fakes in `test/support/` — real services make tests slow, flaky and costly.
- Edit files with the edit and write tools; use bash for commands.

## Layout

`ARCHITECTURE.md` maps every file and the life of a turn. Facts it does not repeat:

- `lib/src/bundled.g.dart` is generated; it embeds `prelude.lua`, `test.lua`, the den modules in `den/` and the types in `types/`, all from `lib/src/lua/`, `extensions/` and `CHANGELOG.md`. After you change a `.lua` or `extension.json` file or `CHANGELOG.md`, run `dart run tool/bundle.dart` (it also formats the output).
- Tests drive den from outside through `test/support/harness.dart` (temp data and work dirs, the scripted `echo` provider via `DEN_ECHO_SCRIPT`). Assert on client protocol messages, CLI output and the event log.

## Commands

- Check: `bash tool/check.sh` runs format, analyze and `dart test`, as CI does. It must exit 0 before you report done. In a new worktree, run `dart pub get` first: without it, the format step counts almost every file as changed and fails. `mise.toml` pins the Dart version; without an active mise, use `mise exec -- bash tool/check.sh`.
- Test on macOS: `bash tool/mac-test.sh` runs `dart test` over SSH on `$DEN_MAC_HOST` (default `mac`); CI does not test on macOS, only the release build runs there.
- Build: `dart build cli -t bin/den.dart`; the binary is in `build/cli/<os>_<arch>/bundle/bin/`.
- Install: `bash tool/install.sh` builds den and replaces the `den` on PATH. Never `cp` over an installed den: that rewrites `libden_lua.so` inside every running den, you included, and kills it with SIGBUS.
- Try: `DEN_ECHO_SCRIPT=script.json den --provider echo -p "hi"`, where `script.json` is `[{"text": "Hello."}]`.

Commits and branches: see `CONTRIBUTING.md`.

## Agent skills

### Writing

Before you write or edit text, load the skill for its reader from `.agents/skills/`:

- **An agent** (`AGENTS.md`, `docs/agents/`, and text that den or an extension sends to a model, such as prompts, tool descriptions and tool results): `writing-for-agents`.
- **A human** (`README.md`, `CONTRIBUTING.md`, `CHANGELOG.md`, the guides in `docs/`): `writing-guidelines`. The conventions of this repo win over it: plain words, short sentences, straight quotes.

Keep skill names in agent documents; human-facing docs state the rule itself.

`skills-lock.json` pins both. Update them with `npx skills update -p`, and read the diff before you commit.

### Issue tracker

Read `docs/agents/issue-tracker.md` before you create, read, link or close an issue of `saifymatteo/den`.

### Domain docs

Read `docs/agents/domain.md` before you name a concept or contradict an ADR.
