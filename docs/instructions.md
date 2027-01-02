# Instructions and skills

Instructions go to the model in every session. A skill goes to it only when a task needs it. So keep the instructions short, and put the steps of one kind of task into a skill.

## Instructions

Write your instructions into a file `AGENTS.md`. den gives the model the instructions from these places, in this order:

1. Your instructions for every project: `~/.den/AGENTS.md`, or `~/.agents/AGENTS.md` when there is none. Other tools can share the second file.
2. The parent directories of the working directory, the outermost first.
3. The working directory.

In each directory, den reads `CLAUDE.md` when there is no `AGENTS.md`.

A short file is enough:

```markdown
- Answer in short sentences.
- Run the tests before you say that a change is done.
```

den reads the files when it starts. After a change, use `/reload`. `/context` shows each file with its path and its size in tokens, and Enter opens one alone.

## Skills

A skill is a directory with a file `SKILL.md`, in the format of [Agent Skills](https://agentskills.io). den reads skills from these places. The first skill of a name wins:

1. `.agents/skills` in the working directory and its parents, up to the root of the repository
2. `~/.den/skills`
3. `~/.agents/skills`, which other tools can share

To make a skill:

1. Write `~/.den/skills/release-notes/SKILL.md`:

   ```markdown
   ---
   name: release-notes
   description: Writes release notes from the commits since the last tag. Use when the user asks for release notes or a changelog.
   ---

   1. Run `git log $(git describe --tags --abbrev=0)..HEAD --oneline`.
   2. Leave out commits that a user does not see.
   3. Write one line for each of the others, in the present tense.
   ```

2. Type `/reload`.
3. Ask for release notes, or type `/skill:release-notes`. Text after the command goes to the model too.

The model sees only the name, the description and the path until it reads the file. So the description must say when to use the skill. Without a description, the skill does not load. The name has letters, digits, `-` and `_`.

A skill can have more files beside `SKILL.md`, such as scripts. Name them in the text; relative paths start at the directory of the skill.

With `disable-model-invocation: true` between the `---` lines, the model does not see the skill, and only the command runs it. Use this for a prompt that you repeat.

To turn off a skill, type `/settings`, open `skills` and then `Skills`. Enter turns the marked skill on or off. A skill of the project always stays on.
