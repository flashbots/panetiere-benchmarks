#!/usr/bin/env bash
# Sets up the benchmark host: Incus, the container, the deploy key and the
# systemd units. Run it as root, from the checkout that README.md sets up. It
# skips what is set up already, so it can run again. It doesn't turn on the
# timer: that comes after the steps on GitHub.
set -euo pipefail

here=$(dirname "$(readlink --canonicalize "$0")")
name=${BENCHMARK_CONTAINER:-panetiere-benchmark}
deploy_key=${BENCHMARK_DEPLOY_KEY:-/etc/panetiere-benchmark/deploy_key}

if ! incus storage show default >/dev/null 2>&1; then
    incus admin init --preseed <"$here/incus-preseed.yaml"
fi

if ! incus info "$name" >/dev/null 2>&1; then
    "$here/create-container.sh"
fi

if [[ ! -e $deploy_key ]]; then
    install --directory --mode=700 "$(dirname "$deploy_key")"
    ssh-keygen -q -t ed25519 -N '' -C panetiere-benchmark -f "$deploy_key"
fi

for unit in panetiere-benchmark.service panetiere-benchmark.timer; do
    if [[ ! -e /etc/systemd/system/$unit ]]; then
        systemctl link "$here/$unit"
    fi
done

echo "Add this deploy key on GitHub, with write access:"
cat "$deploy_key.pub"
