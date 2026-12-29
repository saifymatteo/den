# 0013: Agents message each other through the terminal multiplexer

Status: accepted (2026-12-28)

## Context

Matteo runs den, pi and Claude Code side by side and wants one to ask another. pi already does this with `message_agent` (Matteo's Settings, `pi/extensions/agent-message.ts`), over herdr-core, which keeps the terminals of the Herdr GUI.

## Decision

- A bundled extension, `agent-messages`, gets the same tool, with the same name, rules and wire format.
- It targets the terminal, not the harness. herdr-core knows which agents run and whether they are idle, and pastes text into any of them.
- The model uses it only when the user asks for it.
- An incoming message is not from the user. The model gets told so, and the TUI shows it as a block of its own.

## Considered options

- **Support for each harness** (sockets, hooks, session files). Each one needs its own code, and each breaks with its harness.
- **A protocol of den, such as `den serve`.** Only den would speak it.
- **MCP between agents.** Every harness would need a server that can start a turn, and most have none.

## Consequences

- It works only in terminals of herdr-core, on Linux and macOS.
- Text that looks like a message counts as one, whoever typed it. The model must treat it as a request of another agent, with no rights of the user.
- pi lists only the agents it knows by name, so its extension must know `den` before it can message den first or reply.
