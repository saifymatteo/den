# 0042: An editor drives den over ACP

Status: accepted (2027-01-02)

## Context

Editors such as Winc and Zed have a panel for agents. They start an agent as a process and talk to it over stdin and stdout, in the [Agent Client Protocol](https://agentclientprotocol.com) (ACP). den had a screen and `den -p`, so an editor could not use it.

## Decision

- **`den acp` is a command of the binary and the third client of the core**, beside the TUI and `den -p`. The code is in `lib/src/acp/`. It uses only the client protocol, and the core does not know ACP.
- **den speaks version 1 of ACP.** Version 2 is in preview, and Winc accepts only version 1.
- **Each chat has a core of its own, all in one process.** So each has its own working directory and extensions, and chats run at the same time.
- **The answer to a prompt comes at the end of its turn**: it ended, the user stopped it, or an error with the reason. A prompt during a turn joins that turn, as in the TUI, also when den started the turn by itself.
- **Only messages of ACP go to stdout.** Warnings of den go to stderr.
- **den asks for no permission and offers no sign-in.** Without a provider, the error names the command to run in a terminal.
- **den reads saved files and runs its own processes.** It does not use the file and terminal methods of the editor.
- **den ends with the editor.** The end of stdin, a signal or a closed stdout ends all chats and their processes.

## Considered options

- **An extension.** It has no stdin of den and cannot open sessions.
- **`den serve` with the client protocol.** Only den speaks that protocol, so no editor could use it. It stays a plan for other clients of den.
- **The package `acp_dart`.** It is before 1.0, and den needs only a few methods.
- **A process for each chat.** The editor starts one process for all its chats, so den would have to start and watch others.

## Consequences

- Each chat loads the extensions again, and `claude-code` keeps a process for each. This costs memory.
- An error of one chat that ends the process ends all chats.
- den does not see text that is not saved in the editor.
- The repository holds a copy of the published schema. The tests check each message of den against it.
