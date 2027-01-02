# Install extensions

Type `/extensions` in den to turn extensions on or off. Enter changes one, Esc saves. To write your own, see [Write an extension](extensions.md).

⚠ An extension can read and change the whole session. Read its Lua files before you install it.

These commands list, install, update and remove extensions:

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

Before den installs an extension, it shows what the extension can access and asks you. It asks again when an update from git wants more. Use `/reload` in a running den after a change.

The collection [den-extensions](https://github.com/saifymatteo/den-extensions) has `web`, `agents` (subagents), `hindsight` (memory), `redact` (masks secrets) and widgets for the sidebar.

## Load an extension without an install

⚠ den loads a directory without a question, so name only code that you trust.

Put the directory of an extension, or a link to it, into `~/.den/extensions`. Or name it in `~/.den/settings.json`, where `den install` keeps its sources too:

```json
{
  "$schema": "https://raw.githubusercontent.com/saifymatteo/den/main/schemas/settings.schema.json",
  "extensions": [
    "~/code/my-extension",
    "git:github.com/user/repo",
    "git:github.com/saifymatteo/den-extensions:web"
  ]
}
```

A path is absolute or starts with `~/`. `:web` is the directory of one extension in a collection; without it, all of them load. A tag, branch or commit goes before it: `git:github.com/user/repo@v1:web`. After you add a git source by hand, run `den update --extensions`.

An extension of yours with the name of a bundled one replaces it. So you can change even `bash` or `read`.

## Collections

A collection is one repository or directory with several extensions. `den install <source>` shows what each of them can access, and installs all after one yes. `/extensions` turns each one on or off, and `den remove <name>` removes one.

Extensions that you installed from the same source of a git collection have the same commit. So `den update <name>` updates the others from that source too, and when you refuse new access, all of them stay as they are. A source with a ref, such as `<source>@v1`, is a source of its own.

When you installed the whole collection, an update asks before it adds a new extension. When you installed only some, it names the new ones.

## See what an update changed

After an update of den or of an extension, the next start shows what changed. `/changelog` shows all releases of den, and `/changelog <name>` shows those of an installed extension.
