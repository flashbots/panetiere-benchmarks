#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
# Runs the weekly benchmark in the container that create-container.sh made and
# pushes the results to the `results` branch. Run it as root on the benchmark
# host, from the checkout that README.md sets up; the systemd timer in this
# directory runs it once a week.
#
# While it runs, it sets the CPU frequency governor of the container's CPUs to
# `performance`, turns off turbo on the whole host, and keeps the host's own
# processes off the container's NUMA node, and it puts them back when it ends.
set -euo pipefail

here=$(dirname "$(readlink --canonicalize "$0")")
source "$here/cpus.sh"
source "$here/common.sh"

name=${BENCHMARK_CONTAINER:-panetiere-benchmark}
node=${BENCHMARK_NODE:-1}
threads=${BENCHMARK_THREADS:-8}
ref=${BENCHMARK_REF:-origin/main}
# Measure $ref as it was at this time: `now`, `schedule` for the last time the
# timer fired, or a time such as 2026-11-29T03:00Z to fill in earlier weeks.
as_of=${BENCHMARK_AS_OF:-now}
runs=${BENCHMARK_RUNS:-/var/lib/panetiere-benchmark/runs}
# no: keep the results on the host only.
push=${BENCHMARK_PUSH:-yes}
push_url=${BENCHMARK_PUSH_URL:-git@github.com:flashbots/panetiere-benchmarks.git}
deploy_key=${BENCHMARK_DEPLOY_KEY:-/etc/panetiere-benchmark/deploy_key}
# Seconds to wait for another run, weekly or A/B, to end.
lock_wait=${BENCHMARK_LOCK_WAIT:-3600}
# yes: move system.slice and user.slice off the node during the run.
reserve=${BENCHMARK_RESERVE:-yes}
# off: turn off turbo during the run, for steadier numbers.
turbo=${BENCHMARK_TURBO:-off}
# Compiler flags for the benchmark builds; empty, as in CI.
rustflags=${BENCHMARK_RUSTFLAGS:-}

container_cpus=$(incus config get "$name" limits.cpu)
benchmark_cpus=$(tr , '\n' <<<"$container_cpus" | head --lines="$threads" | paste --serial --delimiters=,)
if (( $(tr , '\n' <<<"$benchmark_cpus" | wc --lines) < threads )); then
    echo "Container $name has fewer than $threads CPUs: $container_cpus" >&2
    exit 1
fi

# Print the last time, up to now, that panetiere-benchmark.timer fired:
# Sundays at 03:00 UTC. Keep the two the same.
last_scheduled() {
    local now today weekday sunday
    now=$(date --utc +%s)
    today=$(date --utc --date="@$now" +%F)
    # Monday is 1 and Sunday 7.
    weekday=$(date --utc --date="@$now" +%u)
    sunday=$(( $(date --utc --date="$today 03:00" +%s) - weekday % 7 * 86400 ))
    if (( sunday > now )); then
        sunday=$((sunday - 7 * 86400))
    fi
    date --utc --date="@$sunday" +%Y-%m-%dT%H:%M:%SZ
}

checkout=$(git -C "$here" rev-parse --show-toplevel)
started=$(date --utc +%Y-%m-%dT%H:%M:%SZ)
backfill=no
case $as_of in
    now) ;;
    schedule) as_of=$(last_scheduled) ;;
    *) backfill=yes ;;
esac
as_of=$(date --utc --date="$as_of" +%Y-%m-%dT%H:%M:%SZ)
# A run is named after the time it measures.
run_name=$(date --utc --date="$as_of" +%Y-%m-%dT%H%MZ)
out=$runs/$run_name
# Don't measure a time that the results branch has already.
if [[ $push == yes ]] && timeout 5m git -C "$checkout" fetch --quiet origin results \
    && git -C "$checkout" cat-file -e "FETCH_HEAD:results/weekly/$run_name" 2>/dev/null; then
    echo "results/weekly/$run_name is on the results branch already" >&2
    exit 1
fi
mkdir --parents "$runs"
# Fails if a run for this time exists already.
mkdir "$out"
{
    echo "as of: $as_of"
    echo "started: $started"
    echo "backfill: $backfill"
} >"$out/host.txt"

# PAPER_* variables set on the host pass through, for a shorter run. Commits
# from before the variables were renamed read the old names, so those get the
# same values.
declare -A old_names=([PAPER_REPETITIONS]=PAPER_REPS [PAPER_MESSAGE_BYTES]=PAPER_MSG_BYTES)
paper_env=()
for variable in $(compgen -e PAPER_); do
    [[ $variable != PAPER_CSV ]] || continue
    paper_env+=(--env "$variable=${!variable}")
    old=${old_names[$variable]:-}
    if [[ -n $old && -z ${!old+set} ]]; then
        paper_env+=(--env "$old=${!variable}")
    fi
done

# Stopping this script stops only `incus exec` on the host, so stop the
# benchmark in the container too, before the host is put back.
# shellcheck disable=SC2317,SC2329 # Called by measure's EXIT trap.
end_measure() {
    incus exec "$name" -- pkill --uid benchmark || true
    rm --recursive --force "$criterion"
    restore_host
}

