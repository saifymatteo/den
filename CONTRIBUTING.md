# Contributing to den

Read [DESIGN.md](DESIGN.md) first. Then read [ARCHITECTURE.md](ARCHITECTURE.md) for the part of the code you change.

## Prerequisites

You need:

- Dart SDK 3.13.7, the version CI uses. With [mise](https://mise.jdx.dev), run `mise install`: `mise.toml` pins it. The Flutter SDK 3.47.9 includes it too. `pubspec.yaml` needs Dart 3.10 or later.
- A C compiler: gcc or clang on Linux, Xcode command line tools on macOS, Visual Studio Build Tools on Windows. The build hook compiles the vendored Lua with it.

## Build and run

To build den and try it:

1. Get the dependencies: `dart pub get`.
2. Build the binary: `dart build cli -t bin/den.dart`.
3. Find the binary in `build/cli/<os>_<arch>/bundle/bin/den`.
4. Write a reply script: `echo '[{"text": "Hello."}]' > script.json`.
5. Run it: `DEN_ECHO_SCRIPT=script.json build/cli/linux_x64/bundle/bin/den --provider echo -p "hi"`.

Without `-p`, den starts the TUI. Use `dart run bin/den.dart` to run without a build.

## Checks

Run `bash tool/check.sh` before you push. It checks the format, analyzes the code and runs the tests. CI runs it on Linux and Windows.

If the format check fails, run `dart format .`.

CI does not test on macOS, so run the checks on a Mac too before each merge to `main`. On the Mac itself, run `bash tool/check.sh`. From another machine, run `bash tool/mac-test.sh`: it runs `dart test` over SSH on `$DEN_MAC_HOST` (default `mac`). Without a Mac, say so in the PR.

On Windows, run the script in Git Bash. Without Bash, push the branch and read the `windows-latest` job of the `ci` workflow.

## Bundled extensions

The binary embeds `lib/src/lua/prelude.lua`, `lib/src/lua/test.lua`, the den modules in `lib/src/lua/den/`, the types in `lib/src/lua/types/` and `extensions/`. After you change a `.lua` file, an `extension.json` file or `extensions/collection.json`, run `dart run tool/bundle.dart`. It writes and formats `lib/src/bundled.g.dart`.

The bundled extensions are a collection: a new one needs its directory in `extensions/collection.json`. A module that several of them share, and no other extension should use, goes into `extensions/lib/`.

`test/bundle_test.dart` fails if you forget to run the tool or to list a new extension.

## JSON schemas

`schemas/` describes the JSON files that people edit. After a change of an option, a key, a theme or a capability, run `dart run tool/schemas.dart`. For a new field of `mcp.json`, `providers.json`, `extension.json` or `collection.json`, add it in `tool/schemas.dart` first. `test/schemas_test.dart` fails if you forget to run it.

## Guides

`docs/*.md` are for users and for their agents, and the package has them ([ADR 0030](docs/adr/0030-docs-for-the-agent.md)). After a change of what they describe, change the guide too. A new guide needs a link in [docs/README.md](docs/README.md). A link goes to another guide, to `docs/examples/` or `schemas/`, or is a full address: the package has no other file. `test/docs_test.dart` checks this.

To try them from a checkout, run `DEN_DOCS_DIR="$PWD/docs" dart run bin/den.dart`.

## Guide and types for extension authors

[docs/extensions.md](docs/extensions.md) describes all that an extension can use, and `lib/src/lua/types/` has the types for editors. A den module is its own type, so it has `---@param` and `---@return` lines.

A new `den.*` function, event, capability or den module needs both. `test/guide_test.dart` fails without them. It also runs each example of the guide, with the tests that the guide does not show in `test/guide/`.

After a change of the types, check them with the [Lua language server](https://luals.github.io) on your PATH: run `dart test test/guide_test.dart`. Without the server, `dart test` skips one test, as in CI.

To take away a function, deprecate it first: keep it, give a notice, add `---@deprecated` to its type, and name its replacement in the changelog.

## Rules for a change

Every change follows these rules:

- **The core stays a room.** A tool, a provider or a UI point that one extension can supply goes into an extension, not into the core.
- **ADR first.** A change that contradicts DESIGN.md needs a new ADR in `docs/adr/` before the code.
- **Test from outside.** Every change ships with a test that drives den through `test/support/harness.dart`. Assert on client protocol messages, CLI output or the event log. Den modules have Lua tests in `test/den_modules/test/`; run them with `dart run bin/den.dart test test/den_modules`.
- **No real services in tests.** Use the fakes in `test/support/`.
- **Docs follow behaviour.** When behaviour changes, update DESIGN.md, ARCHITECTURE.md, GLOSSARY.md or an ADR in the same change.
- **Changelog.** A change that a user of den sees adds a line under `## [Unreleased]` in [CHANGELOG.md](CHANGELOG.md), in the group `Added`, `Changed`, `Removed` or `Fixed`. Then run `dart run tool/bundle.dart`, which embeds the file. Start a line with ⚠ when the user must act. Changes of bundled extensions go there too. Leave out refactors, tests and CI.
- **Three platforms.** Code that touches paths, processes or native libraries must work on Linux, macOS and Windows.

## Commits and branches

Work in small commits, on a branch for each ticket:

- Use conventional commits: `feat: …`, `fix: …`, `docs: …`, `test: …`, `chore: …`.
- Put one behaviour in each commit. Each commit passes the checks alone.
- Do each ticket on its own branch.
- For a spec with several tickets, merge the ticket branches into an integration branch of the spec (for example `spec-152`).
- Merge that branch, or the branch of a single ticket, into `main` after review, with CI green and the checks passed on a Mac.

## Release

To publish a release:

1. In `CHANGELOG.md`, put a heading such as `## [0.4.0] - 2027-01-15` under `## [Unreleased]`, so the changes stand below it.
2. Run `dart run tool/bundle.dart`.
3. Merge both changes to `main`.
4. Check the notes: `bash tool/release-notes.sh v0.4.0`. Without a section for the version, the release fails.
5. Tag the commit on `main` and push the tag: `git tag v0.4.0 && git push origin v0.4.0`.
6. Wait for the `release` workflow. It builds the Linux, macOS and Windows archives. When all three pass, it publishes the release with the notes.
7. If no macOS runner was free, the release stays a draft. Run the failed job again: `gh run rerun <run id> --failed`.

`install.sh` and `install.ps1` install the latest published release. `bash tool/install.sh` installs your checkout.

## Licensing

Nothing formal: contributions are licensed under AGPL-3.0-only, inbound = outbound.

Ported third-party code keeps its licence notice. Add an entry with the full licence text to [THIRD_PARTY.md](THIRD_PARTY.md).

## AI-written contributions

AI-written code is welcome, on three conditions:

1. You read every line of the change.
2. You tested it, and you can explain it in review.
3. You state in the PR that you used AI, and for which parts.

## Conduct and security

Follow the [Code of Conduct](CODE_OF_CONDUCT.md). Report a vulnerability as [SECURITY.md](SECURITY.md) says, not in a public issue.
