#!/usr/bin/env bash
# shellcheck disable=SC2029 # The commands for ssh are built here, on purpose.
# Starts an A/B run on the benchmark host from another computer, shows its
# progress, and copies its results here.
#
# Usage: remote.sh [-C <Panetière checkout>] [-o <results>] [NAME=value...] <commit> <commit>...
#        remote.sh [-o <results>] --fetch <run>
#
# It resolves the commits in the Panetière checkout (default: the current
# directory) after fetching origin. Commits that no branch on origin contains
# go to the host in a git bundle. It runs ab/host.sh from the host's checkout
# of this repository, and first checks that `ab/` and `host/` there are the
# same as here and have no uncommitted changes on either side: the host's
# checkout changes only with a `git pull` there. NAME=value arguments set the
# BENCHMARK_* and PAPER_* settings of host.sh.
#
# The run is named after its start time in UTC. It runs detached, so that a
# dropped connection doesn't stop it, and Ctrl-C here stops only the waiting;
# `--fetch <run>` then shows its state and copies what it has written. Once the
# run has ended, its results move from the host to <results>/<run>/.
#
# Settings:
#   AB_HOST       the host, as ssh reaches it, for example user@host (required)
#   AB_RESULTS    the folder for the results, outside this repository; -o
#                 overrides it (one of the two is required)
#   AB_CHECKOUT   the host's checkout of this repository
#                 (/var/lib/panetiere-benchmark/panetiere-benchmarks)
#   AB_RUNS       the runs' folders on the host (/var/lib/panetiere-benchmark/ab)
#
# On the host, the user needs sudo without a password.
set -euo pipefail

here=$(dirname "$(readlink --canonicalize "$0")")
usage() {
    sed --quiet '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2
}

panetiere=.
results=${AB_RESULTS:-}
fetch=
arguments=()
while (( $# > 0 )); do
    case $1 in
        -C) panetiere=$2; shift 2 ;;
        -o) results=$2; shift 2 ;;
        --fetch) fetch=$2; shift 2 ;;
        -h | --help) usage; exit 0 ;;
        *) arguments+=("$1"); shift ;;
    esac
done

host=${AB_HOST:?"Set AB_HOST to the benchmark host, for example user@host"}
checkout=${AB_CHECKOUT:-/var/lib/panetiere-benchmark/panetiere-benchmarks}
runs=${AB_RUNS:-/var/lib/panetiere-benchmark/ab}
# The same, quoted for the shell on the host.
checkout_quoted=$(printf '%q' "$checkout")
runs_quoted=$(printf '%q' "$runs")
if [[ -z $results ]]; then
    echo "Set AB_RESULTS or pass -o <folder> for the results" >&2
    exit 2
