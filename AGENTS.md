# AGENTS.md

den is a minimal agent harness in Dart. Read `DESIGN.md` before any change: it holds every settled decision and the milestone order. A change that contradicts it needs a new ADR in `docs/adr/` first.

Core rule: the core stays a room. A feature that one extension can supply (a tool, a provider, a UI point) belongs in an extension, not in the core.

Platforms: Linux and macOS are first class. Windows must keep working. Code that touches paths, processes or native libraries handles all three.

Commits: conventional commits (`feat: …`, `fix: …`, `chore: …`).

## Agent skills

### Issue tracker

Issues live in GitHub Issues of `saifymatteo/den`. See `docs/agents/issue-tracker.md`.

### Domain docs

Single-context: `GLOSSARY.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.
