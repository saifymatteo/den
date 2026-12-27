# den

A minimal agent harness: a room where the agent works. The core runs the agent loop and the event log. Everything else is an extension: tools, providers, memory. The core is Dart; extensions are Lua.

Status: milestone 1 passed on 2026-12-12. den ran a real task through the TUI, the `claude-code` provider and Hindsight. Work in progress: the loopback relay of the `claude-code` provider ([ADR 0003](docs/adr/0003-claude-code-relay.md)).

## Install

Linux (x64) and macOS (Apple silicon):

```bash
curl -fsSL https://raw.githubusercontent.com/saifymatteo/den/main/install.sh | sh
```

Windows (x64):

```powershell
irm https://raw.githubusercontent.com/saifymatteo/den/main/install.ps1 | iex
```

Run the same command again to update. You can also download an archive from the [releases page](https://github.com/saifymatteo/den/releases), unpack it and run `den/bin/den`.

While the repository is private, those links need a login. Install [gh](https://cli.github.com), run `gh auth login`, then:

```bash
gh api -H "Accept: application/vnd.github.raw" repos/saifymatteo/den/contents/install.sh | sh
```

```powershell
gh api -H "Accept: application/vnd.github.raw" repos/saifymatteo/den/contents/install.ps1 | Out-String | iex
```

## Docs

- [DESIGN.md](DESIGN.md): why den exists, the settled decisions, the milestones.
- [ARCHITECTURE.md](ARCHITECTURE.md): a map of the code as it is today.
- [CONTRIBUTING.md](CONTRIBUTING.md): build, test, commit and review rules.
- [GLOSSARY.md](GLOSSARY.md): the terms den uses.
- [docs/adr/](docs/adr/): the architecture decision records.
- [SECURITY.md](SECURITY.md): how to report a vulnerability.
- [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md): the Contributor Covenant 2.1.

## Licence

AGPL-3.0-only. See [LICENSE](LICENSE). Third-party code: [THIRD_PARTY.md](THIRD_PARTY.md).
