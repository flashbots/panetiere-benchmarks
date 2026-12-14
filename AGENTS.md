# AGENTS.md

Instructions for coding agents. People: see
[CONTRIBUTING.md](CONTRIBUTING.md), which also applies to agents.

## Repository

This repository runs the benchmarks of
[Panetière](https://github.com/flashbots/panetiere) on a dedicated
server and stores the results. The benchmark code is in the Panetière
repository, not here.

- `host/`: container setup and the weekly run
- `ab/`: A/B runs of several commits
- `results/weekly/<UTC time>/`: weekly results, written only by the
  benchmark server
- `analysis/`: scripts that compare results over time

## Rules

- Never read, print, copy or commit secrets, such as deploy keys or
  tokens.
- Do not change files in `results/`.
- Do not run the scripts in `host/` or `ab/` unless you are asked to:
  they change the host (CPU sets, turbo) and need root.
- Check shell scripts with `bash -n` and `shellcheck`.
- Commit subjects have the form `<area>: <change>`, are in the
  imperative and at most 72 characters long. Wrap the body at 72
  characters.
- If an agent wrote or prepared a pull request, say so in its
  description.
