# 0020: Changelogs of den and of extensions

Status: accepted (2026-12-30). Changed the same day: the binary has the changelog of den. Before, the package had it as a file.

## Context

The notes of a release were a list of pull requests on GitHub, and den said nothing after an update. An installed extension had no way to tell its users what changed. pi shows its own changelog after an update, and since pi 1.5 those of packages.

## Decision

- `CHANGELOG.md` at the root of the repository holds the changes that a user sees. `dart run tool/bundle.dart` embeds it in the binary, so `/changelog` works in each den, also in one that is not installed. The release workflow puts the section of the tag into the release on GitHub. Without that section the release fails.
- An extension takes part with a `version` in `extension.json` and a `CHANGELOG.md` beside it. A release starts with a heading such as `## [1.2.0] - 2026-12-30` or `## 1.2.0`. Other `##` sections, such as `## [Unreleased]`, never show.
- At the start of the TUI, den compares each version with the last one it saw, and shows the releases in between. The first time, it only remembers the version. `den -p` and `/reload` show nothing and remember nothing.
- `/changelog` shows all releases of den, `/changelog <extension>` those of an extension.
- The option `collapse_changelog` gives one line for each update.
- The versions that den saw are in `<data dir>/changelog.json`.

## Why

- The changelogs are a matter of the TUI: the core sends nothing about them, and `den -p` stays quiet.
- A file of its own, because `settings.json` holds choices of the user and can be shared between machines. Each machine updates at its own time.
- Nothing uses the network: an update already brought the file.

## Considered options

- **A file in the package, as for `den-version`.** A new line in the changelog would not need `dart run tool/bundle.dart`. But a den from a checkout had no changelog, so `/changelog` looked broken there.
- **A path to another file, as `pi.changelogPath`.** One extension is one directory, so one name is enough.
- **A changelog for each bundled extension.** They come with den, so their changes are in the one of den.

## Consequences

- A den from `dart run` has no version, so it shows no news after an update. `/changelog` shows all releases.
- Each change of `CHANGELOG.md` needs `dart run tool/bundle.dart`. `test/bundle_test.dart` fails without it.
- The first den with this feature shows nothing after the update to it, because it saw no version before.
- An extension that does not raise its `version` shows nothing, also after new commits.
