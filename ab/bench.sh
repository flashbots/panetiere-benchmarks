#!/usr/bin/env bash
# Benchmarks Panetière commits against each other, or one alone, on a set of
# CPUs.
#
# Usage: bench.sh <Panetière checkout> <commit>...
#
# Builds paper_bench and, with BENCHMARK_SETUP=yes, a program that times the
# setup of the parameters, at each commit in a temporary worktree. Then it runs
# the builds in rotating order for BENCHMARK_ROUNDS rounds, so that drift over
# time affects every commit alike. host.sh runs it in the benchmark container;
# it also runs on its own, for example on a laptop.
#
# Every run is bound to the CPUs BENCHMARK_CPUS, with as many threads, and with
# numactl, if installed, to the memory of NUMA node BENCHMARK_NODE. The setup
# timing runs once more with one thread on the first of those CPUs. The script
# changes no settings of the machine: for steady numbers, keep other work off
# those CPUs and turn turbo off.
#
# It writes everything to BENCHMARK_OUT: a CSV file and a log per commit and
# round, setup.csv with the setup timings, env.txt with the machine's state and
# the toolchains, and commits.txt with the commits in order. summary.py next to
# this script summarizes them.
#
# Settings, all optional:
#   BENCHMARK_ROUNDS    rounds (5)
#   BENCHMARK_SETUP     yes or no: also time the setup (yes)
#   BENCHMARK_CPUS      a CPU list such as 16-23 (the CPUs this process may use)
#   BENCHMARK_NODE      NUMA node for the memory (the node of the first CPU)
#   BENCHMARK_RUSTFLAGS compiler flags for the builds (none)
#   BENCHMARK_OUT       where the results go (ab-out/<UTC time>)
#   PAPER_*             passed to paper_bench; this script sets a smaller grid
#                       than the paper's by default, see below
set -euo pipefail

