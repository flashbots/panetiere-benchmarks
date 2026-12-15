#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
# Runs an A/B run on the benchmark host: bench.sh in the container that
# host/create-container.sh made, with the host prepared as for the weekly run.
# Run it as root, from the checkout that README.md sets up; remote.sh starts
# it from another computer.
#
# Usage: host.sh <results folder> <commit> <commit>...
#
# The results folder must exist; a git bundle `ab.bundle` in it brings commits
# that aren't on origin. Each commit is anything git resolves in the
# container's checkout of Panetière after fetching origin and the bundle: a
# hash, origin/<branch>, a tag.
#
# It takes the lock that the weekly run takes too, and fails at once if another
# run holds it. It resolves the commits before it changes anything on the host.
# Then it prepares the host like the weekly run, runs bench.sh, copies the
# results into the results folder with host.txt, and writes summary.txt with
# summary.py. When it ends, also after an error, it stops the benchmark in the
# container and puts the host back.
#
# Settings, all optional: BENCHMARK_CONTAINER, BENCHMARK_NODE,
# BENCHMARK_THREADS, BENCHMARK_RESERVE, BENCHMARK_TURBO and
# BENCHMARK_RUSTFLAGS as for the weekly run; BENCHMARK_LOCK_WAIT (0 here);
# BENCHMARK_ROUNDS, BENCHMARK_SETUP and PAPER_* for bench.sh.
set -euo pipefail

here=$(dirname "$(readlink --canonicalize "$0")")
source "$here/../host/cpus.sh"
source "$here/../host/common.sh"

if (( $# < 3 )); then
    sed --quiet '2,/^set -euo/p' "$0" | sed '1d; $d; s/^# \{0,1\}//' >&2
    exit 2
fi
out=$(readlink --canonicalize-existing "$1")
shift
commits=("$@")

name=${BENCHMARK_CONTAINER:-panetiere-benchmark}
node=${BENCHMARK_NODE:-1}
threads=${BENCHMARK_THREADS:-8}
reserve=${BENCHMARK_RESERVE:-yes}
turbo=${BENCHMARK_TURBO:-off}
rustflags=${BENCHMARK_RUSTFLAGS:-}
lock_wait=${BENCHMARK_LOCK_WAIT:-0}
rounds=${BENCHMARK_ROUNDS:-5}
setup=${BENCHMARK_SETUP:-yes}

container_cpus=$(incus config get "$name" limits.cpu)
benchmark_cpus=$(first_cpus "$container_cpus" "$threads")
set_paper_env

# shellcheck disable=SC2317,SC2329 # Called by the EXIT trap.
end() {
    stop_benchmark "$name"
    restore_host
}

take_lock "$lock_wait"
trap end EXIT
trap 'exit 1' TERM INT HUP

# `incus exec --user` takes a numeric ID and doesn't set HOME.
uid=$(incus exec "$name" -- id --user benchmark)
home=/home/benchmark
as_benchmark=(incus exec "$name" --user "$uid" --group "$uid" --cwd "$home/panetiere"
    --env HOME="$home")
incus exec "$name" -- rm --recursive --force "$home/ab"
incus exec "$name" -- install --directory --owner="$uid" --group="$uid" "$home/ab"
incus file push --quiet --uid "$uid" --gid "$uid" "$here/bench.sh" "$name$home/ab/bench.sh"
if [[ -e $out/ab.bundle ]]; then
    incus file push --quiet --uid "$uid" --gid "$uid" "$out/ab.bundle" "$name$home/ab/ab.bundle"
    rm "$out/ab.bundle"
fi

# Resolve the commits to full hashes before changing anything on the host.
mapfile -t hashes < <("${as_benchmark[@]}" -- bash -s "${commits[@]}" <<'EOF'
set -euo pipefail
git fetch --quiet origin
# The weekly run shares this clone, so drop the refs of earlier bundles.
git for-each-ref --format='delete %(refname)' refs/bundle | git update-ref --stdin
if [[ -e ~/ab/ab.bundle ]]; then
    git fetch --quiet --force ~/ab/ab.bundle '+refs/*:refs/bundle/*'
fi
missing=0
for commit in "$@"; do
    git rev-parse --verify --quiet "$commit^{commit}" || {
        echo "Unknown commit: $commit" >&2
        missing=1
    }
done
exit "$missing"
EOF
)
if (( ${#hashes[@]} != ${#commits[@]} )); then
    exit 1
fi

prepare_host "$node" "$container_cpus" "$reserve" "$turbo"
{
    echo "started: $(date --utc +%Y-%m-%dT%H:%M:%SZ)"
    host_info "${benchmark_cpus%%,*}"
    echo "container: $name, CPUs $container_cpus"
    echo "benchmark CPUs: $benchmark_cpus, memory node $node, threads $threads"
    echo "host slices reserved: $reserve"
    echo "commits: ${hashes[*]}"
} | tee "$out/host.txt"

"${as_benchmark[@]}" --env BENCHMARK_CPUS="$benchmark_cpus" --env BENCHMARK_NODE="$node" \
    --env BENCHMARK_ROUNDS="$rounds" --env BENCHMARK_SETUP="$setup" \
    --env BENCHMARK_RUSTFLAGS="$rustflags" --env BENCHMARK_OUT="$home/ab/out" \
    "${paper_env[@]}" -- bash -s "$home/panetiere" "${hashes[@]}" <<'EOF'
export PATH="$HOME/.cargo/bin:$PATH" CARGO_TERM_COLOR=never
exec bash ~/ab/bench.sh "$@"
EOF

incus exec "$name" -- tar --create --directory="$home/ab/out" . | tar --extract --no-same-owner --directory="$out"
# The results are complete without the summary, which summary.py can write
# again elsewhere.
if python3 -I "$here/summary.py" "$out" >"$out/summary.txt"; then
    cat "$out/summary.txt"
else
    echo "Warning: summary.py failed; run it again on the results" >&2
fi
echo "Results in $out"
