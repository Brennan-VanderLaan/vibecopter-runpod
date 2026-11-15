#!/bin/bash
set -Euo pipefail
umask 077
if [[ $# -gt 0 && -n "$1" && "$1" != serve ]]; then
    exec "$@"
fi
# Direct SSH must not depend on non-essential steps. Volume ownership and optional folders only
# warn (RunPod network volumes may refuse chown/chmod); sshd starts whenever one valid key exists.
warn() { echo "TESTBOX WARNING: $*" >&2; }
echo 'Test box startup beginning.'

# --- Collect public keys -------------------------------------------------------------------------
# Sources: PUBLIC_KEY (RunPod injection; may hold several keys, newline- or space-joined, or with a
# literal "\n"), PUBLIC_KEYS, SSH_PUBLIC_KEY, and a persistent /workspace/.ssh/authorized_keys.
raw=""
for v in PUBLIC_KEY PUBLIC_KEYS SSH_PUBLIC_KEY; do
    if [[ -n "${!v:-}" ]]; then raw+="${!v}"$'\n'; fi
done
if [[ -r /workspace/.ssh/authorized_keys ]]; then raw+="$(cat /workspace/.ssh/authorized_keys)"$'\n'; fi
unset PUBLIC_KEY PUBLIC_KEYS SSH_PUBLIC_KEY

keys_file=$(mktemp)
valid=0
# Normalise CRLF and literal \n, and split several keys on one line before each key type token.
printf '%s' "$raw" | tr -d '\r' | sed 's/\\n/\n/g' \
  | sed -E 's/[[:space:]]+((ssh-(ed25519|rsa|dss)|ecdsa-sha2-nistp(256|384|521)|sk-(ssh-ed25519|ecdsa-sha2-nistp256)@openssh\.com)[[:space:]])/\n\1/g' \
  | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' > "$keys_file.all"
while IFS= read -r line; do
    [[ -z "$line" || "$line" == \#* ]] && continue
    if fp=$(printf '%s\n' "$line" | ssh-keygen -l -f - 2>/dev/null); then
        printf '%s\n' "$line" >> "$keys_file"
        valid=$((valid + 1))
        echo "Accepted key: ${fp}"
    else
        warn "skipped one line that is not a valid SSH public key"
    fi
done < "$keys_file.all"
rm -f "$keys_file.all"

if [[ "$valid" -eq 0 ]]; then
    rm -f "$keys_file"
    echo 'No valid SSH public key (PUBLIC_KEY unset or invalid). Direct SSH is disabled; authenticated RunPod gateway access remains available. Set PUBLIC_KEY (or add /workspace/.ssh/authorized_keys) and restart to enable port 22.' >&2
    exec sleep infinity
fi

# --- Install keys (essential) --------------------------------------------------------------------
mkdir -p /root/.ssh /home/tester/.ssh /run/sshd
install -m 600 "$keys_file" /root/.ssh/authorized_keys
install -m 600 -o tester -g tester "$keys_file" /home/tester/.ssh/authorized_keys
rm -f "$keys_file"
chmod 700 /root/.ssh /home/tester/.ssh
chown tester:tester /home/tester/.ssh
chmod 755 /run/sshd

# --- Workspace folders (non-essential) ------------------------------------------------------------
# /workspace is the persistent volume: never chown it recursively or chmod the mount itself.
for d in game runs src profiles; do
    mkdir -p "/workspace/$d" 2>/dev/null || warn "could not create /workspace/$d"
    chown tester:tester "/workspace/$d" 2>/dev/null || warn "could not chown /workspace/$d (network volume?)"
done
chmod 700 /workspace/runs /workspace/profiles 2>/dev/null || warn "could not chmod /workspace/runs or /workspace/profiles"

# --- sshd (essential) ----------------------------------------------------------------------------
ssh-keygen -A >/dev/null
echo 'Validating direct SSH configuration.'
if ! /usr/sbin/sshd -t; then
    echo 'TESTBOX STARTUP FAILED: sshd configuration is invalid. Keeping container alive for authenticated RunPod gateway recovery.' >&2
    exec sleep infinity
fi
echo "Test box ready. SSH on port 22 for root and tester (${valid} key(s)); persistent files /workspace; run games as tester."
exec /usr/sbin/sshd -D -e
