# panetiere-benchmarks

Benchmark runs and results for
[Panetière](https://github.com/flashbots/panetiere), an efficient
anonymous broadcast protocol.

This repository holds the scripts that run Panetière's benchmarks on a
dedicated server, the results of the weekly runs, and the tools that
compare results over time. The benchmarks themselves (`paper_bench` and
the Criterion benches) live in the Panetière repository; this repository
runs them.

## Background

Timings are only comparable if they come from the same machine under the
same conditions. The weekly run uses one server with a fixed set of CPU
cores, turbo off and nothing else running, so each run adds a point to a
time series in which a regression shows as a step.

An A/B run compares two or more Panetière commits back to back on the
same server, for example to check whether a pull request changes
performance. A/B results are not committed.

## Install

The benchmarks run in an [Incus](https://linuxcontainers.org/incus/)
container on an x86-64 Linux server. The scripts that create the
container and the systemd units that start the weekly run will be in
`host/`.

## Usage

The repository has the following layout:

| Path | Contents |
| --- | --- |
| `host/` | Container setup and the weekly run |
| `ab/` | A/B runs of several commits |
| `results/weekly/<UTC time>/` | One weekly run: `host.txt`, `run.log`, `paper_bench.csv` and a summary of the Criterion results |
| `analysis/` | Scripts that compare results over time |

Each run directory records the Panetière commit, the toolchain and the
machine, so that a run can be repeated.

## Maintainers

- [Nils Fleischhacker](https://github.com/nilsfleischhacker)
- [@noot](https://github.com/noot)
- [Leonardo Arias Fonseca](https://github.com/come-maiz)

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Coding agents should also read
[AGENTS.md](AGENTS.md). Everyone taking part in this project must follow
the [Code of Conduct](CODE_OF_CONDUCT.md).

## License

[MIT](LICENSE) © 2026 Flashbots
