#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# Lets the agent-bridge client on another machine reach this macOS machine over SSH. Run it here with sudo:
#
#   sudo setup/enable-ssh-macos.sh <source>[,<source>...] <user> ['<public key>']
#
# A source is an address (192.0.2.10) or a network (192.0.2.0/24): a network lets a client that moves between Wi-Fi,
# a cable and new DHCP leases keep working. Which addresses to allow is the owner's decision, never an agent's.
#
# What it does, and nothing else:
# - an sshd drop-in, read before macOS's own: no passwords, no root, only <user> and only from the sources, no
#   forwarding of any kind, few auth tries;
# - makes the host keys if Remote Login was never on (ssh-keygen -A), checks the result with `sshd -t`, turns Remote
#   Login on, and limits it to <user> (the com.apple.access_ssh group);
# - with a public key: writes it to ~<user>/.ssh/authorized_keys as from="<sources>",restrict <key>, replacing any
#   earlier line for the same key (so an old from= is never kept). To change the sources later, run it again with the
#   same key.
#
# Remote Login does NOT get Full Disk Access: leave "Allow full disk access for remote users" off in System Settings >
# General > Sharing > Remote Login. To turn it all off: `sudo systemsetup -setremotelogin off` (or that switch), and
# delete the drop-in. Safe to run again.
set -euo pipefail

ips="${1:?usage: sudo $0 <address or network>[,...] <user> ['<public key>']}"
user="${2:?usage: sudo $0 <address or network>[,...] <user> ['<public key>']}"
pubkey="${3:-}"
[[ $EUID -eq 0 ]] || { echo "Run it with sudo." >&2; exit 1; }
IFS=, read -ra list <<< "$ips"
for ip in "${list[@]}"; do [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}(/([0-9]|[12][0-9]|3[0-2]))?$ ]] || { echo "Not an IPv4 address or network: $ip" >&2; exit 1; }; done
id "$user" >/dev/null 2>&1 || { echo "No such user: $user" >&2; exit 1; }
if [[ -n $pubkey && ! $pubkey =~ ^(ssh-ed25519|ecdsa-sha2-nistp256|ssh-rsa)\ [A-Za-z0-9+/=]+( .*)?$ ]]; then echo "That doesn't look like a public key line." >&2; exit 1; fi

allow=""; for ip in "${list[@]}"; do allow+=" $user@$ip"; done
dropin=/etc/ssh/sshd_config.d/010-agent-bridge.conf   # sorts before macOS's 100-macos.conf; sshd keeps the first value
cat > "$dropin" <<EOF
# agent-bridge: key only, this user only, from the listed addresses only. Written by setup/enable-ssh-macos.sh
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
PermitRootLogin no
PubkeyAuthentication yes
AllowUsers$allow
DisableForwarding yes
PermitTunnel no
MaxAuthTries 3
LoginGraceTime 30
EOF
chmod 644 "$dropin"
ssh-keygen -A >/dev/null   # the host keys, if Remote Login was never on (sshd -t needs them; makes only missing ones)
/usr/sbin/sshd -t || { echo "sshd rejected the configuration; removing it." >&2; rm -f "$dropin"; exit 1; }

if [[ -n $pubkey ]]; then
  home="$(dscl . -read "/Users/$user" NFSHomeDirectory | awk '{ print $2 }')"
  body="$(awk '{ print $2 }' <<< "$pubkey")"
  ak="$home/.ssh/authorized_keys"
  install -d -m 700 -o "$user" "$home/.ssh"
  touch "$ak"
  { grep -vF "$body" "$ak" || true; echo "from=\"$ips\",restrict $pubkey"; } > "$ak.new"
  mv "$ak.new" "$ak"; chown "$user" "$ak"; chmod 600 "$ak"
  echo "Key: allowed from $ips in $ak"
fi

# Remote Login on, for this user only
dseditgroup -o create -q com.apple.access_ssh 2>/dev/null || true
dseditgroup -o edit -a "$user" -t user com.apple.access_ssh
systemsetup -setremotelogin on >/dev/null 2>&1 || true   # needs Full Disk Access for the terminal on newer macOS
if ! nc -z -G 2 127.0.0.1 22 2>/dev/null; then
  launchctl enable system/com.openssh.sshd 2>/dev/null || true
  launchctl load -w /System/Library/LaunchDaemons/ssh.plist 2>/dev/null || true
fi
for _ in 1 2 3 4 5 6 7 8; do
  nc -z -G 2 127.0.0.1 22 >/dev/null 2>&1 && break; sleep 1
done

echo
echo "Remote Login: $(nc -z -G 2 127.0.0.1 22 >/dev/null 2>&1 && echo on || echo 'OFF: turn it on in System Settings > General > Sharing')"
echo "Allowed: $user, from $ips only, key only"
echo "ADDRESSES: $(ifconfig | awk '$1 == "inet" && $2 != "127.0.0.1" { print $2 }' | paste -sd, -)"
echo "HOST KEY: $(ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub 2>/dev/null || echo 'not created yet (Remote Login is off)')"
