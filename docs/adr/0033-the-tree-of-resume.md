# 0033: `/resume` shows a tree, with the sessions of subagents

Status: accepted (2027-01-02). Changes one point of [ADR 0011](0011-subagents.md): `/resume` now shows the sessions of subagents. [ADR 0042](0042-cleanup-of-sessions.md) replaces one: every open session has a lock, in one file for each directory.

## Context

`/resume` was a flat list. A fork drifted away from its original when only one of them was used. ADR 0011 kept the sessions of subagents out of `/resume`, because `--continue` and the last model must never pick one. So the user could not read what a subagent did, or ask it more.

A fork records its original. The session of a subagent did not say who started it.

## Decision

- The new flag `--parent <session id>` says that a run is a subagent of that session. It needs `-p`, and it does not go with `--resume` or `--continue`. The `session_start` entry records the id as `subagent_of`. Without `--session-dir`, the session goes to `sessions/agents` in the data directory.
- The `sessions` message names the parent of each session and whether it is a `fork` or a `subagent`. It has the current session and the subagents too. The client builds the tree: the core knows no menu.
- The subagents stay in their own directory. `--continue` and the last model read only the directory of the user, as before.
- A group stands where its member that was used last puts it. A fork whose original is gone stands at the top level. A subagent without a known parent does not show: nobody can tell what it was for. That includes all from before this change.
- `/resume` and `--resume` continue a subagent as a normal session, with all tools. The limits were those of the task, and now the user asks.
- While a run with `--parent` goes on, it holds a lock on `<session id>.lock` beside its log. `/resume` and `--resume` refuse a session with such a lock, so that two processes never write one log.

## Considered options

- **A lock on the log itself.** On Windows a lock stops others from reading. On Linux and macOS, a process loses its lock when it closes any handle of the file, so a subagent that reads its own log would lose it.
- **A file with the process id.** It stays after a crash, and the system can give the id to another process.
- **A lock for every session.** Two dens on one session of the user is the choice of the user. This can come later.
- **The parent in the agent's directory**, as in `agents/<session id>/`. `--resume <id>` would have to search, and a fork records its original in the log already.

## Consequences

- The system frees the lock when the process ends, also after a crash. The file can stay then, and den removes it when the user opens the session.
- No run takes the lock of an existing session, so a free lock stays free.
- A continued subagent holds no lock, as every normal session.
- A subagent that runs without `--parent` has no lock, and `/resume` does not show it. `--resume <id>` opens it.
- A fork of a subagent is a session of the user: it stands in the directory of the user, and `--continue` can pick it.
