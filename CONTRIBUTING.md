# Contributing

Changes to what is measured, and how, belong in
[flashbots/panetiere](https://github.com/flashbots/panetiere). This
repository is for the scripts that run the benchmarks, the results and
their analysis.

## Pull requests

- All changes to `main` go through pull requests, which are squash
  merged. The only exception is the benchmark server, which commits the
  results of each weekly run.
- Make one change per pull request. In the description, say how you
  tested it: on which machine and with which commands.
- Do not change or delete files in `results/`. If a run is wrong, open
  an issue that says which run and why.

## Scripts

- Write scripts in Bash with `set -euo pipefail`, and check them with
  [ShellCheck](https://www.shellcheck.net/).
- A script that changes the host, for example the CPU set or turbo,
  must undo the change when it exits, also when it fails.
- Scripts that need root say so at the top.

## Secrets

Never commit a secret: deploy keys, tokens, passwords or private host
names. `.gitignore` excludes the usual key files, but check
`git status` and `git diff --staged` before you commit.

## Code of Conduct

Everyone taking part in this project must follow the
[Code of Conduct](CODE_OF_CONDUCT.md).
