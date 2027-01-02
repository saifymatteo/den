# 0041: A session is open in one den at a time

Status: accepted (2027-01-02). Replaces one point of [ADR 0033](0033-the-tree-of-resume.md): not only a subagent locks its session, and the lock has another place.

## Context

Two dens could open the same session. Both appended to its event log, each with its own view of the last entry, so the history got branches that nobody made. ADR 0033 left that to the user. It becomes easier to do by accident with a den in an editor beside the one in the terminal. A cleanup of old sessions also has to know which ones are open.

## Decision

- **Each den locks the session that it has open**, from its start or `/new`, `/fork` and `/resume` until it leaves the session. So does `den -p`. `/reload` keeps the lock.
- **A second den refuses the session** and says what to do. `--continue` refuses too. It opens no other session in its place, because the user would not notice.
- **One lock file for each directory of sessions**, `locks/sessions.lock`. Each session is one byte of it, at a place that comes from the hash of its id. The bytes need not exist.
- **The system holds the lock.** It frees it when the process ends, also after a crash or a kill.
- **Two cores in one process cannot open the same session either.** The system does not see that, so den keeps a list of its own.
- **Where the system cannot lock**, such as on some network drives, den works without the lock and shows a warning.

## Considered options

- **A lock file for each session**, as a subagent had. A den would leave a file for each session, or delete it at the end. But one den can delete the file at the moment in which another one locks it, and then a third den gets a lock on a new file.
- **A lock on the log itself.** ADR 0033 says why not.
- **A file with the process id.** It stays after a crash, and the system can give the id to another process.
- **Open the session for reading only.** Every client would need a second mode, for a case that is a mistake most of the time.

## Consequences

- To move a session from one den to another, the user leaves it in the first one.
- A den that hangs keeps its session until someone ends the process.
- A den before this version takes no such lock and does not see it.
- The lock file is always empty and stays. Nobody deletes it while a den runs.
- On Linux and macOS, a process loses its locks when it closes any handle of the file. So only `SessionLock` opens it. A tool of den that reads `sessions.lock` frees all sessions of that den. Nobody needs to read an empty file, so den does not guard against it.
