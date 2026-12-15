# shellcheck shell=bash
# Helpers shared by the weekly and the A/B runs, sourced by them: one run at a
# time, the host's state during a run, and its record in host.txt. They need
# cpus.sh and root.

# Keeps two runs, weekly or A/B, from overlapping.
lock_file=/run/lock/panetiere-benchmark.lock

# Wait up to $1 seconds for the lock, and hold it on file descriptor 9 until
# the shell exits.
take_lock() {
    exec 9>"$lock_file"
    if ! flock --wait "$1" 9; then
        echo "Another run still holds $lock_file after $1 seconds" >&2
        return 1
    fi
}

# The host's state before prepare_host, for restore_host.
declare -A old_governor=()
old_no_turbo=
slices_moved=no
old_system_cpus=
old_user_cpus=

# Prepare the host for a run on CPUs $2 of NUMA node $1: set the frequency
# governor of those CPUs to `performance`; if $3 is `yes`, move the host's own
# processes (system.slice and user.slice) to the other nodes; if $4 is `off`,
# turn off turbo on the whole host. restore_host puts it all back.
prepare_host() {
    local node=$1 cpus=$2 reserve=$3 turbo=$4 cpu policy others
    if [[ $reserve == yes ]]; then
        old_system_cpus=$(systemctl show --property=AllowedCPUs --value system.slice)
        old_user_cpus=$(systemctl show --property=AllowedCPUs --value user.slice)
        slices_moved=yes
        others=$(other_nodes_cpus "$node")
        systemctl set-property --runtime system.slice AllowedCPUs="$others"
        systemctl set-property --runtime user.slice AllowedCPUs="$others"
    fi
    for cpu in $(tr , ' ' <<<"$cpus"); do
        [[ -e /sys/devices/system/cpu/cpu$cpu/cpufreq/scaling_governor ]] || continue
        policy=$(readlink --canonicalize "/sys/devices/system/cpu/cpu$cpu/cpufreq")
        if [[ -z ${old_governor[$policy]+set} ]]; then
            old_governor[$policy]=$(<"$policy/scaling_governor")
            echo performance >"$policy/scaling_governor"
        fi
    done
    if [[ $turbo == off && -w /sys/devices/system/cpu/intel_pstate/no_turbo ]]; then
        old_no_turbo=$(</sys/devices/system/cpu/intel_pstate/no_turbo)
        echo 1 >/sys/devices/system/cpu/intel_pstate/no_turbo
    fi
}

# Put the host back as it was before prepare_host, as far as it can.
restore_host() {
    local policy
    for policy in "${!old_governor[@]}"; do
        echo "${old_governor[$policy]}" >"$policy/scaling_governor" || true
    done
    if [[ -n $old_no_turbo ]]; then
        echo "$old_no_turbo" >/sys/devices/system/cpu/intel_pstate/no_turbo || true
    fi
    if [[ $slices_moved == yes ]]; then
        systemctl set-property --runtime system.slice AllowedCPUs="$old_system_cpus" || true
        systemctl set-property --runtime user.slice AllowedCPUs="$old_user_cpus" || true
    fi
}

# Print the first $2 CPUs of the list $1, the ones a benchmark with $2
# threads runs on; fail if the list has fewer.
first_cpus() {
    local first
    first=$(tr , '\n' <<<"$1" | head --lines="$2" | paste --serial --delimiters=,)
    if (( $(tr , '\n' <<<"$first" | wc --lines) < $2 )); then
        echo "The container has fewer than $2 CPUs: $1" >&2
        return 1
    fi
    echo "$first"
}

# Set the array paper_env to the PAPER_* variables of this shell, except
# PAPER_CSV, as `--env NAME=value` arguments for `incus exec`. Commits from
# before the variables were renamed read the old names, so those get the same
# values, unless they are set themselves.
set_paper_env() {
    local -A old_names=([PAPER_REPETITIONS]=PAPER_REPS [PAPER_MESSAGE_BYTES]=PAPER_MSG_BYTES)
    local variable old
    paper_env=()
    for variable in $(compgen -e PAPER_); do
        [[ $variable != PAPER_CSV ]] || continue
        paper_env+=(--env "$variable=${!variable}")
        old=${old_names[$variable]:-}
        if [[ -n $old && -z ${!old+set} ]]; then
            paper_env+=(--env "$old=${!variable}")
        fi
    done
}

# Stop what the user `benchmark` runs in container $1. Stopping a script on
# the host stops only its `incus exec`, not the commands in the container.
stop_benchmark() {
    incus exec "$1" -- pkill --uid benchmark || true
}

# Print the value of field $1 for the first CPU in /proc/cpuinfo.
cpuinfo() {
    grep --max-count=1 "^$1" /proc/cpuinfo | cut --delimiter=: --fields=2- | sed 's/^ *//'
}

# Print the host's state for host.txt; $1 is one of the benchmark's CPUs.
host_info() {
    echo "cpu: $(cpuinfo 'model name')"
    echo "kernel: $(uname --kernel-release)"
    echo "microcode: $(cpuinfo microcode)"
    echo "governor: $(cat "/sys/devices/system/cpu/cpu$1/cpufreq/scaling_governor" 2>/dev/null || echo none)"
    echo "no_turbo: $(cat /sys/devices/system/cpu/intel_pstate/no_turbo 2>/dev/null || echo none)"
    echo "load: $(cat /proc/loadavg)"
    if command -v virsh >/dev/null; then
        echo "running VMs: $(virsh --connect qemu:///system list --name | awk NF | wc --lines)"
    fi
}
