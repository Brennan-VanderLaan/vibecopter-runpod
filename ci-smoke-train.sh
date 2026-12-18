#!/bin/bash
# CPU-safe checks for the trainer image: libraries import and step on CPU, non-root user, key-only SSH.
set -euo pipefail
image=${1:?image required}
tmp=$(mktemp -d)
name=trainer-ci-${RANDOM}-$$
cleanup() { docker rm -f "$name" >/dev/null 2>&1 || true; rm -rf "$tmp"; }
trap cleanup EXIT
docker run --rm --user tester --workdir /tmp "$image" python3 -I /opt/vibecopter/train_probe.py --cpu
docker run --rm "$image" bash -c 'bash -n /usr/local/bin/testbox-entrypoint; test ! -f /etc/ssh/ssh_host_ed25519_key'
ssh-keygen -q -t ed25519 -N '' -f "$tmp/key"
docker run -d --name "$name" -e "PUBLIC_KEY=$(cat "$tmp/key.pub")" -p 127.0.0.1::22 "$image"
port=$(docker port "$name" 22/tcp | cut -d: -f2)
opts=(-i "$tmp/key" -o BatchMode=yes -o ConnectTimeout=2 -o StrictHostKeyChecking=no -o "UserKnownHostsFile=/dev/null" -p "$port")
ready=false
for attempt in $(seq 1 20); do
    if ssh "${opts[@]}" tester@127.0.0.1 'test "$(id -u)" = 1000'; then ready=true; break; fi
    sleep 1
done
if [[ "$ready" != true ]]; then docker logs "$name"; exit 1; fi
ssh "${opts[@]}" root@127.0.0.1 '/usr/sbin/sshd -T | grep -Fx "passwordauthentication no"; test -w /workspace/src'
ssh "${opts[@]}" tester@127.0.0.1 'test -w /workspace/src; python3 -c "import jax, mujoco, warp, mujoco_warp; from mujoco import mjx"'
docker logs "$name" | grep -F 'Test box ready'
