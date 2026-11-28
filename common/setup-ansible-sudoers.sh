#!/usr/bin/env bash
# setup-ansible-sudoers.sh — give an automation user passwordless sudo.
# Run once on a new host, as a user that already has sudo:
#   ./setup-ansible-sudoers.sh <username>
set -euo pipefail
user="${1:?usage: $0 <username>}"
id "$user" >/dev/null 2>&1 || { echo "user '$user' does not exist" >&2; exit 1; }
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
echo "$user ALL=(ALL) NOPASSWD: ALL" > "$tmp"
sudo visudo -cf "$tmp" >/dev/null        # validate before installing
sudo install -m 0440 -o root -g root "$tmp" "/etc/sudoers.d/$user"
echo "passwordless sudo enabled for $user"