if (( $# < 2 )); then
    sed --quiet '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2
    exit 2
fi
checkout=$(realpath "$1")
shift

rounds=${BENCHMARK_ROUNDS:-5}
setup=${BENCHMARK_SETUP:-yes}
cpus=${BENCHMARK_CPUS:-$(taskset --cpu-list --pid $$ | sed 's/.*: //')}
threads=$(taskset --cpu-list "$cpus" nproc)
first_cpu=${cpus%%[-,]*}
node=${BENCHMARK_NODE:-$(basename /sys/devices/system/cpu/cpu"$first_cpu"/node* | sed 's/node//')}
export RUSTFLAGS=${BENCHMARK_RUSTFLAGS:-}
if command -v numactl >/dev/null; then
    pinned=(numactl --physcpubind="$cpus" --membind="$node")
    pinned_once=(numactl --physcpubind="$first_cpu" --membind="$node")
else
    node="none (no numactl)"
    pinned=(taskset --cpu-list "$cpus")
    pinned_once=(taskset --cpu-list "$first_cpu")
fi

commits=()
for commit in "$@"; do
    commits+=("$(git -C "$checkout" rev-parse --short=7 "$commit^{commit}")")
done
out=$(realpath --canonicalize-missing "${BENCHMARK_OUT:-ab-out/$(date --utc +%Y-%m-%dT%H%M%SZ)}")
mkdir --parents "$out"
printf '%s\n' "${commits[@]}" >"$out/commits.txt"
work=$(mktemp --directory)
trap 'rm --recursive --force "$work"' EXIT
trap 'exit 1' TERM INT HUP
# The worktrees come from a clone that shares the checkout's objects, so the
# checkout itself is only read.
git clone --quiet --shared --no-checkout "$checkout" "$work/repository"

# A smaller grid than the paper's: enough to see a change, in a few minutes
# per round. Both names of the renamed variables are set, so that commits from
# before and after the rename read the same values.
export PAPER_ENCODINGS=${PAPER_ENCODINGS:-ng,iblt}
export PAPER_CLIENTS=${PAPER_CLIENTS:-100,300}
export PAPER_SERVERS=${PAPER_SERVERS:-16}
export PAPER_MESSAGE_BYTES=${PAPER_MESSAGE_BYTES:-${PAPER_MSG_BYTES:-4096,16384}}
export PAPER_REPETITIONS=${PAPER_REPETITIONS:-${PAPER_REPS:-11}}
export PAPER_MSG_BYTES=$PAPER_MESSAGE_BYTES PAPER_REPS=$PAPER_REPETITIONS

# Times the setup of the parameters with 16 servers and capacity 300 for three
# frame sizes: 11 calls each, printing the median, minimum and maximum in ms.
# At commits with `ProtocolParams::expand`, "setup" is `from_seed` alone, what a
# server pays, and "setup+expand" adds the expansion that a client or the
# recipient pays; at older commits both are the one setup function.
cat >"$work/setup_timing.rs" <<'RUST'
#[allow(unused_imports)]
use panetiere::protocol::{Encoding, ProtocolParams};
#[allow(unused_imports)]
use rand::{Rng, SeedableRng};

fn main() {
    let mut rng = rand_chacha::ChaCha20Rng::from_seed([1; 32]);
    for (name, encoding, frame) in [
        ("NG-16KiB", Encoding::NewtonGirard, 16384usize + 4),
        ("IBLT-16KiB", Encoding::Iblt, 16384 + 4),
        ("NG-1MiB", Encoding::NewtonGirard, (1 << 20) + 4),
    ] {
        let capacity = 300usize;
        for expand in [false, true] {
            let mut times = vec![];
            let mut message_polys = 0;
            for _ in 0..11 {
                let start = std::time::Instant::now();
                let pp = SETUP_CALL;
                if expand {
                    EXPAND_CALL;
                }
                times.push(start.elapsed().as_secs_f64() * 1e3);
                message_polys = pp.message_polys();
            }
            times.sort_by(|a, b| a.partial_cmp(b).unwrap());
            let what = if expand { "setup+expand" } else { "setup" };
            println!("{name},{what},{message_polys},{:.2},{:.2},{:.2}", times[5], times[0], times[10]);
        }
    }
}
RUST

{
    echo "date: $(date --utc --iso-8601=seconds)"
    echo "kernel: $(uname --kernel-release)"
    echo "CPUs: $cpus, $threads threads; memory node $node; single thread on CPU $first_cpu"
    echo "RUSTFLAGS: $RUSTFLAGS"
    echo "rounds: $rounds; setup: $setup"
    echo "grid: $PAPER_ENCODINGS / $PAPER_CLIENTS clients / $PAPER_SERVERS servers / $PAPER_MESSAGE_BYTES bytes / $PAPER_REPETITIONS repetitions"
    for file in /sys/devices/system/cpu/intel_pstate/no_turbo /sys/devices/system/cpu/cpufreq/boost \
        /sys/devices/system/cpu/cpu"$first_cpu"/cpufreq/scaling_driver \
        /sys/devices/system/cpu/cpu"$first_cpu"/cpufreq/scaling_governor \
        /sys/devices/system/cpu/cpu"$first_cpu"/cpufreq/scaling_max_freq; do
        if [[ -r $file ]]; then
            echo "$file: $(<"$file")"
        fi
    done
    echo "load: $(</proc/loadavg)"
    for commit in "${commits[@]}"; do
        echo "commit $commit: $(git -C "$checkout" log --max-count=1 --format='%H %s' "$commit")"
    done
    echo
    lscpu
    if command -v numactl >/dev/null; then
        echo
        numactl --hardware
    fi
} >"$out/env.txt"
if awk -v threads="$threads" '{ exit !($1 > threads / 4) }' /proc/loadavg; then
    echo "Warning: load $(cut --delimiter=' ' --fields=1 /proc/loadavg); the results may be noisy" >&2
fi

export CARGO_TARGET_DIR=$work/target
for commit in "${commits[@]}"; do
    tree=$work/tree-$commit
    git -C "$work/repository" worktree add --quiet --detach "$tree" "$commit"
    echo "Building $commit" >&2
    # The toolchain that the commit's rust-toolchain.toml names.
    (cd "$tree" && rustup toolchain install --no-self-update)
    echo "rustc at $commit: $(cd "$tree" && rustc --version)" >>"$out/env.txt"
    (cd "$tree" && cargo build --quiet --release --locked --package paper_bench)
    cp "$CARGO_TARGET_DIR/release/paper_bench" "$work/bench-$commit"
    if [[ $setup == yes ]]; then
        if grep --quiet 'pub fn from_seed' "$tree/src/protocol/mod.rs"; then
            call='ProtocolParams::from_seed(\&rng.gen(), 16, encoding, capacity, frame)'
        else
            call='ProtocolParams::setup(\&mut rng, 16, encoding, capacity, frame)'
        fi
        if grep --quiet 'pub fn expand' "$tree/src/protocol/mod.rs"; then
            expand='pp.expand()'
        else
            expand='()'
        fi
        sed "s/SETUP_CALL/$call/; s/EXPAND_CALL/$expand/" "$work/setup_timing.rs" \
            >"$tree/examples/zz_setup_timing.rs"
        (cd "$tree" && cargo build --quiet --release --example zz_setup_timing)
        cp "$CARGO_TARGET_DIR/release/examples/zz_setup_timing" "$work/setup-$commit"
    fi
done

count=${#commits[@]}
for round in $(seq "$rounds"); do
    for index in $(seq 0 $((count - 1))); do
        commit=${commits[$(((index + round) % count))]}
        echo "Round $round of $rounds: $commit" >&2
        PAPER_CSV=$out/$commit-$round.csv RAYON_NUM_THREADS=$threads "${pinned[@]}" \
            "$work/bench-$commit" >"$out/$commit-$round.log" 2>&1
        if [[ $setup == yes ]]; then
            RAYON_NUM_THREADS=$threads "${pinned[@]}" "$work/setup-$commit" \
                | sed "s/^/$threads,$commit,/" >>"$out/setup.csv"
            RAYON_NUM_THREADS=1 "${pinned_once[@]}" "$work/setup-$commit" \
                | sed "s/^/1,$commit,/" >>"$out/setup.csv"
        fi
    done
done
echo "Results in $out" >&2
