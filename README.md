# panetiere-benchmarks

Benchmark runs and results for
[Panetière](https://github.com/flashbots/panetiere), an efficient
anonymous broadcast protocol.

This repository holds the scripts that run Panetière's benchmarks on a
dedicated server, the results of the weekly runs, and the tools that
compare results over time. The benchmarks themselves (`paper_bench` and
the Criterion benches) live in the Panetière repository; this repository
runs them.

## Table of Contents

- [Background](#background)
- [Install](#install)
- [Usage](#usage)
- [Maintainers](#maintainers)
- [Contributing](#contributing)
- [License](#license)

## Background

Timings are only comparable if they come from the same machine under the
same conditions. The weekly run uses one server with a fixed set of CPU
cores, turbo off and nothing else running, so each run adds a point to a
time series in which a regression shows as a step.

An A/B run compares two or more Panetière commits back to back on the
same server, for example to check whether a pull request changes
performance. A/B results are not committed.

The repository has the following layout:

| Path | Contents |
| --- | --- |
| `host/` | Container setup and the weekly run |
| `ab/` | A/B runs of several commits |
| `analysis/` | Scripts that compare results over time |
| `tests/` | Test data for CI |

The weekly results are on the separate `results` branch, in
`results/weekly/<UTC time>/`.

## Install

The benchmarks run on an x86-64 Linux server with two NUMA nodes, in an
[Incus](https://linuxcontainers.org/incus/) container on Ubuntu 26.04.
The container gets one hardware thread of each core of NUMA node 1, and
the benchmarks use 8 of them, with their memory on the same node. The
other hardware threads of those cores stay unused.

The container has `security.nesting=true`. Without it, under the
AppArmor profile of Incus 6.0, systemd in Ubuntu 26.04 never finishes
starting and the container gets no network.

### Server

Set up the server once, as root:

```sh
apt install incus
git clone https://github.com/flashbots/panetiere-benchmarks.git \
    /var/lib/panetiere-benchmark/panetiere-benchmarks
/var/lib/panetiere-benchmark/panetiere-benchmarks/host/setup.sh
```

`setup.sh` sets up Incus from `host/incus-preseed.yaml`, creates the
container with `host/create-container.sh`, creates a deploy key in
`/etc/panetiere-benchmark/` that only root can read, and links the
systemd units. It skips what is set up already, so it can run again. At
the end it prints the deploy key's public key.

The scripts run from this checkout, and nothing updates it on its own.
To change what the server runs, review the new commits and run
`git pull` in the checkout. After a pull that changes the units, run
`systemctl daemon-reload`.

### GitHub

Add the deploy key in the repository's settings under **Deploy keys**,
with write access. The weekly run checks GitHub's host key against
`host/github_known_hosts`, a copy of
[GitHub's published keys](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints).

The `results` branch shares no history with `main`. Create it once:

```sh
git switch --orphan results
git commit --allow-empty --message='results: start the results branch'
git push origin results
```

Three rulesets, under **Settings → Rules → Rulesets**, limit what the
deploy key can do:

- `main`: require a pull request before merging, require linear
  history, block force pushes and restrict deletions, with no bypass.
- `results`: block force pushes and restrict deletions, with no bypass.
- `results-pull-requests`: require a pull request before merging and
  require signed commits on `results`, with deploy keys on the bypass
  list.

The deploy key can then add results to the `results` branch, but it
can't change `main` or rewrite results, and people change `results`
only through pull requests. Whoever controls the server can't change
the scripts that people run on their own computers.

Add the CI jobs (`layout`, `shell`, `systemd` and `python`) to the
`main` ruleset as required status checks. `layout` fails if `results/`
would end up on `main`.

The Flashbots organization requires signed commits on all branches,
and a deploy key can't sign. So the organization's ruleset excludes
`results` in this repository, and `results-pull-requests` requires
signed commits there for everyone but the deploy key.

### Timer

Turn on the weekly run, as root on the server:

```sh
systemctl enable --now panetiere-benchmark.timer
```

## Usage

### Weekly runs

The timer runs `host/run.sh` every Sunday at 03:00 UTC. It measures
Panetière's `main` as it was at that time, also when the run starts late,
for example after the server was off. Then it commits the results to the
`results` branch and pushes them.

To start the service by hand and follow it:

```sh
systemctl start --no-block panetiere-benchmark.service
journalctl --unit=panetiere-benchmark.service --follow
```

This also measures `main` as it was at the last Sunday 03:00 UTC, and is
refused if that week has a run already. To measure `main` as it is now,
run `host/run.sh` as root instead.

A run waits up to an hour for another run, weekly or A/B, to end. While
it runs, it sets the frequency governor of the container's CPUs to
`performance`, turns off turbo on the whole host, and moves the host's
own processes (`system.slice` and `user.slice`) to node 0. When it ends
it puts all of this back. Virtual machines in `machine.slice` are not
moved.

Each run is in `/var/lib/panetiere-benchmark/runs/<UTC time>/` on the
server and in `results/weekly/<UTC time>/` on the `results` branch:

| File | Contents |
| --- | --- |
| `host.txt` | The time measured, when the run started, the host's state, the Panetière commit, and `status: ok`, `failed` or `interrupted` |
| `run.log` | The run's output |
| `paper_bench.csv` | The paper benchmark's results |
| `criterion.csv` | The median, its confidence interval, the mean and the standard deviation of each Criterion benchmark, in nanoseconds |

Failed runs are pushed too, with the files they got to. A run's
toolchain is the one that the commit's `rust-toolchain.toml` names.

### Earlier weeks

`BENCHMARK_AS_OF` measures `main` as it was at another time, and names
the run after that time. To fill in the weeks before the weekly run
existed:

```sh
cd /var/lib/panetiere-benchmark/panetiere-benchmarks
for week in 2026-11-29 2026-12-06 2026-12-13; do
    BENCHMARK_AS_OF="${week}T03:00Z" PAPER_REPETITIONS=31 host/run.sh
done
```

`PAPER_REPETITIONS=31` is the number that the service unit sets. A time
that has a run already can't be measured again, on the server or on the
`results` branch.

### Settings

The settings are environment variables, all optional. For the weekly run,
set them with `systemctl edit panetiere-benchmark.service`, as
`Environment=` lines under `[Service]`.

| Variable | Default | Meaning |
| --- | --- | --- |
| `BENCHMARK_CONTAINER` | `panetiere-benchmark` | container name |
| `BENCHMARK_NODE` | `1` | NUMA node for the container's CPUs and the benchmarks' memory |
| `BENCHMARK_MEMORY` | `128GiB` | container memory limit, for `create-container.sh` |
| `BENCHMARK_THREADS` | `8` | threads, and CPUs the benchmarks run on |
| `BENCHMARK_REF` | `origin/main` | revision to measure |
| `BENCHMARK_AS_OF` | `now`; `schedule` in the unit | measure the revision as it was at this time; `schedule` is the last Sunday 03:00 UTC |
| `BENCHMARK_RUNS` | `/var/lib/panetiere-benchmark/runs` | where the results go on the server |
| `BENCHMARK_PUSH` | `yes` | `no` keeps the results on the server |
| `BENCHMARK_PUSH_URL` | `git@github.com:flashbots/panetiere-benchmarks.git` | where the results go |
| `BENCHMARK_DEPLOY_KEY` | `/etc/panetiere-benchmark/deploy_key` | SSH key for the push |
| `BENCHMARK_LOCK_WAIT` | `3600` | seconds to wait for another run |
| `BENCHMARK_RESERVE` | `yes` | `no` leaves the host's processes on the container's node |
| `BENCHMARK_TURBO` | `off` | turns off turbo on the whole host during the run, for steadier numbers; `keep` leaves it as it is |
| `BENCHMARK_RUSTFLAGS` | empty, as in CI | for example `-C target-cpu=native` |
| `PAPER_*` | `PAPER_REPETITIONS=31` in the unit, for steadier medians | passed to `paper_bench`, except `PAPER_CSV`; see Panetière's `TESTING.md` |

### A/B runs

`ab/` compares two or more Panetière commits back to back on the benchmark
server, for example before and after a pull request. Start a run from your
own computer, in a checkout of this repository at the server's commit:

```sh
export AB_HOST=user@server AB_RESULTS=~/panetiere-ab
ab/remote.sh -C ~/panetiere origin/main my-branch
```

`remote.sh` checks that `ab/` and `host/` are the same here and on the server,
sends commits that aren't on GitHub in a git bundle, and starts `ab/host.sh`
on the server; if the run doesn't start within a few seconds, it stops with
an error. It shows the run's progress and, when the run ends, moves the
results to `$AB_RESULTS/<UTC time>/`. Ctrl-C stops only the waiting;
`ab/remote.sh --fetch <UTC time>` fetches the results later. The user on the
server needs `sudo` without a password, and both computers need `rsync`.

`remote.sh` connects to the server several times at the start and then every
30 seconds. If each connection asks for a passphrase, a shared connection in
`~/.ssh/config` avoids that:

```
Host benchmark-server
    ControlMaster auto
    ControlPath ~/.ssh/control-%r@%h:%p
    ControlPersist 10m
```

`host.sh` takes the same lock as the weekly run and fails at once if another
run holds it. It prepares the host like the weekly run and runs `ab/bench.sh`
in the container. That builds each commit and runs the builds in rotating
order, so that drift over time affects every commit alike, and also times the
setup of the parameters. The results are:

| File | Contents |
| --- | --- |
| `summary.txt` | For each setting and role, the median over the rounds, its range, and the change against the first commit |
| `<commit>-<round>.csv`, `.log` | The paper benchmark's results and output of each round |
| `setup.csv` | The setup timings |
| `env.txt`, `host.txt` | The machine's state, the toolchains and the commits |

A/B results are not committed. Settings go as arguments, for example
`ab/remote.sh BENCHMARK_ROUNDS=3 PAPER_CLIENTS=100 origin/main my-branch`. The
weekly run's settings apply, except these:

| Variable | Default | Meaning |
| --- | --- | --- |
| `BENCHMARK_ROUNDS` | `5` | rounds |
| `BENCHMARK_SETUP` | `yes` | `no` skips the setup timing |
| `BENCHMARK_LOCK_WAIT` | `0` | seconds to wait for another run |
| `PAPER_*` | `ng,iblt` encodings, `100,300` clients, `16` servers, `4096,16384` bytes, `11` repetitions | passed to `paper_bench` |

`ab/bench.sh` also runs on its own, for example on a laptop:
`BENCHMARK_CPUS=0-7 ab/bench.sh ~/panetiere origin/main my-branch`, and then
`python3 ab/summary.py ab-out/<UTC time>`.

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
