# Issue tracker: GitHub

Issues and specs live as GitHub issues of `saifymatteo/den`. "Publish to the issue tracker" means: create an issue there. "Fetch the ticket" means: read the issue with its comments and labels. Use `gh` 2.94 or later.

File issues only into that repo. In a fork, `gh` can default to another repo, so check the target with `gh repo view --json nameWithOwner` before the first `gh issue create` of a session.

## What `gh --help` does not tell

- **Read**: `gh issue view <n> --json number,title,body,labels,comments`. Off a TTY, `--comments` prints only the comments, not the body. The same holds for `gh pr view`.
- **A bare `#42`** can be a PR or an issue, because GitHub shares the numbers. Try `gh pr view 42`, then `gh issue view 42`.
- **Sub-issue**: `gh issue create --parent <parent> ...`, or `gh issue edit <parent> --add-sub-issue <child>` afterwards.
- **Blocking**: use the native dependencies of GitHub: `gh issue create --blocked-by <n>,<n> ...`, or `gh issue edit <child> --add-blocked-by <blocker>`.
- **Count open blockers**: `gh api repos/saifymatteo/den/issues/<n> --jq .issue_dependencies_summary.blocked_by`. 0 means that the ticket can start. `gh issue view <n> --json blockedBy` also lists closed blockers.
- **Close**: post the reason with `gh issue comment <n> --body "..."`, then run `gh issue close <n>`. On an issue that is already closed, `gh issue close --comment` drops the comment and still exits 0.

## Pull requests as a triage surface

**PRs as a request surface: no.** `/triage` reads this flag.

## Wayfinding operations

Used by `/wayfinder`. The **map** is one issue, and its **child** issues are the tickets.

- **Map**: an issue with the label `wayfinder:map`. Its body holds the Notes, the Decisions so far and the Fog.
- **Child ticket**: a sub-issue of the map with the label `wayfinder:<type>`: `research`, `prototype`, `grilling` or `task`.
- **Frontier query**: list the open children of the map. Drop those with an open blocker or an assignee. The first in map order wins.
- **Claim**: `gh issue edit <n> --add-assignee @me`, the first write of the session.
- **Resolve**: comment the answer, close the issue, then add a pointer (gist and link) to the Decisions so far of the map.
