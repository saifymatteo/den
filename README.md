<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/logo-dark.svg">
    <img src="docs/brand/logo-light.svg" alt="den" width="200">
  </picture>
</h1>

<p align="center">A room for your agent.</p>

den is a minimal agent harness: a room where the agent works. The core runs the agent loop and the event log. Everything else is an extension: tools, providers, memory. The core is Dart; extensions are Lua.

![den fixes a failing test: it runs the test, edits the code and runs the test again](docs/demo.gif)

The demo plays scripted replies through the `echo` provider; the tools really run. `bash tool/demo.sh` records it.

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

Run `den update` to install the latest release of den, and `den --version` to see yours. den v0.2.1 and older have no `den update`: run the install command again. You can also download an archive from the [releases page](https://github.com/saifymatteo/den/releases), unpack it and run `den/bin/den`.

The installer compares the SHA-256 of the download. It needs no admin rights.

## Start

⚠ den does not ask before it runs a tool. The model can run any command and change any file that your user can. Use a container or a separate user for work you do not trust.

- With a Claude subscription: install [Claude Code](https://code.claude.com/docs), log in, then run `den --provider claude-code`.
- With an API key or a local model: copy [providers.json](docs/examples/providers.json) to `~/.den/providers.json` and keep the providers you use. Start `den`, type `/settings`, and set the key of each under `http-providers`. Or put it in `~/.den/.env`, for example `OPENAI_API_KEY=...`. Then run `den --provider <name>`, for example `den --provider openai`.

den also opens without a provider. Use `/model` to choose one; after a change of `providers.json` or `.env`, use `/reload` first. The next `den` starts on the last provider you used. Type `/` for the commands. `den -p "<prompt>"` runs one prompt without the TUI.

## Settings

Type `/settings` to change the options of den and of the extensions that are on. Each has a group: Enter opens it, or type to find an option in any group. Enter changes an option, Esc goes back, and Esc in the list of groups saves. They stay in `~/.den/settings.json`. It takes keys and tokens too, and keeps them in `~/.den/auth.json`, which only you can read.

Type `/theme` to choose the colors: `den`, `catppuccin-latte`, `catppuccin-mocha`, `dracula`, `gruvbox-dark`, `nord` or `tokyo-night`. To make your own, put the colors that differ from a built-in theme into `~/.den/themes/<name>.json`:

```json
{"base": "dracula", "accent": "#ffb86c", "tool_background": "#2f3142"}
```

The colors are `accent`, `extension`, `good`, `warning`, `bad`, `info`, `link`, `code`, `dim`, `line`, `prompt_background`, `extension_background`, `tool_background` and `band_text`.

Type `/keys` to change a key, or to give a command a key. The keys stay in `~/.den/keybindings.json`, such as `{"app.session.new": "alt+n"}`.

From 120 columns, a sidebar shows the session, the model, the context, the widgets of extensions and, at its bottom, their statuses. On a narrower terminal, they are one line under the input. Ctrl+P shows or hides them. Type `/widgets` to order them and to turn one off. An extension adds its own with `den.ui.widget`.

## Extensions

Type `/extensions` in den to turn extensions on or off. Enter changes one, Esc saves. The choice stays in `~/.den/settings.json`.

den has the basics built in: the tools `bash`, `read`, `edit` and `write`, the providers, skills, MCP servers and images from the clipboard. More extensions are in the collection [den-extensions](https://github.com/saifymatteo/den-extensions), such as `web`, `agents` (subagents), `hindsight` (memory) and widgets for the sidebar:

```bash
den install git:github.com/saifymatteo/den-extensions              # all of them
den install git:github.com/saifymatteo/den-extensions redact web   # only these
```

⚠ den does not mask secrets in tool output by itself. A command that prints a key sends it to the model and writes it into the session file. The extension `redact` masks keys and tokens that it knows. Install it with `den install git:github.com/saifymatteo/den-extensions redact`. It is a safety net, not a guarantee.

⚠ An extension can read and change the whole session. Read its Lua files before you install it.

```bash
den list                                  # every extension and its state
den install git:github.com/user/repo@v1   # a git repository; the tag, branch or commit is optional
den install ./my-extension                # a directory, loaded in place
den install <source> <name> <name>        # only these extensions of a collection
den install <git source>:<directory>      # the same for one, by its directory
den update --extensions                   # update the installed extensions, not den
den update --all                          # update den and the extensions
den remove <name>
```

To start your own extension, run `den new <name>`. It makes a directory with a tool that works, a test and the types for your editor. [Write an extension](docs/extensions.md) leads from an empty directory to a working tool, and describes all that an extension can do.

To test your own extension, put Lua files such as `test/shout_test.lua` into it and run `den test ./my-extension`:

```lua
local test = require("den.test")

test("shouts the text", function()
  test.equal(test.tool("shout", { text = "hi" }).content, "HI")
end)
```

The [guide](docs/extensions.md#tests) describes every function of `den.test`.

You can also load your own extension without an install. Put its directory, or a link to it, into `~/.den/extensions`. Or name its directory in `~/.den/settings.json`, where `den install` keeps its sources too:

```json
{
  "extensions": [
    "~/code/my-extension",
    "git:github.com/user/repo",
    "git:github.com/saifymatteo/den-extensions:web"
  ]
}
```

A path is absolute or starts with `~/`. `:web` is the directory of one extension in a collection; without it, all of them load. A tag, branch or commit goes before it: `git:github.com/user/repo@v1:web`. After you add a git source by hand, run `den update --extensions`.

⚠ den loads a directory without a question, so name only code that you trust.

den shows what an extension can access and asks before it installs it. It asks again when an update from git wants more. Use `/reload` in a running den after a change.

A collection is one repository or directory with several extensions. `den install <source>` shows what each of them can access, and installs all after one yes. `/extensions` turns each one on or off, and `den remove <name>` removes one.

Extensions that you installed from the same source of a git collection have the same commit. So `den update <name>` updates the others from that source too, and a no to new access leaves all of them as they are. A source with a ref, such as `<source>@v1`, is a source of its own. When you installed the whole collection, an update asks before it adds a new extension. When you installed only some, it names the new ones.

After an update of den or of an extension, the next start shows what changed. `/changelog` shows all releases of den, `/changelog <name>` those of an installed extension. For your own extension, put a `version` such as `"1.2.0"` into `extension.json` and a `CHANGELOG.md` beside it, with a heading `## [1.2.0]` for each release. Raise the version with each release.

## Configuration files

den has a JSON schema for each file that you can edit, so your editor completes the names and marks mistakes. Put `$schema` first in the file:

```json
{ "$schema": "https://raw.githubusercontent.com/saifymatteo/den/main/schemas/settings.schema.json" }
```

| File | Schema |
|---|---|
| `~/.den/settings.json` | `settings.schema.json` |
| `~/.den/auth.json` | `auth.schema.json` |
| `~/.den/keybindings.json` | `keybindings.schema.json` |
| `~/.den/mcp.json` | `mcp.schema.json` |
| `~/.den/providers.json` | `providers.schema.json` |
| `~/.den/themes/<name>.json` | `theme.schema.json` |

A new `settings.json` or `keybindings.json` has the line already. After a change by hand, use `/reload`.

## MCP servers

Put them in `~/.den/mcp.json`, in the format other clients use:

```json
{
  "mcpServers": {
    "time": { "command": "uvx", "args": ["mcp-server-time"] },
    "docs": { "url": "https://example.com/mcp", "headers": { "Authorization": "Bearer ${DOCS_TOKEN}" } }
  }
}
```

Put `DOCS_TOKEN` in `~/.den/.env`, then use `/reload`. den reads no other file for servers.

`/mcp` shows the servers. `/mcp off time` turns one off and `/mcp on time` on again. The model gets every tool of each server that is on, so turn off what you do not use. den has no OAuth sign-in yet.

## Docs

- [docs/extensions.md](docs/extensions.md): how to write an extension.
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
