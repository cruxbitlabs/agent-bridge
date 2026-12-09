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
# - an sshd drop-in (/etc/ssh/sshd_config.d/010-agent-bridge.conf, read before the distribution's own) with a Match
#   block for <user> from the sources: key only, no forwarding of any kind, few auth tries. Other users and other
#   addresses keep the server's own settings; if the server already limits logins with AllowUsers, <user>@<source> is
#   added to it. Checked with `sshd -t` (the old drop-in comes back if sshd rejects it), then sshd is reloaded;
# - with a public key: writes it to ~<user>/.ssh/authorized_keys as from="<sources>",restrict <key>, replacing any
#   earlier line for the same key (a symlinked ~/.ssh or authorized_keys is refused);
# - a polkit rule that lets <user>'s jobs hold off idle sleep, sleep and (on AC power) the lid switch while they run,
#   and nothing else (/etc/polkit-1/rules.d/49-agent-bridge.rules, or a .pkla file for polkit 0.105).
# It needs an sshd that reads sshd_config.d (Debian 11+, Ubuntu 20.04+, Fedora, Arch): it stops otherwise. It doesn't
# install the server (apt install openssh-server, or your distribution's package) or open a firewall port.
# To undo: delete the drop-in and reload sshd. Safe to run again. Exit 3: all of the above is in place, but nothing
# listens on port 22 (start the SSH server).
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
if [[ -n $add && -f $dropin ]]; then   # keep what's there: every user@source (the sources line, or an older AllowUsers)
  for e in $(awk '$1 == "AllowUsers" { for (i = 2; i <= NF; i++) print $i } $1 == "#" && $2 == "agent-bridge-sources:" { for (i = 3; i <= NF; i++) print $i }' "$dropin"); do
    [[ $seen == *" $e "* ]] || { allow+=" $e"; seen+="$e "; }
  done
fi
for ip in "${list[@]}"; do [[ $seen == *" $user@$ip "* ]] || { allow+=" $user@$ip"; seen+="$user@$ip "; }; done
# Does the server already limit logins with AllowUsers (outside this drop-in)? Then these must be on that list too
# (AllowUsers lines add up). Without one, adding it here would shut out every other account.
other_allow=""
for f in /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf; do
  [[ -f $f && $f != "$dropin" ]] || continue
  grep -qiE '^[[:space:]]*AllowUsers[[:space:]]' "$f" && other_allow=1
  grep -qiE '^[[:space:]]*AllowGroups[[:space:]]' "$f" && echo "Note: $f has AllowGroups: $user must be in one of those groups to log in." >&2
done
# One Match block per user, for that user's sources: only those logins are changed
match_blocks() {
  local u
  # shellcheck disable=SC2086
  for u in $(printf '%s\n' $allow | sed 's/@.*//' | sort -u); do
    # shellcheck disable=SC2086
    printf 'Match User %s Address %s\n' "$u" "$(printf '%s\n' $allow | sed -n "s/^$u@//p" | paste -sd, -)"
    printf '  PasswordAuthentication no\n  KbdInteractiveAuthentication no\n  PermitEmptyPasswords no\n  PubkeyAuthentication yes\n'
    printf '  DisableForwarding yes\n  PermitTunnel no\n  MaxAuthTries 3\n'
    # (a client that went away, or a machine that slept, is noticed within 45 s: what it ran here ends with it)
    printf '  ClientAliveInterval 15\n  ClientAliveCountMax 3\n'
  done
  printf 'Match all\n'
}

mkdir -p /etc/ssh/sshd_config.d
# The new drop-in goes in place only once sshd accepts it; otherwise the one there before comes back
prev=""; if [[ -f $dropin ]]; then prev="$dropin.agent-bridge-prev"; cp -p "$dropin" "$prev"; fi
{
  echo "# agent-bridge: for these users from these sources only: key only, no forwarding. Other logins keep the"
  echo "# server's own settings. Written by setup/enable-ssh-linux.sh"
  echo "# agent-bridge-sources:$allow"
  [[ -z $other_allow ]] || echo "AllowUsers$allow"
  match_blocks
} > "$dropin"
chmod 644 "$dropin"
ssh-keygen -A >/dev/null
"$sshd" -t || { echo "sshd rejected the configuration; $( [[ -n $prev ]] && echo "the previous one is back" || echo "removing it" )." >&2
                          if [[ -n $prev ]]; then mv -f "$prev" "$dropin"; else rm -f "$dropin"; fi; exit 1; }
[[ -z $prev ]] || rm -f "$prev"

if [[ -n $pubkey ]]; then
  home="$(getent passwd "$user" | cut -d: -f6)"
  body="$(awk '{ print $2 }' <<< "$pubkey")"
  ak="$home/.ssh/authorized_keys"
  # Never follow a link the user made: root would read, chown or write wherever it points
  [[ ! -L $home/.ssh && ! -L $ak ]] || { echo "$home/.ssh or its authorized_keys is a symbolic link: not touching it." >&2; exit 1; }
  install -d -m 700 -o "$user" "$home/.ssh"
  t="$(mktemp "$home/.ssh/.authorized_keys.XXXXXX")"
  { [[ ! -f $ak ]] || grep -vF "$body" "$ak" || true; echo "from=\"$ips\",restrict $pubkey"; } > "$t"
  chown "$user" "$t"; chmod 600 "$t"; mv -f "$t" "$ak"
  echo "Key: allowed from $ips in $ak"