fi
results=$(realpath --canonicalize-missing "$results")
repository=$(git -C "$here" rev-parse --show-toplevel)
if [[ $results/ == "$repository"/* ]]; then
    echo "The results must not go into this repository: $results" >&2
    exit 2
fi

# Copy the run's folder here. Once the run has ended, its files move: they are
# removed from the host. Prints the run's state, and returns its exit status,
# or 3 if it is still running.
fetch_results() {
    local run=$1 local_folder=$results/$1 status
    mkdir --parents "$local_folder"
    if ssh "$host" "sudo test -e $runs_quoted/$run/exit-status"; then
        rsync --archive --rsync-path='sudo rsync' --remove-source-files \
            "$host:$runs_quoted/$run/" "$local_folder/"
        ssh "$host" "sudo find $runs_quoted/$run -depth -type d -empty -delete"
        status=$(<"$local_folder/exit-status")
        echo "Run $run ended with status $status; results in $local_folder" >&2
        return "$status"
    fi
    rsync --archive --rsync-path='sudo rsync' "$host:$runs_quoted/$run/" "$local_folder/"
    echo "Run $run is still running; its log so far is in $local_folder/run.log" >&2
    tail --lines=3 "$local_folder/run.log" >&2
    return 3
}
if [[ -n $fetch ]]; then
    fetch_results "$fetch"
    exit
fi

settings=() commits=()
for argument in ${arguments[@]+"${arguments[@]}"}; do
    if [[ $argument =~ ^(BENCHMARK|PAPER)_[A-Z_]+= ]]; then
        settings+=("$argument")
    elif [[ $argument == *=* ]]; then
        echo "Only BENCHMARK_* and PAPER_* settings go to the host: $argument" >&2
        exit 2
    else
        commits+=("$argument")
    fi
done
if (( ${#commits[@]} < 2 )); then
    usage
    exit 2
fi

# The scripts the host runs must be the ones here.
if [[ -n $(git -C "$repository" status --porcelain -- ab host) ]]; then
    echo "ab/ or host/ has uncommitted changes here; commit them first" >&2
    exit 1
fi
here_trees=$(git -C "$repository" rev-parse HEAD:ab HEAD:host)
host_state=$(ssh "$host" "sudo git -C $checkout_quoted status --porcelain -- ab host;
    echo --; sudo git -C $checkout_quoted rev-parse HEAD:ab HEAD:host")
if [[ ${host_state%%--*} != $'' ]]; then
    echo "ab/ or host/ has uncommitted changes in $host:$checkout" >&2
    exit 1
fi
host_trees=${host_state#*--$'\n'}
if [[ $host_trees != "$here_trees" ]]; then
    echo "ab/ and host/ differ between here and $host:$checkout:" >&2
    paste <(printf 'ab/\nhost/\n') <(echo "$here_trees") <(echo "$host_trees") \
        | awk '{ printf "  %-6s here %.12s, host %.12s\n", $1, $2, $3 }' >&2
    echo "Run git pull there, or check out the same commit here." >&2
    exit 1
fi

git -C "$panetiere" fetch --quiet origin
hashes=() missing=()
for commit in "${commits[@]}"; do
    hash=$(git -C "$panetiere" rev-parse --verify --quiet "$commit^{commit}") || {
        echo "Unknown commit: $commit" >&2
        exit 1
    }
    hashes+=("$hash")
    if [[ -z $(git -C "$panetiere" for-each-ref --count=1 --contains "$hash" refs/remotes/origin) ]]; then
        missing+=("$hash")
    fi
done

run=$(date --utc +%Y-%m-%dT%H%M%SZ)
folder=$runs/$run
folder_quoted=$runs_quoted/$run
# Without --parents, so that two runs never share a folder.
ssh "$host" "sudo mkdir --parents $runs_quoted && sudo mkdir $folder_quoted"
# Until the run has started, a failure removes its folder again.
started=no
work=
# shellcheck disable=SC2317,SC2329 # Called by the EXIT trap.
clean_up() {
    [[ -z $work ]] || rm --recursive --force "$work"
    if [[ $started == no ]]; then
        ssh "$host" "sudo rm --recursive --force $folder_quoted" || true
    fi
}
trap clean_up EXIT

if (( ${#missing[@]} > 0 )); then
    echo "Not on origin, sent in a bundle: ${missing[*]}" >&2
    work=$(mktemp --directory)
    # A bundle needs refs. They go into a throwaway clone that shares the
    # checkout's objects, so the checkout itself gets none.
    common=$(cd "$panetiere" && realpath "$(git rev-parse --git-common-dir)")
    git clone --quiet --bare --shared "$common" "$work/clone"
    refs=()
    for hash in "${missing[@]}"; do
        git -C "$work/clone" update-ref "refs/ab/$hash" "$hash"
        refs+=("refs/ab/$hash")
    done
    # Only what origin doesn't have; the host fetches the rest from origin.
    mapfile -t on_origin < <(git -C "$panetiere" for-each-ref --format='^%(objectname)' refs/remotes/origin)
    git -C "$work/clone" bundle create --quiet "$work/ab.bundle" "${refs[@]}" "${on_origin[@]}"
    rsync --archive --rsync-path='sudo rsync' "$work/ab.bundle" "$host:$folder_quoted/"
fi

# The job runs as root, as only root can write to the run's folder. It
# outlives a signal to its process group, so that exit-status is always
# written: host.sh ends on the signal and puts the host back, and the job
# records how it ended.
job=$(printf '%q ' env ${settings[@]+"${settings[@]}"} "$checkout/ab/host.sh" "$folder" "${hashes[@]}")
job="trap true TERM INT HUP; $job > $folder_quoted/run.log 2>&1; echo \$? > $folder_quoted/exit-status"
ssh "$host" "sudo setsid nohup bash -c $(printf '%q' "$job") > /dev/null 2>&1 < /dev/null &"
# The job writes run.log at once; without it, the run didn't start.
for _ in $(seq 10); do
    if ssh "$host" "sudo test -e $folder_quoted/run.log"; then
        started=yes
        break
    fi
    sleep 1
done
if [[ $started == no ]]; then
    echo "The run didn't start on $host" >&2
    exit 1
fi
echo "Started $run on $host; Ctrl-C stops only the waiting (then: $0 --fetch $run)" >&2

seen=0
while sleep 30; do
    if ! output=$(ssh "$host" "sudo tail --lines=+$((seen + 1)) $folder_quoted/run.log 2>/dev/null;
        sudo test -e $folder_quoted/exit-status && echo __ended__; true"); then
        echo "Could not reach $host; trying again" >&2
        continue
    fi
    ended=no
    if [[ $output == __ended__ || $output == *$'\n'__ended__ ]]; then
        ended=yes
        output=${output%__ended__}
    fi
    if [[ -n $output ]]; then
        printf '%s\n' "$output" | sed '/^$/d' >&2
        seen=$((seen + $(printf '%s' "$output" | grep --count '')))
    fi
    [[ $ended == no ]] || break
done
fetch_results "$run"
