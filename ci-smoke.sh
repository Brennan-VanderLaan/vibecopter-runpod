#!/bin/bash
set -euo pipefail
image=${1:?image required}
tmp=$(mktemp -d)
name=testbox-ci-${RANDOM}-$$
recovery_name=${name}-recovery
cleanup() { docker rm -f "$name" "$recovery_name" >/dev/null 2>&1 || true; rm -rf "$tmp"; }
trap cleanup EXIT
docker run --rm "$image" bash -c 'test ! -f /etc/ssh/ssh_host_ed25519_key; bash -n /usr/local/bin/testbox-entrypoint /usr/local/bin/run-game'
docker run --rm --user tester --workdir /tmp "$image" python3 -B -m unittest discover -s /opt/vibecopter/tests -v
# Missing or malformed keys keep the pod alive and sshd still runs (key-only, so nobody can log in
# until a key arrives); the platform may inject keys after startup.
for mode in no-key invalid-key no-command empty-command; do
    args=()
    command=()
    if [[ "$mode" == invalid-key ]]; then args=(-e 'PUBLIC_KEY=not-a-public-key'); fi
    if [[ "$mode" == no-command ]]; then args=(--entrypoint /bin/bash); command=(-c 'exec /start.sh'); fi
    if [[ "$mode" == empty-command ]]; then command=(''); fi
    docker run -d --name "$recovery_name" "${args[@]}" "$image" "${command[@]}"
    sleep 2
    test "$(docker inspect -f '{{.State.Running}}' "$recovery_name")" = true
    docker exec "$recovery_name" bash -c 'pgrep -x sshd >/dev/null; /usr/sbin/sshd -T | grep -Fx "passwordauthentication no"'
    docker logs "$recovery_name"
    docker rm -f "$recovery_name"
done
ssh-keygen -q -t ed25519 -N '' -f "$tmp/key"
docker run -d --name "$name" -e "PUBLIC_KEY=$(cat "$tmp/key.pub")" -p 127.0.0.1::22 "$image"
port=$(docker port "$name" 22/tcp | cut -d: -f2)
opts=(-i "$tmp/key" -o BatchMode=yes -o ConnectTimeout=2 -o StrictHostKeyChecking=accept-new -o "UserKnownHostsFile=$tmp/known_hosts" -p "$port")
ready=false
for attempt in $(seq 1 20); do
    if ssh "${opts[@]}" tester@127.0.0.1 'test "$(id -u)" = 1000'; then ready=true; break; fi
    sleep 1
done
if [[ "$ready" != true ]]; then docker logs "$name"; exit 1; fi
ssh "${opts[@]}" root@127.0.0.1 '/usr/sbin/sshd -T | grep -Fx "passwordauthentication no"; test -w /workspace/game; run-game --lane smoke --timeout 10 /bin/true'
ssh "${opts[@]}" tester@127.0.0.1 'test -w /workspace/game; test -w /workspace/runs; run-game --lane smoke --timeout 10 /bin/true; ! run-game --lane gpu --timeout 10 /bin/true'
docker logs "$name"
docker rm -f "$name" >/dev/null

# RunPod may inject several account keys in one PUBLIC_KEY (space- or newline-joined, CRLF, or a
# literal \n), including lines that are not keys. Direct SSH must still come up with the valid ones.
ssh-keygen -q -t ed25519 -N '' -f "$tmp/other"
multi="$(cat "$tmp/other.pub") not-a-key-line $(cat "$tmp/key.pub")"$'\r\n'"garbage"
for variant in space newline literal; do
    case "$variant" in
        space)   value="$multi" ;;
        newline) value="$(cat "$tmp/other.pub")"$'\n'"junk"$'\n'"$(cat "$tmp/key.pub")" ;;
        literal) value="$(cat "$tmp/other.pub")\\n$(cat "$tmp/key.pub")" ;;
    esac
    docker run -d --name "$name" -e "PUBLIC_KEY=$value" -p 127.0.0.1::22 "$image"
    port=$(docker port "$name" 22/tcp | cut -d: -f2)
    opts=(-i "$tmp/key" -o BatchMode=yes -o ConnectTimeout=2 -o StrictHostKeyChecking=no -o "UserKnownHostsFile=/dev/null" -p "$port")
    ready=false
    for attempt in $(seq 1 20); do
        if ssh "${opts[@]}" root@127.0.0.1 'test "$(wc -l < /root/.ssh/authorized_keys)" -eq 2'; then ready=true; break; fi
        sleep 1
    done
    if [[ "$ready" != true ]]; then echo "multi-key variant $variant failed"; docker logs "$name"; exit 1; fi
    docker rm -f "$name" >/dev/null
done

# No key at startup, key injected later into /root/.ssh/authorized_keys (as a platform agent might):
# root logs in at once, tester after the sync loop (<= ~10 s).
docker run -d --name "$name" -p 127.0.0.1::22 "$image"
port=$(docker port "$name" 22/tcp | cut -d: -f2)
opts=(-i "$tmp/key" -o BatchMode=yes -o ConnectTimeout=2 -o StrictHostKeyChecking=no -o "UserKnownHostsFile=/dev/null" -p "$port")
sleep 2
if ssh "${opts[@]}" root@127.0.0.1 true 2>/dev/null; then echo "login without any key must fail"; exit 1; fi
docker exec -i "$name" bash -c "cat > /root/.ssh/authorized_keys" < "$tmp/key.pub"
ssh "${opts[@]}" root@127.0.0.1 true
ready=false
for attempt in $(seq 1 30); do
    if ssh "${opts[@]}" tester@127.0.0.1 true 2>/dev/null; then ready=true; break; fi
    sleep 1
done
if [[ "$ready" != true ]]; then echo "late key never reached tester"; docker logs "$name"; exit 1; fi
docker rm -f "$name" >/dev/null

# A key in a differently named environment variable is still found.
docker run -d --name "$name" -e "RUNPOD_SSH_PUBLIC_KEY=$(cat "$tmp/key.pub")" -p 127.0.0.1::22 "$image"
port=$(docker port "$name" 22/tcp | cut -d: -f2)
opts=(-i "$tmp/key" -o BatchMode=yes -o ConnectTimeout=2 -o StrictHostKeyChecking=no -o "UserKnownHostsFile=/dev/null" -p "$port")
ready=false
for attempt in $(seq 1 20); do
    if ssh "${opts[@]}" tester@127.0.0.1 true 2>/dev/null; then ready=true; break; fi
    sleep 1
done
if [[ "$ready" != true ]]; then echo "env-var key not picked up"; docker logs "$name"; exit 1; fi
docker rm -f "$name" >/dev/null

# Workspace setup failures (e.g. a network volume refusing chown) must not stop direct SSH.
docker run -d --name "$name" -e "PUBLIC_KEY=$(cat "$tmp/key.pub")" --tmpfs /workspace:ro -p 127.0.0.1::22 "$image"
port=$(docker port "$name" 22/tcp | cut -d: -f2)
opts=(-i "$tmp/key" -o BatchMode=yes -o ConnectTimeout=2 -o StrictHostKeyChecking=no -o "UserKnownHostsFile=/dev/null" -p "$port")
ready=false
for attempt in $(seq 1 20); do
    if ssh "${opts[@]}" root@127.0.0.1 true; then ready=true; break; fi
    sleep 1
done
if [[ "$ready" != true ]]; then echo "read-only workspace blocked SSH"; docker logs "$name"; exit 1; fi
docker logs "$name" 2>&1 | grep -F 'TESTBOX WARNING'
docker rm -f "$name" >/dev/null