fi

# Sleep and the lid: a job's processes may hold off idle sleep, sleep and (on AC power) the lid switch while the job
# runs (systemd-inhibit; lib/job/runner.sh and lib/peer/posix.sh, ab_lid_hold). polkit refuses some of those locks to
# an SSH session by default: this rule grants <user> those three, and nothing else. polkit 0.106+ reads JavaScript
# rules; 0.105 (older Ubuntu and Debian) reads .pkla files. Without polkit, nothing is written.
lid_ids="org.freedesktop.login1.inhibit-block-idle org.freedesktop.login1.inhibit-block-sleep org.freedesktop.login1.inhibit-handle-lid-switch"
if [[ $user =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]]; then
  if [[ -d /etc/polkit-1/rules.d ]]; then
    rule=/etc/polkit-1/rules.d/49-agent-bridge.rules users=" "
    if [[ -f $rule ]]; then for u in $(sed -n 's|^// agent-bridge-users:||p' "$rule"); do users+="$u "; done; fi
    [[ $users == *" $user "* ]] || users+="$user "
    t="$(mktemp /etc/polkit-1/rules.d/.agent-bridge.XXXXXX)"
    { echo "// agent-bridge: jobs these users run may hold off idle sleep, sleep and the lid switch while they run."
      echo "// Written by setup/enable-ssh-linux.sh; delete it to undo."
      echo "// agent-bridge-users:$users"
      echo "polkit.addRule(function (action, subject) {"
      echo "  var ids = [$(printf '"%s", ' $lid_ids | sed 's/, $//')];"
      echo "  var users = [$(printf '"%s", ' $users | sed 's/, $//')];"
      echo "  if (ids.indexOf(action.id) >= 0 && users.indexOf(subject.user) >= 0) return polkit.Result.YES;"
      echo "});"; } > "$t"
    chmod 644 "$t"; mv -f "$t" "$rule"
    echo "Sleep and the lid: jobs may hold them off while they run ($rule)"
  elif [[ -d /etc/polkit-1/localauthority ]]; then
    rule=/etc/polkit-1/localauthority/50-local.d/49-agent-bridge.pkla users=""
    mkdir -p "${rule%/*}"
    if [[ -f $rule ]]; then users="$(sed -n 's|^Identity=||p' "$rule" | tr ';' '\n' | sed -n 's|^unix-user:||p' | paste -sd' ' -)"; fi
    [[ " $users " == *" $user "* ]] || users="${users:+$users }$user"
    { echo "# agent-bridge: jobs these users run may hold off idle sleep, sleep and the lid switch while they run."
      echo "# Written by setup/enable-ssh-linux.sh; delete it to undo."
      echo "[agent-bridge jobs]"
      echo "Identity=$(printf 'unix-user:%s;' $users | sed 's/;$//')"
      echo "Action=$(printf '%s;' $lid_ids | sed 's/;$//')"
      echo "ResultAny=yes"; echo "ResultInactive=yes"; echo "ResultActive=yes"; } > "$rule.tmp"
    chmod 644 "$rule.tmp"; mv -f "$rule.tmp" "$rule"
    echo "Sleep and the lid: jobs may hold them off while they run ($rule)"
  fi
fi

if command -v systemctl >/dev/null 2>&1; then
  unit=ssh; systemctl list-unit-files ssh.service >/dev/null 2>&1 || unit=sshd
  systemctl enable --now "$unit" >/dev/null 2>&1 || true
  systemctl reload "$unit" 2>/dev/null || systemctl restart "$unit"
else
  service ssh reload 2>/dev/null || service sshd reload 2>/dev/null || echo "Reload sshd yourself (no systemctl here)." >&2
fi

echo
echo "Allowed (user@source):$allow; key only$( [[ -z $other_allow ]] || echo ", added to the server's AllowUsers")"
echo "ADDRESSES: $(ip -4 -o addr show 2>/dev/null | awk '{ sub("/.*", "", $4); if ($4 !~ /^127\./) print $4 }' | paste -sd, -)"
echo "HOST KEY: $(ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub 2>/dev/null || echo 'none')"
if command -v loginctl >/dev/null 2>&1 && [ "$(loginctl show-user "$user" -p Linger 2>/dev/null)" != Linger=yes ]; then
  echo "Note: background jobs may stop when the SSH session ends; 'loginctl enable-linger $user' keeps them (your call)."
fi
listening=""; for _ in 1 2 3 4 5; do (exec 3<>/dev/tcp/127.0.0.1/22) 2>/dev/null && { listening=1; break; }; sleep 1; done
if [[ -z $listening ]]; then
  echo "Nothing listens on port 22: start the SSH server (systemctl enable --now ssh, or sshd); everything else is in place." >&2
  exit 3
fi
