# Change den

You can change how den looks, what the agent knows and what it can do. This page helps you choose the change and find its file.

The shortest way is to ask den, because its agent can read these guides. For example:

- "Make a theme with the colors of my terminal."
- "Add a command `/standup` that lists my commits of yesterday."
- "Never run `git push --force`: block it."

den writes the files. Then you type `/reload`, and the session goes on with the change.

## Choose the smallest change

Take the first row that fits. A later row can do more, but is more work to maintain.

| You want | Use | Page |
|---|---|---|
| Another option, color, key or sidebar | A setting | [Settings, themes and keys](settings.md) |
| Rules that the agent always follows | `AGENTS.md` | [Instructions and skills](instructions.md#instructions) |
| Steps for one kind of task, or a prompt that you repeat with `/skill:<name>` | A skill | [Instructions and skills](instructions.md#skills) |
| Another model or endpoint | `providers.json` | [Models and providers](models.md) |
| The tools of a service that has an MCP server | `mcp.json` | [MCP servers](mcp.md) |
| Something that another person made | An extension from git | [Install extensions](install-extensions.md) |
| A new tool, a command with its own name such as `/standup`, a key, widget or provider, or a check on what the agent does | Your own extension | [Write an extension](extensions.md) |

## Where the files are

All of them are in `~/.den`. `--data-dir` names another directory.

| File | What it holds | Changed by |
|---|---|---|
| `settings.json` | Options, extensions, order of the sidebar | `/settings`, `/extensions`, `/widgets`, `/theme`, `den install` |
| `keybindings.json` | Keys | `/keys` |
| `themes/<name>.json` | Your themes | You |
| `AGENTS.md` | Your instructions for every project | You |
| `skills/<name>/SKILL.md` | Your skills | You |
| `extensions/<name>/` | Your extensions | You |
| `providers.json` | Models and endpoints | You |
| `mcp.json` | MCP servers | You, and `/mcp` |
| `.env` | Variables for den and the commands that it runs | You |
| `auth.json` | Keys and tokens. ⚠ Never show or share it. | `/settings` |

Each JSON file that you can edit has a [schema](settings.md#schemas). It names every field.

## Make a change work

After you change a file:

1. Type `/reload`. den reads all of the files above again.
2. Read the message that den shows when a file has a mistake.
3. Type `/context` to see what the model gets: instructions, skills and tools.

## For an agent that changes den

Follow these steps:

1. Read the guide of the change in full, and the schema of each JSON file that you edit.
2. Give `read`, `write` and `edit` the full path, because they do not expand `~`: `echo ~` prints the home directory.
3. Edit the files of the user in place, and keep the fields that you do not know. A file can be a link into a repository.
4. For an extension, start with `den new <name>`. Go on until `den test <directory>` passes.
5. Ask the user to type `/reload`, because only the user can. Say what they will see when the change works.

Two limits:

- **Keys and tokens**: the user enters them, in `/settings`, or in `.env` for an MCP server. Leave `auth.json` and `.env` closed, and keep keys out of the conversation.
- **Installed files**: an update replaces the files of den, and each directory in `~/.den/extensions` with an `@` in its name. To change such an extension, make your own one with the same name.
