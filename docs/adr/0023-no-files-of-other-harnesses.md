# 0023: den reads no files of another harness

Status: accepted (2026-12-30). Replaces [ADR 0006](0006-read-pi-provider-config.md). Changes the points of [ADR 0009](0009-mcp-servers.md), [ADR 0011](0011-subagents.md) and [ADR 0012](0012-secrets-in-auth-json.md) that read files of pi.

## Context

den read pi's instructions, skills, MCP servers, providers, keys and agent files, so a user of pi could start without a copy. Matteo's decision, 2026-12-30: den uses its own files or a shared standard. pi is an inspiration, not a dependency.

- A user without pi gets nothing from these reads, but every description of a file had to explain them.
- A change of pi's formats could break den.
- den read pi's `auth.json`, which holds every key of another program.

## Decision

den reads its own directory `~/.den` first. Where tools share a format, it reads the shared directory `~/.agents` next. It reads nothing in `~/.pi`, and `$PI_CODING_AGENT_DIR` has no effect.

| What | Places, the first wins |
|---|---|
| Global instructions | `~/.den/AGENTS.md`, `~/.agents/AGENTS.md` |
| Skills | `.agents/skills` of the project, `~/.den/skills`, `~/.agents/skills` |
| Agent files (`agents` in den-extensions) | `~/.den/agents` |
| MCP servers | `mcp.json` in the data directory |
| Providers | `~/.den/providers.json` |

- In each directory of instructions, the global ones too, `CLAUDE.md` counts when there is no `AGENTS.md`. One rule for all directories is simpler, and `~/.den/CLAUDE.md` of a user goes on to work.
- `skills` has the option `off` in `/settings` ([ADR 0010](0010-settings-screen.md)): the names of the skills that are off, separated by commas. It replaces the paths in pi's settings. It never turns off a skill of the project.
- `apiKey` in `providers.json` takes `$NAME` or `!command` and nothing else. The forms `${NAME}`, `$$`, `$!` and a literal key existed for pi's file only. The switch `"pi"` in `mcp.json` and `providers.json` has no meaning any more.
- An entry without `api` still takes the one of its first model, so an entry of a `models.json` works after the user moves it.
- `den.paths.pi()` is gone, with no deprecation: no release had `den.paths`. `den.paths.agents()` gives `~/.agents`; `context` and `skills` use it.

This is about files that den reads by itself. A contract with another running program stays, such as the terminal labels of `herdr` and the message format of `agent-messages`.

## Considered options

- **Import pi's files once, with a command.** It is code for one move that a few people make by hand in minutes. The changelog says which file goes where.
- **Agent files in `~/.agents/agents`.** Only OpenHands documents this place for the user, and a proposed format for subagents calls it "not an established convention yet" (checked on 2026-12-30). The `tools` field also names the tools of one harness, so a shared file would give wrong limits. den can add the place later.
- **MCP servers in `~/.agents`.** No shared place for them is known.
- **An option for each skill.** The options stand in `extension.json`, and the skills are known only at the load.

## Consequences

- ⚠ A user of pi has to move the files. Until then den starts without those servers, providers, instructions and agents.
- Keys of pi's `auth.json` need a new place: `~/.den/.env`, or a `!command`. A login that pi refreshes does not work in den.
- An agent file that names pi's tools `grep`, `find` or `ls` has to name `bash`. den does not translate them any more.
