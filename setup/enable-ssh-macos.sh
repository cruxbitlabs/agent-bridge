#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# Lets the agent-bridge client on another machine reach this macOS machine over SSH. Run it here with sudo:
#
#   sudo setup/enable-ssh-macos.sh [--add] <source>[,<source>...] <user> ['<public key>']
#
# --add keeps the sources already allowed and adds these (agent-bridge pair uses it, one peer at a time); without it
# the sources replace the old ones.
# A source is an address (192.0.2.10) or a network (192.0.2.0/24): a network lets a client that moves between Wi-Fi,
# a cable and new DHCP leases keep working. Which addresses to allow is the owner's decision, never an agent's.
#
# What it does, and nothing else:
# - an sshd drop-in, read before macOS's own, with a Match block for <user> from the sources: key only, no forwarding
#   of any kind, few auth tries. Other users and other addresses keep the server's own settings; if it already limits
#   logins with AllowUsers, <user>@<source> is added to it;
# - makes the host keys if Remote Login was never on (ssh-keygen -A), checks the result with `sshd -t`, turns Remote
#   Login on, and adds <user> to Remote Login's "only these users" list when that list is in use (the
#   com.apple.access_ssh group; it is never created, so "all users" stays as it is);
# - with a public key: writes it to ~<user>/.ssh/authorized_keys as from="<sources>",restrict <key>, replacing any
#   earlier line for the same key (so an old from= is never kept). To change the sources later, run it again with the
#   same key;
# - on a laptop: a sudo rule (/etc/sudoers.d/agent-bridge) that lets <user> run `pmset -a disablesleep 1` and
#   `... 0`, and nothing else, so a job running on AC power may keep it running with the lid closed.
#
# Remote Login does NOT get Full Disk Access: leave "Allow full disk access for remote users" off in System Settings >
# General > Sharing > Remote Login. To turn it all off: `sudo systemsetup -setremotelogin off` (or that switch), and
# delete the drop-in. Safe to run again. Exit 3: all of the above is in place, but Remote Login is still off (turn it
# on in System Settings > General > Sharing).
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

dropin=/etc/ssh/sshd_config.d/010-agent-bridge.conf   # sorts before macOS's 100-macos.conf; sshd keeps the first value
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
# The new drop-in goes in place only once sshd accepts it; otherwise the one there before comes back
prev=""; if [[ -f $dropin ]]; then prev="$dropin.agent-bridge-prev"; cp -p "$dropin" "$prev"; fi
{
  echo "# agent-bridge: for these users from these sources only: key only, no forwarding. Other logins keep the"
  echo "# server's own settings. Written by setup/enable-ssh-macos.sh"
  echo "# agent-bridge-sources:$allow"
  [[ -z $other_allow ]] || echo "AllowUsers$allow"
  match_blocks
} > "$dropin"
chmod 644 "$dropin"
ssh-keygen -A >/dev/null   # the host keys, if Remote Login was never on (sshd -t needs them; makes only missing ones)
/usr/sbin/sshd -t || { echo "sshd rejected the configuration; $( [[ -n $prev ]] && echo "the previous one is back" || echo "removing it" )." >&2
                          if [[ -n $prev ]]; then mv -f "$prev" "$dropin"; else rm -f "$dropin"; fi; exit 1; }
[[ -z $prev ]] || rm -f "$prev"

if [[ -n $pubkey ]]; then
  home="$(dscl . -read "/Users/$user" NFSHomeDirectory | awk '{ print $2 }')"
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

# The lid, on a laptop: a job that runs while it's on AC power may keep it running with the lid closed (lib/peer/
# posix.sh, ab_lid_hold). That takes `pmset -a disablesleep`, which only root may run: this rule lets <user> run that
# one command and its undo, without a password, and nothing else. Checked with visudo before it goes in place.
if [[ "$(pmset -g batt 2>/dev/null)" == *InternalBattery* && $user =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]]; then
  rule=/etc/sudoers.d/agent-bridge users=" "
  if [[ -f $rule ]]; then for u in $(awk '$1 !~ /^#/ && $2 == "ALL" { print $1 }' "$rule"); do users+="$u "; done; fi
  [[ $users == *" $user "* ]] || users+="$user "
  t="$(mktemp /etc/sudoers.d/.agent-bridge.XXXXXX)"   # (a name with a dot: sudo skips it until it's moved in place)
  { echo "# agent-bridge: a job running on AC power may keep this laptop running with its lid closed. Only these two"
    echo "# commands, as root, without a password. Written by setup/enable-ssh-macos.sh; delete it to undo."
    for u in $users; do echo "$u ALL = (root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0"; done; } > "$t"
  chown root:wheel "$t"; chmod 440 "$t"
  if visudo -cf "$t" >/dev/null 2>&1; then mv -f "$t" "$rule"; echo "Lid: jobs on AC power may keep this laptop running with the lid closed ($rule)"
  else rm -f "$t"; echo "Note: the lid rule for jobs didn't pass visudo; closing the lid sleeps this laptop during jobs." >&2; fi
fi

# Remote Login on, for this user only
if dseditgroup -o read com.apple.access_ssh >/dev/null 2>&1; then   # "only these users": add this one
  dseditgroup -o edit -a "$user" -t user com.apple.access_ssh
fi
systemsetup -setremotelogin on >/dev/null 2>&1 || true   # needs Full Disk Access for the terminal on newer macOS
if ! nc -z -G 2 127.0.0.1 22 2>/dev/null; then   # without it, launchd can still start the SSH server
  launchctl enable system/com.openssh.sshd 2>/dev/null || true
  launchctl bootstrap system /System/Library/LaunchDaemons/ssh.plist 2>/dev/null \
    || launchctl load -w /System/Library/LaunchDaemons/ssh.plist 2>/dev/null || true
fi
for _ in 1 2 3 4 5 6 7 8; do
  nc -z -G 2 127.0.0.1 22 >/dev/null 2>&1 && break; sleep 1
done

echo
echo "Remote Login: $(nc -z -G 2 127.0.0.1 22 >/dev/null 2>&1 && echo on || echo 'OFF: turn it on in System Settings > General > Sharing')"
echo "Allowed (user@source):$allow; key only$( [[ -z $other_allow ]] || echo ", added to the server's AllowUsers")"
echo "ADDRESSES: $(ifconfig | awk '$1 == "inet" && $2 != "127.0.0.1" { print $2 }' | paste -sd, -)"
echo "HOST KEY: $(ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub 2>/dev/null || echo 'not created yet (Remote Login is off)')"
if ! nc -z -G 2 127.0.0.1 22 >/dev/null 2>&1; then
  echo "Remote Login is still off: turn it on in System Settings > General > Sharing > Remote Login (everything else is in place)." >&2
  exit 3
fi
