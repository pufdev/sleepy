# Repository instructions

- Follow Conventional Commits when writing commit messages.
- Follow Conventional Branch when naming new branches.
- Record notable user-facing changes under `Unreleased` in `CHANGELOG.md`. Use linked version headings dated `YYYY-MM-DD`, newest first. Include only applicable categories (`Added`, `Changed`, `Deprecated`, `Removed`, `Fixed`, `Security`) and mark incompatible changes with `**Breaking**` in the relevant category. [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
- Put tag, commit, build, tooling, and workflow metadata under `## Release details` in GitHub release notes.
- During a user feedback loop, rebuild and relaunch Sleepy on the macOS host after every round of changes. Quit the running instance, run `scripts/host-bridge/invoke run`, and confirm the rebuilt app is running before handing it back for review.
