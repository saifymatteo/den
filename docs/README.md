# Change den

den is a room that you furnish. Each page here is for you and for your agent: den ships these pages, and tells the agent where they are.

So the shortest way is to ask den. For example:

- "Make a theme with the colors of my terminal."
- "Add a command `/standup` that lists my commits of yesterday."
- "Never run `git push --force`: block it."

den writes the files. Then you type `/reload`, and the session goes on with the change.

## Choose the smallest change

Take the first row that fits. A row further down can do more, and costs more to keep.

| You want | Use | Page |
|---|---|---|
| Another option, color, key or sidebar | A setting | [Settings, themes and keys](settings.md) |
| Rules that the agent always follows | `AGENTS.md` | [Instructions and skills](instructions.md#instructions) |
| Steps for one kind of task, or a prompt that you repeat | A skill | [Instructions and skills](instructions.md#skills) |
| Another model or endpoint | `providers.json` | [Models and providers](models.md) |
| The tools of a service that has an MCP server | `mcp.json` | [MCP servers](mcp.md) |
| Something that another person made | An extension from git | [Install extensions](install-extensions.md) |
| A new tool, command, key, widget or provider, or a check on what the agent does | Your own extension | [Write an extension](extensions.md) |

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

1. Type `/reload` after you change a file. den reads all of the files above again.
2. Read the message that den shows when a file has a mistake.
3. Type `/context` to see what the model gets: instructions, skills and tools.

## For an agent that changes den

- Read the page of the change in full before you write a file. The schema of a file has the exact names.
- Read a file before you change it, and keep what you do not know. Some of these files can be links into a repository of the user: edit them in place.
- Do not change the files of den itself, or a checkout with an `@` in its name in `~/.den/extensions`. An update replaces them.
- Do not read `auth.json` or `.env`, and do not ask for a key in the conversation. Ask the user to put it into `/settings`.
- You cannot type a command such as `/reload`. Ask the user to do it, and say what to look for after it.
- Test an extension with `den test <directory>` before you ask for the `/reload`.
