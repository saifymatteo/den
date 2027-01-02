<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/logo-dark.svg">
    <img src="docs/brand/logo-light.svg" alt="den" width="200">
  </picture>
</h1>

<p align="center">A room for your agent.</p>

den is a minimal agent harness: a room where the agent works. The core runs the agent loop and the event log. Everything else is an extension: tools, providers, memory. The core is Dart; extensions are Lua.

![den fixes a failing test: it runs the test, edits the code and runs the test again](docs/demo.gif)

The demo plays scripted replies through the `echo` provider, but den runs the tools for real. `bash tool/demo.sh` records it.

Status: early, before version 1.0. den runs on Linux, macOS and Windows. The extension API can still change.

## Install

Linux (x64) and macOS (Apple silicon):

```bash
curl -fsSL https://raw.githubusercontent.com/saifymatteo/den/main/install.sh | sh
```

Windows (x64):

```powershell
irm https://raw.githubusercontent.com/saifymatteo/den/main/install.ps1 | iex
```

Run `den update` to install the latest release of den. Run `den --version` to see yours. den v0.2.1 and older have no `den update`: run the install command again. You can also download an archive from the [releases page](https://github.com/saifymatteo/den/releases), unpack it and run `den/bin/den`.

The installer checks the SHA-256 checksum of the download. It needs no admin rights.

## Start

⚠ den does not ask before it runs a tool. The model can run any command and change any file that your user can. Use a container or a separate user for work you do not trust.

- With a Claude subscription: install [Claude Code](https://code.claude.com/docs), log in, then run `den --provider claude-code`.
- With an API key or a local model:
  1. Copy [providers.json](docs/examples/providers.json) to `~/.den/providers.json` and keep the providers you use.
  2. Start `den`, type `/settings`, and set the key of each provider under `http-providers`. Or put the key in `~/.den/.env`, for example `OPENAI_API_KEY=...`.
  3. Run `den --provider <name>`, for example `den --provider openai`.

den also opens without a provider. Use `/model` to choose one; after a change of `providers.json` or `.env`, use `/reload` first. The next `den` starts on the last provider you used. Type `/` for the commands. `den -p "<prompt>"` runs one prompt without the TUI.

### In an editor

den works in the agent panel of an editor that speaks [ACP](https://agentclientprotocol.com), such as Winc or Zed.

1. Set up a provider in a terminal, as above.
2. Add a custom agent in the editor: the command is `den`, and its argument is `acp`.
3. Open a new chat with that agent.

The chat uses your settings, extensions and `AGENTS.md`, and the last model you used. den reads files from the disk, so save your changes first.

## Settings

Type a command to change den:

- `/settings`: the options
- `/theme`: the colors
- `/keys`: the keys
- `/widgets`: the sidebar
- `/extensions`: which extensions are on

den keeps all of it in `~/.den`.

## Make it yours

Ask den to change itself: "add a command that lists my commits of yesterday", or "make a theme with the colors of my terminal". den ships its guides and tells the agent where they are. Type `/reload` when it is done.

To do it yourself, start with [Change den](docs/README.md). It leads to the smallest change that fits:

- [Settings, themes and keys](docs/settings.md)
- [Instructions and skills](docs/instructions.md)
- [Models and providers](docs/models.md)
- [MCP servers](docs/mcp.md)
- [Install extensions](docs/install-extensions.md)
- [Write an extension](docs/extensions.md)

## Extensions

den has the basics built in: the tools `bash`, `read`, `edit` and `write`, the providers, skills, MCP servers and images from the clipboard.

⚠ An extension can read and change the whole session. Read its Lua files before you install it.

More extensions are in the collection [den-extensions](https://github.com/saifymatteo/den-extensions), such as `web`, `agents` (subagents), `hindsight` (memory) and widgets for the sidebar:

```bash
den install git:github.com/saifymatteo/den-extensions              # all of them
den install git:github.com/saifymatteo/den-extensions redact web   # only these
```

⚠ den does not mask secrets in tool output by itself. A command that prints a key sends it to the model and writes it into the session file. The extension `redact` masks keys and tokens that it knows. It is a safety net, not a guarantee.

[Install extensions](docs/install-extensions.md) covers updates, your own directories and collections. To start your own, run `den new <name>`: it makes a directory with a tool that works, a test and the types for your editor.

## Configuration files

Each JSON file in `~/.den` that you can edit has a JSON schema, so your editor completes the names and marks mistakes. [Schemas](docs/settings.md#schemas) says where to put the line `$schema`, and lists the schema of each file.

## Docs

- [docs/](docs/README.md): how to change den, for you and for your agent.
- [DESIGN.md](DESIGN.md): why den exists, the settled decisions, the milestones.
- [ARCHITECTURE.md](ARCHITECTURE.md): a map of the code as it is today.
- [CHANGELOG.md](CHANGELOG.md): what changed in each release.
- [CONTRIBUTING.md](CONTRIBUTING.md): build, test, commit and review rules.
- [GLOSSARY.md](GLOSSARY.md): the terms den uses.
- [docs/adr/](docs/adr/): the architecture decision records.
- [SECURITY.md](SECURITY.md): how to report a vulnerability.
- [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md): the Contributor Covenant 2.1.

## Licence

AGPL-3.0-only. See [LICENSE](LICENSE). Third-party code: [THIRD_PARTY.md](THIRD_PARTY.md).