# Measure in a subshell, so that its output goes to run.log and the host is
# put back when it ends, whatever happens; the results are pushed after that.
measure() {
    set -euo pipefail
    local uid commit
    local -a as_benchmark
    # Not local: end_measure runs after the function has returned.
    criterion=
    take_lock "$lock_wait"
    trap end_measure EXIT
    trap 'exit 1' TERM INT
    prepare_host "$node" "$container_cpus" "$reserve" "$turbo"
    {
        host_info "${benchmark_cpus%%,*}"
        echo "container: $name, CPUs $container_cpus"
        echo "benchmark CPUs: $benchmark_cpus, memory node $node, threads $threads"
        echo "host slices reserved: $reserve"
        echo "RUSTFLAGS: $rustflags"
    } | tee --append "$out/host.txt"

    # `incus exec --user` takes a numeric ID and doesn't set HOME.
    uid=$(incus exec "$name" -- id --user benchmark)
    as_benchmark=(incus exec "$name" --user "$uid" --group "$uid" --cwd /home/benchmark/panetiere
        --env HOME=/home/benchmark)
    "${as_benchmark[@]}" -- git fetch --quiet origin
    commit=$("${as_benchmark[@]}" -- git rev-list --max-count=1 --first-parent --before="$as_of" "$ref")
    if [[ -z $commit ]]; then
        echo "$ref has no commit before $as_of" >&2
        exit 1
    fi
    echo "commit: $commit" | tee --append "$out/host.txt"

    "${as_benchmark[@]}" --env RUSTFLAGS="$rustflags" --env COMMIT="$commit" \
        --env CPUS="$benchmark_cpus" --env NODE="$node" --env THREADS="$threads" \
        "${paper_env[@]}" -- bash -s <<'EOF'
set -euo pipefail
export PATH="$HOME/.cargo/bin:$PATH" CARGO_TERM_COLOR=never
pinned=(numactl --physcpubind="$CPUS" --membind="$NODE" env RAYON_NUM_THREADS="$THREADS")
git checkout --quiet --detach "$COMMIT"
git log --oneline --max-count=1
rustup toolchain install --no-self-update
cargo build --release --locked --package paper_bench
cargo bench --locked --package panetiere --bench ring_kernels --no-run
# Criterion keeps the results of benchmarks that no longer exist.
rm --recursive --force paper_bench.csv target/criterion
"${pinned[@]}" PAPER_CSV=paper_bench.csv target/release/paper_bench
"${pinned[@]}" cargo bench --locked --package panetiere --bench ring_kernels
EOF

    incus file pull "$name/home/benchmark/panetiere/paper_bench.csv" "$out/"
    criterion=$(mktemp --directory)
    incus exec "$name" -- tar --create --directory=/home/benchmark/panetiere/target criterion \
        | tar --extract --directory="$criterion"
    python3 -I "$here/criterion-summary.py" "$criterion/criterion" >"$out/criterion.csv"
}

# Commit the run to the `results` branch and push it. The commit is made in a
# temporary worktree, so the checkout that the scripts run from stays as it is.
publish() {
    local attempt worktree
    # BatchMode: fail instead of asking, as no one is there to answer.
    local -x GIT_SSH_COMMAND="ssh -i $deploy_key -o IdentitiesOnly=yes -o BatchMode=yes \
        -o UserKnownHostsFile=$here/github_known_hosts -o StrictHostKeyChecking=yes"
    local -x GIT_AUTHOR_NAME="Panetière benchmark" GIT_AUTHOR_EMAIL=noreply@flashbots.net
    local -x GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
    git -C "$checkout" worktree prune
    for attempt in 1 2 3; do
        # After a failed push, for example because another run pushed in
        # between, start again from the branch as it is now.
        (( attempt == 1 )) || sleep $((10 * attempt))
        timeout 5m git -C "$checkout" fetch --quiet origin results || continue
        worktree=$(mktemp --directory)
        git -C "$checkout" worktree add --quiet --detach "$worktree" FETCH_HEAD || return 1
        if [[ -e $worktree/results/weekly/$run_name ]]; then
            echo "results/weekly/$run_name is on the results branch already" >&2
            git -C "$checkout" worktree remove --force "$worktree"
            return 1
        fi
        if ! { mkdir --parents "$worktree/results/weekly" \
            && cp --recursive "$out" "$worktree/results/weekly/" \
            && git -C "$worktree" add "results/weekly/$run_name" \
            && git -C "$worktree" commit --quiet --message="results: $run_name, $status"; }; then
            git -C "$checkout" worktree remove --force "$worktree"
            return 1
        fi
        if timeout 5m git -C "$worktree" push --quiet "$push_url" HEAD:refs/heads/results; then
            git -C "$checkout" worktree remove --force "$worktree"
            echo "Pushed results/weekly/$run_name to the results branch"
            return 0
        fi
        git -C "$checkout" worktree remove --force "$worktree"
    done
    echo "Could not push the results" >&2
    return 1
}

interrupted=no
trap 'interrupted=yes' TERM INT
set +e
# tee ignores TERM and INT, so that it keeps logging while measure stops the
# benchmark and puts the host back; it ends when measure does.
(measure) 2>&1 | (trap '' TERM INT; exec tee "$out/run.log")
code=${PIPESTATUS[0]}
set -e

status=ok
if [[ $interrupted == yes ]]; then
    status=interrupted
elif (( code != 0 )); then
    status=failed
fi
echo "status: $status" | tee --append "$out/host.txt"

if [[ $push == yes ]]; then
    publish || code=1
fi
echo "Results in $out"
exit "$code"
