# 0042: Old sessions go to a trash, and den knows which ones are open

Status: accepted (2027-01-02).

## Context

Sessions stay forever, and `/resume` gets longer each day. The extension `session-cleanup` of den-extensions moves groups that nobody used for 30 days to a trash, and deletes them after 30 more days, as `pi-session-retention` does.

This deletes conversations, and an idle den can have an old session open.

## Decision

### The core moves, the extension decides

- The functions `den.sessions.*` list the groups and the trash, move groups to the trash, restore one and delete some. They need the new capability `sessions`. The rules, the commands and the question to the user are in the extension.
- **A group** is a tree of `/resume`: an original, its forks, its subagents, and the sessions that an extension opened under it. It counts as used when one of its files changed last. A session whose parent is gone starts a group of its own.
- The functions work on `<data dir>/sessions` and its `agents`, never on the directory of `--session-dir`.
- den deletes only from the trash, never from `sessions`.

### What is open

[ADR 0041](0041-one-den-for-a-session.md) says how a den locks the session that it has open. The cleanup uses that lock:

- To move a group, den takes the lock of each of its sessions. If one is open, the whole group stays. Else no den can open one of them until the move ends.
- To open a session, den first takes the lock and then looks again for the file. So a session that moves meanwhile is "not found", and never a new empty file.
- The cleanup itself has a lock in the same file, under a name that no session has. Only one den at a time lists, moves, restores or deletes.
- Where the system cannot lock, den moves and deletes nothing.

### A den of an older version

It holds no lock, but it has the file of its session open. So den also asks the system which files are open, before it moves or deletes:

- **Linux:** the links in `/proc/<pid>/fd`.
- **macOS:** `lsof`, which is part of the system.
- **Windows:** no question. An open file cannot move there, so the move fails and the group goes back.

When the question fails, den moves and deletes nothing.

One gap is left on Linux and macOS: an older den opens an old session in the moment between the question and the move. Its file moves with it, and it goes on to write into the file in the trash. Nothing is lost: the change counts as a use, and den does not delete an open file.

### The trash

- It is `<data dir>/trash`. Each group has one directory, `<time>-<id of its first session>`, with the files as they were below `sessions`. No other file describes it, so none can be wrong or missing.
- A file moves with a rename, which the system does as a whole. den never copies. When the trash is on another file system, the move fails and the sessions stay.
- **A crash between two moves:** a group moves through a directory with the ending `.moving`, and that gets its final name last. The next call finds such a directory and moves the files back. A restore goes the same way, so a crash in it ends in the same place. A delete first changes the ending to `.deleting`, and the next call finishes it.
- **No overwriting:** before a restore, den checks that no place is taken. Else nothing moves. When only some files can go back after a crash, the others become a new group in the trash.
- A restored session counts as used now, so it has 30 new days.
- A link is never moved, and its group stays.

### Time

- den uses the later one of the time of the file and that of the move. A time in the future counts as a use, so a clock that was wrong keeps a session longer.
- ⚠ A clock that is far ahead makes all sessions old. They go to the trash, and den does not delete them in the same run. But den deletes what was already there. It cannot know that the clock is wrong.

## Considered options

- **Only ask the system which files are open.** It does not see a den in a container, and a session could open in the middle of a move.
- **Look for processes with the name `den`**, as the pi extension does. It does not tell which session they have, so each older den would stop the cleanup.
- **A manifest in each group**, as in pi. The names of the directories say the same.
- **Copy, then delete.** It would work across file systems, but a crash leaves two copies.
- **The whole cleanup in the core.** When a session is old, and whether to clean up at all, is policy.

## Consequences

- While another den lists the groups, it has each lock for an instant. So den tries a second time before it refuses to open a session.
- The cleanup sees no older den in a container, or one of another user.
- Sessions that `session-rename` starts stay: they are in a directory of their own.
- An older den does not load an extension that names `sessions`.
