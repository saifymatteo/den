# 0032: The line above the input shows a word, not the running tool

Status: accepted (2027-01-02, parent [issue #152](https://github.com/saifymatteo/den/issues/152)). Changes one point of [ADR 0026](0026-a-lively-look.md): what the rule above the input says during a turn. Since [issue #207](https://github.com/saifymatteo/den/issues/207), the transcript shows `Compacting the context` too, in a band at its end, and neither place shows it when a `before_compact` handler postpones the compaction.

## Context

The rule above the input named what the agent did: `bash $ dart test · 12s`, `thinking · 3s`. The transcript right above it shows the same call, with its output. So the user read each command twice, and a long one filled two thirds of the rule.

## Decision

- During a turn the rule shows a word and the time: `Cooking · 12s`. The words are a fixed list of den, `workWords` in [glow_rule.dart](../../lib/src/tui/glow_rule.dart).
- The word changes every 4 seconds, and always to another one. Each turn starts at a random place in the list.
- The words do not depend on the option `motion`: that is about motion, not about text.
- What the transcript does not show keeps its real text: `Compacting the context`, `Reloading the extensions`, `Summarizing the branch`, `saving…`. This is so inside a turn too: a compaction that starts by itself shows its text in place of the word. The core tells the clients with the message `work` when such work starts and when it is over.
- The rest of ADR 0026 stays: the light, the flash, `✓ done · 14s` and `✗ stopped · 14s`, and the item of `/widgets` that hides the text.

## Why

- The time is the only fact that the transcript lacks. The word next to it says that den still works, also with `motion` off.
- One order for all words needs no memory of the last one: a neighbour in the list is never the same word.

## Considered options

- **Only the time.** With `motion` off, a number alone does not say what it counts.
- **One fixed word, such as `Working`.** It was there before ADR 0026, and Matteo wants the screen to feel alive.
- **Words of the user.** One more option to maintain, and nobody asked for it.

## Consequences

- After a scroll up, the rule no longer tells which tool runs. The end of the transcript does.
- While such work runs, the rule has no time. The word and the time of the whole turn come back after it.
- A `before_compact` handler is a part of the compaction, because it can take long. So the text also shows for a moment when a handler only waits.
- A command that waits in the queue shows its text when it starts, not when the user sends it.
