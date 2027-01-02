# Security policy

## Report a vulnerability

Do not open a public issue for a vulnerability.

⚠ Never paste a token, an API key or an auth header in an issue, a PR or a report. Replace it with `<redacted>`.

To report a vulnerability:

1. Open the [Security tab](https://github.com/saifymatteo/den/security) of the repository.
2. Click **Report a vulnerability**.
3. Describe the problem and the steps to reproduce it.

## Supported versions

den is before version 1.0. Only the `main` branch gets fixes.

## In scope

Report these problems:

- Escape from the Lua sandbox: Lua code that reaches files, processes or the network without the capability, bypasses the memory cap or the instruction budget, or crashes the core.
- Capability bypass: a host function that runs without the capability in `extension.json`, or an `fs:cwd` path outside the working directory.
- Relay exposure: `den.http.serve` reachable from outside loopback, a path prefix that can be guessed, or a request with an `Origin` header that reaches Lua.
- Token leakage: a Hindsight token, a Claude auth header or another secret in a log, the event log, a status item, an error message or a file.
- Process orphaning: a process that den started and that stays alive after a cancel or after den ends.

## Out of scope

This policy does not cover:

- What your own extensions do with the capabilities you granted them.
- Problems in Claude Code, Hindsight or other services that den calls.
