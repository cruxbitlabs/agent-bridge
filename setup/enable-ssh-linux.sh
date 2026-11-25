#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# Lets the agent-bridge client on another machine reach this Linux machine over SSH. Run it here with sudo:
#
#   sudo setup/enable-ssh-linux.sh [--add] <source>[,<source>...] <user> ['<public key>']
#
# A source is an address (192.0.2.10) or a network (192.0.2.0/24): a network lets a client that moves between Wi-Fi,
# a cable and new DHCP leases keep working. Which addresses to allow is the owner's decision, never an agent's.
# --add keeps the sources already allowed and adds these (agent-bridge pair uses it, one peer at a time); without it
# the sources replace the old ones.
#
# What it does, and nothing else:
# - an sshd drop-in (/etc/ssh/sshd_config.d/010-agent-bridge.conf, read before the distribution's own): no passwords,
#   no root, only <user> and only from the sources, no forwarding of any kind, few auth tries; checked with `sshd -t`
#   (removed again if sshd rejects it), then sshd is reloaded;
# - with a public key: writes it to ~<user>/.ssh/authorized_keys as from="<sources>",restrict <key>, replacing any
#   earlier line for the same key.
# It needs an sshd that reads sshd_config.d (Debian 11+, Ubuntu 20.04+, Fedora, Arch): it stops otherwise. It doesn't
# install the server (apt install openssh-server, or your distribution's package) or open a firewall port.
# To undo: delete the drop-in and reload sshd. Safe to run again.
set -euo pipefail

add=""; if [[ ${1:-} == --add ]]; then add=1; shift; fi
ips="${1:?usage: sudo $0 [--add] <address or network>[,...] <user> ['<public key>']}"
user="${2:?usage: sudo $0 [--add] <address or network>[,...] <user> ['<public key>']}"
pubkey="${3:-}"
[[ $EUID -eq 0 ]] || { echo "Run it with sudo." >&2; exit 1; }
IFS=, read -ra list <<< "$ips"
for ip in "${list[@]}"; do
  [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}(/([0-9]|[12][0-9]|3[0-2]))?$ ]] || { echo "Not an IPv4 address or network: $ip" >&2; exit 1; }
  IFS=./ read -ra o <<< "$ip"; for x in "${o[@]:0:4}"; do (( 10#$x <= 255 )) || { echo "Not an IPv4 address or network: $ip" >&2; exit 1; }; done
done
id "$user" >/dev/null 2>&1 || { echo "No such user: $user" >&2; exit 1; }
if [[ -n $pubkey && ! $pubkey =~ ^(ssh-ed25519|ecdsa-sha2-nistp256|ssh-rsa)\ [A-Za-z0-9+/=]+( .*)?$ ]]; then echo "That doesn't look like a public key line." >&2; exit 1; fi
sshd="$(command -v sshd || echo /usr/sbin/sshd)"
[[ -x $sshd ]] || { echo "No SSH server: install it first (apt install openssh-server, dnf install openssh-server)." >&2; exit 1; }
grep -qsE '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/' /etc/ssh/sshd_config \
  || { echo "/etc/ssh/sshd_config doesn't include sshd_config.d/*.conf: add 'Include /etc/ssh/sshd_config.d/*.conf' at its top first." >&2; exit 1; }

dropin=/etc/ssh/sshd_config.d/010-agent-bridge.conf
allow=""; seen=" "
if [[ -n $add && -f $dropin ]]; then   # keep what's there: every user@source of the AllowUsers line
  for e in $(awk '$1 == "AllowUsers" { for (i = 2; i <= NF; i++) print $i }' "$dropin"); do
    [[ $seen == *" $e "* ]] || { allow+=" $e"; seen+="$e "; }
  done
fi
for ip in "${list[@]}"; do [[ $seen == *" $user@$ip "* ]] || { allow+=" $user@$ip"; seen+="$user@$ip "; }; done

mkdir -p /etc/ssh/sshd_config.d
# The new drop-in goes in place only once sshd accepts it; otherwise the one there before comes back
prev=""; if [[ -f $dropin ]]; then prev="$dropin.agent-bridge-prev"; cp -p "$dropin" "$prev"; fi
cat > "$dropin" <<EOF
# agent-bridge: key only, this user only, from the listed addresses only. Written by setup/enable-ssh-linux.sh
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
ssh-keygen -A >/dev/null
"$sshd" -t || { echo "sshd rejected the configuration; $( [[ -n $prev ]] && echo "the previous one is back" || echo "removing it" )." >&2
                          if [[ -n $prev ]]; then mv -f "$prev" "$dropin"; else rm -f "$dropin"; fi; exit 1; }
[[ -z $prev ]] || rm -f "$prev"

if [[ -n $pubkey ]]; then
  home="$(getent passwd "$user" | cut -d: -f6)"
  body="$(awk '{ print $2 }' <<< "$pubkey")"
  ak="$home/.ssh/authorized_keys"
  install -d -m 700 -o "$user" "$home/.ssh"
  touch "$ak"
  { grep -vF "$body" "$ak" || true; echo "from=\"$ips\",restrict $pubkey"; } > "$ak.new"
  mv "$ak.new" "$ak"; chown "$user" "$ak"; chmod 600 "$ak"
  echo "Key: allowed from $ips in $ak"
fi

if command -v systemctl >/dev/null 2>&1; then
  unit=ssh; systemctl list-unit-files ssh.service >/dev/null 2>&1 || unit=sshd
  systemctl enable --now "$unit" >/dev/null 2>&1 || true
  systemctl reload "$unit" 2>/dev/null || systemctl restart "$unit"
else
  service ssh reload 2>/dev/null || service sshd reload 2>/dev/null || echo "Reload sshd yourself (no systemctl here)." >&2
fi

echo
echo "Allowed (AllowUsers):$allow; key only"
echo "ADDRESSES: $(ip -4 -o addr show 2>/dev/null | awk '{ sub("/.*", "", $4); if ($4 !~ /^127\./) print $4 }' | paste -sd, -)"
echo "HOST KEY: $(ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub 2>/dev/null || echo 'none')"
if command -v loginctl >/dev/null 2>&1 && [ "$(loginctl show-user "$user" -p Linger 2>/dev/null)" != Linger=yes ]; then
  echo "Note: background jobs may stop when the SSH session ends; 'loginctl enable-linger $user' keeps them (your call)."
fi
