#!/bin/bash
set -Euo pipefail
umask 077
if [[ $# -gt 0 && -n "$1" && "$1" != serve ]]; then
    exec "$@"
fi
# Direct SSH always starts (public-key only, passwords disabled). Keys may arrive in PUBLIC_KEY, in any
# other environment variable that holds an SSH public key, in /workspace/.ssh/authorized_keys, or be
# written into /root/.ssh/authorized_keys by the platform after the container has started; a small
# background loop keeps the tester user's keys in step. Non-essential steps only warn.
warn() { echo "TESTBOX WARNING: $*" >&2; }
echo 'Test box startup beginning.'
KEYRE='(ssh-(ed25519|rsa|dss)|ecdsa-sha2-nistp(256|384|521)|sk-(ssh-ed25519|ecdsa-sha2-nistp256)@openssh\.com)'

# Diagnostics: names (never values) of variables that look key- or platform-related.
names=$(env | cut -d= -f1 | grep -E '^(RUNPOD_|PUBLIC_KEY|PUBLIC_KEYS|SSH_|JUPYTER_PASSWORD)' | sort | tr '\n' ' ')
echo "Environment names seen: ${names:-none}"

# --- Collect public keys -------------------------------------------------------------------------
raw=""
while IFS= read -r -d '' entry; do
    value=${entry#*=}
    if [[ "$value" =~ $KEYRE ]]; then raw+="$value"$'\n'; echo "Key material found in ${entry%%=*}"; fi
done < <(env -0)
for f in /workspace/.ssh/authorized_keys /root/.ssh/authorized_keys; do
    if [[ -r "$f" ]]; then raw+="$(cat "$f")"$'\n'; echo "Key material read from $f"; fi
done
unset PUBLIC_KEY PUBLIC_KEYS SSH_PUBLIC_KEY

normalise() {  # stdin: raw text -> stdout: one candidate key per line
    tr -d '\r' | sed 's/\\n/\n/g' \
      | sed -E "s/[[:space:]]+(${KEYRE}[[:space:]])/\n\1/g" \
      | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//'
}
keys_file=$(mktemp)
valid=0
while IFS= read -r line; do
    [[ -z "$line" || "$line" == \#* ]] && continue
    if grep -qxF -- "$line" "$keys_file" 2>/dev/null; then continue; fi
    if fp=$(printf '%s\n' "$line" | ssh-keygen -l -f - 2>/dev/null); then
        printf '%s\n' "$line" >> "$keys_file"; valid=$((valid + 1)); echo "Accepted key: ${fp}"
    else
        warn "skipped one line that is not a valid SSH public key"
    fi
done < <(printf '%s' "$raw" | normalise)

# --- Install keys (essential) --------------------------------------------------------------------
mkdir -p /root/.ssh /home/tester/.ssh /run/sshd
install -m 600 "$keys_file" /root/.ssh/authorized_keys
install -m 600 -o tester -g tester "$keys_file" /home/tester/.ssh/authorized_keys
rm -f "$keys_file"
chmod 700 /root/.ssh /home/tester/.ssh
chown tester:tester /home/tester/.ssh
chmod 755 /run/sshd
if [[ "$valid" -eq 0 ]]; then
    warn "no SSH public key yet. sshd still starts (key-only); add one to PUBLIC_KEY, /workspace/.ssh/authorized_keys or /root/.ssh/authorized_keys and it takes effect without a restart."
fi

# --- Workspace folders (non-essential) ------------------------------------------------------------
# /workspace is the persistent volume: never chown it recursively or chmod the mount itself.
for d in game runs src profiles; do
    mkdir -p "/workspace/$d" 2>/dev/null || warn "could not create /workspace/$d"
    chown tester:tester "/workspace/$d" 2>/dev/null || warn "could not chown /workspace/$d (network volume?)"
done
chmod 700 /workspace/runs /workspace/profiles 2>/dev/null || warn "could not chmod /workspace/runs or /workspace/profiles"

# --- Keep tester's keys in step with root's and the persistent file (late platform injection) ----
(
    while sleep 10; do
        merged=$( { cat /root/.ssh/authorized_keys 2>/dev/null; cat /workspace/.ssh/authorized_keys 2>/dev/null; } | normalise | awk 'NF && !seen[$0]++' )
        current=$(cat /home/tester/.ssh/authorized_keys 2>/dev/null)
        if [[ -n "$merged" && "$merged" != "$current" ]]; then
            printf '%s\n' "$merged" > /home/tester/.ssh/authorized_keys.new \
              && chown tester:tester /home/tester/.ssh/authorized_keys.new \
              && chmod 600 /home/tester/.ssh/authorized_keys.new \
              && mv /home/tester/.ssh/authorized_keys.new /home/tester/.ssh/authorized_keys \
              && echo "Synced $(printf '%s\n' "$merged" | wc -l) key(s) to tester."
            if ! cmp -s <(printf '%s\n' "$merged") /root/.ssh/authorized_keys; then
                printf '%s\n' "$merged" > /root/.ssh/authorized_keys.new && chmod 600 /root/.ssh/authorized_keys.new \
                  && mv /root/.ssh/authorized_keys.new /root/.ssh/authorized_keys
            fi
        fi
    done
) &

# --- sshd (essential) ----------------------------------------------------------------------------
ssh-keygen -A >/dev/null
echo 'Validating direct SSH configuration.'
if ! /usr/sbin/sshd -t; then
    echo 'TESTBOX STARTUP FAILED: sshd configuration is invalid. Keeping container alive for authenticated RunPod gateway recovery.' >&2
    exec sleep infinity
fi
echo "Test box ready. SSH on port 22 for root and tester (${valid} key(s) at start); persistent files /workspace; run games as tester."
exec /usr/sbin/sshd -D -e
