#!/usr/bin/env bash
# Synchronizes this static site to its dedicated webroot over SSH.
# rsync --delete is scoped to the validated FTP_SERVER_DIR.

set -euo pipefail

fail() {
  echo "::error::$*" >&2
  exit 1
}

[[ -n "${FTP_SERVER:-}" ]] || fail "Set the FTP_SERVER repository variable."
[[ "$FTP_SERVER" != "SET_ME_FTP_SERVER" ]] || fail "Replace the FTP_SERVER placeholder."
[[ -n "${FTP_USERNAME:-}" ]] || fail "Set the FTP_USERNAME repository secret."
[[ -n "${FTP_PASSWORD:-}" ]] || fail "Set the FTP_PASSWORD repository secret."
[[ -n "${FTP_SERVER_DIR:-}" ]] || fail "Set the FTP_SERVER_DIR repository variable."
[[ "$FTP_SERVER_DIR" != "SET_ME_FTP_SERVER_DIR" ]] || fail "Replace the FTP_SERVER_DIR placeholder."

FTP_PORT="${FTP_PORT:-22}"
[[ "$FTP_PORT" =~ ^[0-9]{1,5}$ ]] || fail "FTP_PORT must be a valid port number."
port_number=$((10#$FTP_PORT))
((port_number >= 1 && port_number <= 65535)) || fail "FTP_PORT must be between 1 and 65535."

remote_path="$FTP_SERVER_DIR"
[[ "$remote_path" == /* ]] || fail "FTP_SERVER_DIR must be an absolute path."
[[ "$remote_path" != *".."* ]] || fail "FTP_SERVER_DIR must not contain traversal components."
normalized="${remote_path%/}"
[[ -n "$normalized" ]] || fail "FTP_SERVER_DIR must not be the filesystem root."

if ! command -v sshpass >/dev/null 2>&1; then
  fail "sshpass is required for password-based SSH authentication."
fi

site_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
workdir="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/tomislav-deploy.XXXXXX")"
trap 'rm -rf "$workdir"' EXIT

known_hosts="$workdir/known_hosts"
if ! ssh-keyscan -p "$FTP_PORT" -H "$FTP_SERVER" > "$known_hosts" 2>/dev/null; then
  fail "ssh-keyscan failed for $FTP_SERVER:$FTP_PORT."
fi
[[ -s "$known_hosts" ]] || fail "ssh-keyscan returned no host key for $FTP_SERVER:$FTP_PORT."

ssh_opts=(
  -o "UserKnownHostsFile=$known_hosts"
  -o "StrictHostKeyChecking=yes"
  -o "PubkeyAuthentication=no"
  -o "PreferredAuthentications=password,keyboard-interactive"
  -o "BatchMode=no"
  -p "$FTP_PORT"
)

remote="$FTP_USERNAME@$FTP_SERVER"
export SSHPASS="$FTP_PASSWORD"
unset FTP_PASSWORD
ssh_command=(sshpass -e ssh "${ssh_opts[@]}")

if ! remote_home="$("${ssh_command[@]}" "$remote" 'printf %s "$HOME"')"; then
  fail "SSH password authentication or connectivity failed for $remote."
fi
[[ -n "$remote_home" ]] || fail "Could not determine the remote home directory."
[[ "$normalized" != "${remote_home%/}" ]] ||
  fail "FTP_SERVER_DIR must be a dedicated directory, not the home directory."

if ! "${ssh_command[@]}" "$remote" "test -d $(printf '%q' "$normalized")"; then
  fail "Remote site directory does not exist or cannot be accessed: $normalized."
fi

rsync -az --delete \
  --exclude='**/.git*' \
  --exclude='**/.git*/**' \
  --exclude='**/.github/**' \
  --exclude='**/node_modules/**' \
  --exclude='**/.DS_Store' \
  --exclude='**/.gitignore' \
  -e "sshpass -e ssh ${ssh_opts[*]}" \
  "$site_dir/" \
  "$remote:$normalized/"

quoted_path="$(printf '%q' "$normalized")"
permission_command="find $quoted_path -type d -exec chmod 755 {} + && find $quoted_path -type f -exec chmod 644 {} +"
if ! "${ssh_command[@]}" "$remote" "$permission_command"; then
  fail "Could not normalize permissions in the remote site directory."
fi

echo "Static site deployment complete."
