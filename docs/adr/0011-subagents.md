# 0011: Subagents are den processes

Status: accepted (2026-12-28). [ADR 0023](0023-no-files-of-other-harnesses.md) replaces two points: agent files stand only in `~/.den/agents`, and the names of pi's tools are not translated. [ADR 0033](0033-the-tree-of-resume.md) replaces one: `/resume` shows the sessions of subagents. `agents` 3.0.0 in den-extensions changes how a subagent is kept from delegating, see below.

## Context

A long lookup or a self-contained change fills the context of the main session. pi solves this with subagents: Matteo uses `pi-orchestrator` with two agents, `scout` and `worker`, defined as markdown files. den had nothing like it.

## Decision

- A bundled extension, `agents`, adds one tool: `delegate(agent, task)`. It starts `den -p` for the task. The core knows nothing of agents.
- In the TUI the call returns at once. The end of the agent sends a prompt with its report, as a background job of `bash` does. In a headless run the call waits, because den exits at the end of the turn.
- An agent is a markdown file with frontmatter (`name`, `description`, `tools`, `model`, `thinking`) and instructions. The places: `~/.den/agents`, then `agents` in pi's agent directory. The first agent of a name wins. A `worker` without instructions is always there.
- An agent file of a project does not count: a cloned repository could then instruct a process that runs any command.
- An agent without a model takes the model and the level of the session.
- den gets three flags, useful alone too: `--tools <names>` (the only tools the model gets), `--level` and `--session-dir`. The sessions of agents go to `<data dir>/sessions/agents` (changed on 2026-12-30: first they were in `<data dir>/agents`, beside the agent files of the user), so `--continue`, `/resume` and the last model never pick one.
- An agent cannot delegate. It loads `agents` with the variable `DEN_SUBAGENT`, and then the extension registers no tool: it only reports the turns and the context, and keeps the turn budget (changed on 2027-01-02: first the agent ran with `--disable agents`).
- pi's `grep`, `find` and `ls` become `bash`, because den has no such tools.

## Why

- A process has its own context, event log and Lua states with no new code in the core, and a crash of one touches nothing else.
- The report may stand in the prompt, unlike the output of a job: the tool results that the agent read went through `redact` in its own process.

## Considered options

- **Child sessions inside the core.** Faster to start, with live progress. The core runs one turn at a time today, and every message would need a session id. This can come later behind the same tool.
- **The orchestrator mode of pi-orchestrator**, where the main agent loses its tools. It is a policy on top of `delegate`, and can come later.

## Consequences

- A read-only agent with `grep` gets `bash`, so only its instructions keep it from writing.
- `/reload` and the exit of den end the running agents. Esc does not.
- Each agent loads every extension, `hindsight` included, so it may recall and retain memory of its own.
