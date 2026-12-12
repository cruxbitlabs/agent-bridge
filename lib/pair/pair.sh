#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge: find other machines on the LAN and pair with them (macOS/Linux; lib/pair/pair.ps1 is the Windows
# twin, and the two interoperate). bin/agent-bridge hands these commands over; they work outside any repository:
#
#   discover [--seconds N] [--json]           machines running agent-bridge on the LAN: those pairing now and those
#                                             advertising (advertise --install), with whether they're paired here
#   pair [<peer>] [--network CIDR[,...]] [--no-accept] [--messages-only] [--timeout S] [--host <ssh target>]
#                                             pair with a machine that runs `pair` at the same time: both screens
#                                             show the same 6-digit code; the owner confirms it on each, and only
#                                             then is anything written (see below)
#   pair --check                              what this machine still needs before it can pair: read-only, one line
#                                             each (ok, warn, needs the owner: what to do); pair --bg runs it first
#   pair --bg [<peer>] [options]              the same in the background, for an agent session; then
#   pair --status | --confirm | --cancel
#                                             --confirm asks the owner (this terminal, or a dialog on this machine's
#                                             desktop) for the code the OTHER machine shows; it takes no code itself
#   unpair <peer> [--yes]                     remove what pairing wrote here for <peer>
#   advertise --install | --uninstall | --status | --run
#                                             keep announcing this machine (name, OS, addresses, host key) so paired
#                                             peers find it after an address change; opt-in, the owner's decision
#   fleet init | join | show | status | leave | accept on|off [--network CIDR]
#                                             a fleet key: machines that hold the same key pair without the code (the
#                                             key proves it), and with "accept on" and advertise running, a machine
#                                             answers a fleet member's `pair --fleet` by itself (zero-touch joins)
#   pair --fleet [--timeout S]                pair with every fleet member that accepts joins (fleet key needed)
#
# Pairing, step by step (commit, then reveal, so nothing on the network can make the codes match by trying):
#   1. each side announces "<self>" in _agent-bridge-pair._tcp and picks the other (named, or the only one there);
#   2. it makes its key for that peer (~/.ssh/agent_bridge_<peer>_ed25519) and announces "<self>_c": its name, OS,
#      user, mDNS host, addresses, host key (hk, or "-" with --no-accept), client key (ck) and c = SHA-256 of all of
#      that and a random nonce;
#   3. once it has seen the other's commitment, it reveals the nonce in "<self>_r", and checks the other's reveal
#      against the commitment it saw first;
#   4. code = SHA-256 over both sides' fields and nonces, as 6 digits. The owner compares the two screens;
#   5. after the owner's yes, each side writes only its own files: the peer's host key pinned under bridge-<peer>
#      in known_hosts, a "Host bridge-<peer>" block in ~/.ssh/config, the peer in peers.json, and (unless
#      --no-accept) the peer's client key in authorized_keys as from="<its addresses or --network>",restrict (with
#      --messages-only also command="<agent-bridge> serve --peer <peer>": that key then runs this machine's own
#      serve, which exchanges messages and nothing else; `pair <peer> --limit messages|full` changes it later); the
#      sshd allow list gets the peer's addresses through setup/enable-ssh-<os>.sh --add (sudo, the owner's password).
# A side that stops after step 2 and before it writes anything (its owner said no, or cancelled) announces "<self>_no"
# with its own commitment and why, so the other side ends at once instead of waiting out its time. An older agent-bridge
# doesn't know that record and waits as before.
# With a fleet key on both sides (the same one), each also announces "<self>_m": an HMAC-SHA256 of both sides' fields
# and nonces under the fleet key. When both check out, no code is needed: the key is the owner's earlier yes. The
# key itself never travels, and only its id (a hash) is announced.
# Nothing in the announcements is secret; a project, path or token is never in them.
set -uo pipefail
UI_LOCALE="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"   # the terminal's own, for lib/ui/ui.sh (the next line hides it)
export LC_ALL=C   # byte order for comparisons and sorting: the code must be computed the same on every machine
shopt -s nullglob

src="${BASH_SOURCE[0]}"
# This copy's version: announced with the commitment (not part of the code), to name a version mismatch
my_ab="$(sed -n 's/^[[:space:]]*"version":[[:space:]]*"\([0-9][0-9.]*\)".*/\1/p' "$(dirname "$src")/../../.claude-plugin/plugin.json" 2>/dev/null | head -1)"
while [ -L "$src" ]; do d="$(cd "$(dirname "$src")" && pwd)"; src="$(readlink "$src")"; case $src in /*) ;; *) src="$d/$src" ;; esac; done
plugin="$(cd "$(dirname "$src")/../.." && pwd -P)"
. "$plugin/lib/discovery/dnssd.sh"

# The background worker (pair --bg) also records why it stopped, so pair --bg and pair --status can say it
die() {
  if [ -t 2 ] && [ -z "${PAIR_BG:-}" ] && [ "${TERM:-dumb}" != dumb ] && [ -r "${plugin:-}/lib/ui/ui.sh" ]; then { . "$plugin/lib/ui/ui.sh"; ui_err "$*"; } >&2
  else echo "agent-bridge: $*" >&2; fi
  if [ -n "${PAIR_BG:-}" ] && [ -n "${st_file:-}" ] && declare -F st >/dev/null; then st failed "reason=$*" 2>/dev/null; fi
  exit 2
}
say() { echo "agent-bridge: $*" >&2; }
. "$plugin/lib/ui/ui.sh"   # how pairing looks in a terminal (ui_*)
jq="$(command -v jq || true)"; [ -n "$jq" ] || { [ -x /usr/bin/jq ] && jq=/usr/bin/jq; } || true
if [ -z "$jq" ]; then
  case " $* " in *" pair "*" --check "*) echo "needs the owner: jq (macOS 15+ ships /usr/bin/jq; on Linux install it with your package manager)"; exit 1 ;; esac
  die "jq is needed (macOS 15+ ships /usr/bin/jq; on Linux install it with your package manager)"
fi

PT=_agent-bridge-pair._tcp   # pairing announcements (only while pairing)
AT=_agent-bridge._tcp        # presence (advertise)
PROTO=agent-bridge-pair/2   # (2: the tier each side grants is in the commitment and the code)
user_cfg="${AGENT_BRIDGE_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/agent-bridge/peers.json}"
cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/agent-bridge"
ssh_dir="${AGENT_BRIDGE_SSH_DIR:-$HOME/.ssh}"
CFG='{}'
if [ -f "$user_cfg" ]; then CFG="$("$jq" -e 'if type == "object" then . else error("not an object") end' "$user_cfg" 2>/dev/null)" || die "$user_cfg isn't a JSON object (check it with: jq . '$user_cfg')"; fi
cfg() { "$jq" -r "$1 // empty" <<< "$CFG"; }
self="${AGENT_BRIDGE_SELF:-$(cfg .self)}"
[ -n "$self" ] || self="$(hostname -s 2>/dev/null | tr 'A-Z' 'a-z' | tr -c 'a-z0-9-\n' '-' | sed 's/^-*//' | cut -c1-24)"
[[ $self =~ ^[a-z0-9][a-z0-9-]{0,23}$ ]] || die "this machine's name '$self' must be lowercase letters, digits and dashes (set \"self\" in $user_cfg)"

case "$(uname -s)" in Darwin) my_os=macos ;; Linux) my_os=linux ;; *) case "${1:-}" in _crypto|_wide_net) ;; *) die "pair.sh runs on macOS and Linux (Windows: bin/agent-bridge.ps1)" ;; esac; my_os=other ;; esac   # (the arithmetic alone: anywhere, for the tests)
my_user="${AGENT_BRIDGE_USER:-${USER:-$(id -un)}}"
my_host="${DS_HOST:-$(ds_host)}"
# This machine's IPv4 addresses with their interfaces and their network's prefix length, "<interface> <address> <bits>"
# (ifconfig: macOS "netmask 0xffffff00", net-tools "netmask 255.255.255.0" or "Mask:255.255.255.0"; else ip's /24)
if_addrs() {
  if command -v ifconfig >/dev/null 2>&1; then
    ifconfig 2>/dev/null | awk '
      function bits(m,   n, i, b, x, p) {
        n = 0
        if (m ~ /^0x/) { m = tolower(substr(m, 3)); for (i = 1; i <= length(m); i++) { x = index("0123456789abcdef", substr(m, i, 1)) - 1; for (b = 3; b >= 0; b--) if (int(x / 2 ^ b) % 2) n++ } }
        else { split(m, p, "."); for (i = 1; i <= 4; i++) for (b = 7; b >= 0; b--) if (int(p[i] / 2 ^ b) % 2) n++ }
        return n
      }
      /^[^ \t]/ { i = $1; sub(/:$/, "", i) }
      $1 == "inet" { a = $2; sub("addr:", "", a); m = ""
        for (k = 3; k < NF; k++) if ($k == "netmask") m = $(k + 1)
        for (k = 3; k <= NF; k++) if ($k ~ /^Mask:/) { m = $k; sub("Mask:", "", m) }
        print i, a, (m == "" ? 24 : bits(m)) }'
  else ip -4 -o addr show 2>/dev/null | awk '{ split($4, x, "/"); print $2, x[1], (x[2] == "" ? 24 : x[2]) }'; fi
}
ip_int() { local IFS=.; set -- $1; echo $(( (10#$1 << 24) + (10#$2 << 16) + (10#$3 << 8) + 10#$4 )); }
net_of() { # <address> <bits>: the network's address
  local i m; i=$(ip_int "$1"); m=$(( (0xFFFFFFFF << (32 - $2)) & 0xFFFFFFFF ))
  i=$(( i & m )); echo "$(( (i >> 24) & 255 )).$(( (i >> 16) & 255 )).$(( (i >> 8) & 255 )).$(( i & 255 ))"
}
# Interfaces that aren't the LAN, whose addresses a peer would be let in from for nothing: VPN tunnels, container and VM
# networks. (A peer reached over a VPN: AGENT_BRIDGE_MY_IPS, or pair --network on the other side.)
NOT_LAN_IF='^(lo|utun|tun|tap|wg|ipsec|ppp|gif|stf|awdl|llw|anpi|bridge[1-9][0-9][0-9]|docker|br-|veth|virbr|vmnet|vboxnet|vnic|cni|flannel|cali|kube|lxc|lxd|incus|podman|tailscale|zt)'
my_ips() {
  if [ -n "${AGENT_BRIDGE_MY_IPS:-}" ]; then printf '%s' "$AGENT_BRIDGE_MY_IPS"; return; fi
  # LAN addresses, private ranges first, as many as fit in one TXT entry; only the LAN's interfaces, unless there's
  # nothing else (then better those than none)
  local all lan
  all="$(if_addrs | awk '$2 !~ /^(127|169\.254)\./')"
  lan="$(awk -v x="$NOT_LAN_IF" '$1 !~ x' <<< "$all")"
  [ -n "$lan" ] || lan="$all"
  awk '{ print $2 }' <<< "$lan" \
    | awk '{ k = ($0 ~ /^(192\.168|10)\./) ? 0 : ($0 ~ /^172\.(1[7-9]|2[0-9]|3[01])\./ ? 2 : 1); print k, $0 }' | sort -s -k1,1n | cut -d' ' -f2 \
    | awk '{ if (length(s) + length($0) + 1 > 200) exit; s = (s == "" ? $0 : s "," $0) } END { print s }'
}
host_key_file="${AGENT_BRIDGE_HOST_KEY:-/etc/ssh/ssh_host_ed25519_key.pub}"
is_tty() { [ -t 0 ] && [ -r /dev/tty ]; }

# --- Small helpers ---
sha256() { # SHA-256 hex of stdin
  if command -v openssl >/dev/null 2>&1; then openssl dgst -sha256 -r | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 | cut -d' ' -f1
  else sha256sum | cut -d' ' -f1; fi
}
rand_hex() { # <bytes>
  if command -v openssl >/dev/null 2>&1; then openssl rand -hex "$1"; else od -An -tx1 -N"$1" /dev/urandom | tr -d ' \n'; fi
}
valid_ipv4() { [[ ${1:-} =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1; local IFS=. o; for o in $1; do (( 10#$o <= 255 )) || return 1; done; }
valid_cidr() { [[ ${1:-} =~ ^([0-9.]+)(/([0-9]|[12][0-9]|3[0-2]))?$ ]] && valid_ipv4 "${BASH_REMATCH[1]}"; }
# Where the owner may let peers in from: a private (RFC 1918) or carrier-grade NAT (VPN) range, /16 or narrower, the
# benchmark range 198.18.0.0/15, or one of the three documentation /24s (the examples: 192.0.2, 198.51.100,
# 203.0.113; the rest of those /16s is the internet). Never the internet, never "everywhere".
valid_lan_cidr() {
  valid_cidr "$1" || return 1
  local bits=32 a b c; case $1 in */*) bits="${1#*/}" ;; esac
  (( bits >= 16 )) || return 1
  IFS=. read -r a b c _ <<< "${1%/*}"; a=$((10#$a)); b=$((10#$b)); c=$((10#$c))
  (( a == 10 || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168) || (a == 100 && b >= 64 && b <= 127) \
     || (a == 198 && (b == 18 || b == 19)) \
     || (bits >= 24 && ((a == 192 && b == 0 && c == 2) || (a == 198 && b == 51 && c == 100) || (a == 203 && b == 0 && c == 113))) ))
}
valid_list() { local x ok=1; IFS=, read -ra xs <<< "$2"; (( ${#xs[@]} )) || return 1; for x in "${xs[@]}"; do "$1" "$x" || ok=0; done; (( ok )); }
valid_key() { [[ ${1:-} =~ ^AAAAC3NzaC1lZDI1NTE5[A-Za-z0-9+/]{40,80}=*$ ]]; }   # an ssh-ed25519 public key's base64
valid_name() { [[ ${1:-} =~ ^[a-z0-9][a-z0-9-]{0,23}$ ]]; }
fp_of() { printf 'ssh-ed25519 %s\n' "$1" | ssh-keygen -lf - 2>/dev/null | awk '{ print $2 }'; }
write_atomic() { local t="$1.tmp-$$"; cat > "$t" && chmod "${2:-600}" "$t" && mv -f "$t" "$1"; }
# peers.json only ever becomes a JSON object: when the jq before it failed, the file stays as it was
write_json() { local t="$1.tmp-$$"; cat > "$t"; if "$jq" -e 'type == "object"' "$t" >/dev/null 2>&1; then chmod "${2:-600}" "$t" && mv -f "$t" "$1"; else rm -f "$t"; die "couldn't update $1 (nothing changed there)"; fi; }

# The fields one side announces, in a fixed order: the commitment covers them, and the code covers both sides'
# tr: what that side lets the other do (full, messages, or none: it lets nobody in), so a pairing whose two sides
# don't agree on it shows two different codes
side_str() { printf 'name=%s;os=%s;user=%s;host=%s;ip=%s;hk=%s;ck=%s;tr=%s;n=%s' "$@"; }
commit_of() { printf '%s commit %s' "$PROTO" "$1" | sha256; }
code_of() { # <side a> <side b>: the 6-digit code (sides in name order, so both machines compute the same)
  local a=$1 b=$2 h
  if [[ "$b" < "$a" ]]; then a=$2; b=$1; fi
  h="$(printf '%s code %s %s' "$PROTO" "$a" "$b" | sha256)"
  printf '%06d' $(( 16#${h:0:5} % 1000000 ))
}
show_code() { printf '%s %s' "${1:0:3}" "${1:3:3}"; }

# --- The fleet key: 32 random bytes, kept as hex in a file only the user can read ---
fleet_file="${AGENT_BRIDGE_FLEET_KEY:-$(dirname "$user_cfg")/fleet.key}"
fleet_log="$cache_dir/fleet.log"
fleet_hex() { [ -r "$fleet_file" ] || return 1; local k; k="$(tr -dc '0-9a-f' < "$fleet_file")"; [ ${#k} = 64 ] || return 1; printf '%s' "$k"; }
fleet_id() { printf 'agent-bridge-fleet/1 id %s' "$1" | sha256 | cut -c1-12; }
fleet_fmt() { printf '%s' "$1" | sed -E 's/(.{8})/\1-/g; s/-$//'; }
flog() { mkdir -p "$cache_dir"; printf '%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S)" "$*" >> "$fleet_log"; }
# HMAC-SHA256 (hex) of stdin under the hex key $1. Built from sha256 here, so the key is never on a command line
hmac_hex() {
  local k=$1 i b ip="" op="" inner
  for (( i = 0; i < 64; i++ )); do
    if (( i < ${#k} / 2 )); then b=$(( 16#${k:i*2:2} )); else b=0; fi
    ip+="$(printf '\\x%02x' $(( b ^ 0x36 )))"; op+="$(printf '\\x%02x' $(( b ^ 0x5c )))"
  done
  inner="$( { printf "$ip"; cat; } | sha256)"
  { printf "$op"; printf "$(printf '%s' "$inner" | sed -E 's/(..)/\\x\1/g')"; } | sha256
}
mac_of() { # <key> <signer name> <side a> <side b>
  local a=$3 b=$4
  if [[ "$b" < "$a" ]]; then a=$4; b=$3; fi
  printf '%s mac %s %s %s' "$PROTO" "$2" "$a" "$b" | hmac_hex "$1"
}
cfg_fleet() { "$jq" -r ".fleet.$1 // empty" <<< "$CFG"; }

do_fleet() {
  local sub="${1:-status}"; shift || true
  case $sub in
    init)
      [ "${1:-}" = --force ] || [ ! -e "$fleet_file" ] || die "this machine already has a fleet key ($fleet_file): fleet show prints it; fleet init --force makes a new one (every machine must then join again)"
      mkdir -p "$(dirname "$fleet_file")"
      ( umask 077; rand_hex 32 > "$fleet_file" ); chmod 600 "$fleet_file"
      local k; k="$(fleet_hex)" || die "couldn't write $fleet_file"
      echo "New fleet key (id $(fleet_id "$k")), kept in $fleet_file:"
      if [ -n "$UI" ]; then ui_box "$(fleet_fmt "$k")"; else echo; echo "  $(fleet_fmt "$k")"; echo; fi
      echo "On each machine that should join: agent-bridge fleet join (it asks for this key; paste it there, never in a"
      echo "chat, message or command line). Anyone with the key can pair with machines that accept fleet joins."
      flog "fleet init: id $(fleet_id "$k")" ;;
    join)
      local k=""
      if is_tty; then printf 'Fleet key (from agent-bridge fleet show on a machine in the fleet): ' > /dev/tty; IFS= read -rs k < /dev/tty; echo > /dev/tty
      else IFS= read -r k || true; fi
      k="$(printf '%s' "$k" | tr 'A-F' 'a-f' | tr -dc '0-9a-f')"
      [ ${#k} = 64 ] || die "that isn't a fleet key (64 hex digits, dashes optional)"
      mkdir -p "$(dirname "$fleet_file")"
      ( umask 077; printf '%s\n' "$k" > "$fleet_file" ); chmod 600 "$fleet_file"
      echo "Joined fleet $(fleet_id "$k"). Pair with the others: agent-bridge pair --fleet (machines that accept joins), or pair as usual."
      flog "fleet join: id $(fleet_id "$k")" ;;
    show)
      local k; k="$(fleet_hex)" || die "no fleet key here (agent-bridge fleet init, or fleet join)"
      echo "Fleet key (id $(fleet_id "$k")). It is a secret: type or paste it only into 'agent-bridge fleet join'."
      if [ -n "$UI" ]; then ui_box "$(fleet_fmt "$k")"; else echo "  $(fleet_fmt "$k")"; fi ;;
    status)
      local k
      if k="$(fleet_hex)"; then echo "fleet: $(fleet_id "$k") ($fleet_file)"; else echo "fleet: none (agent-bridge fleet init, or fleet join)"; fi
      echo "accept joins: $( [ "$(cfg_fleet accept)" = true ] && echo "on (while advertise runs), from ${AGENT_BRIDGE_FLEET_NET:-$(cfg_fleet network)}" || echo off)"
      [ -f "$fleet_log" ] && { echo "--- recent (fleet.log)"; tail -5 "$fleet_log"; }
      true ;;
    leave) rm -f "$fleet_file"; echo "Left the fleet (the key is removed here). Pairings made stay; unpair them one by one if needed."; flog "fleet leave" ;;
    accept)
      local on="${1:-}" net=""; shift || true
      while (( $# )); do case $1 in --network) net="${2:?}"; valid_list valid_lan_cidr "$net" || die "--network takes LAN networks or addresses (private ranges, /16 or narrower), comma-separated: '$net'"; shift 2 ;; *) die "fleet accept on|off [--network CIDR[,...]]" ;; esac; done
      case $on in on|off) ;; *) die "fleet accept on|off [--network CIDR[,...]]" ;; esac
      mkdir -p "$(dirname "$user_cfg")"; [ -f "$user_cfg" ] && backup_once "$user_cfg"
      "$jq" --arg on "$on" --arg net "$net" '.fleet.accept = ($on == "on") | if $net != "" then .fleet.network = $net else . end' <<< "$CFG" | write_json "$user_cfg" 600
      CFG="$(cat "$user_cfg")"
      if [ "$on" = on ]; then
        [ -n "$(cfg_fleet network)" ] || echo "Note: without --network, a joining machine is let in from its own addresses, which sshd here must already allow; with --network the fleet's network (which sshd must allow: setup/enable-ssh-$my_os.sh --add <network> $my_user)."
        echo "Fleet joins: on, while 'agent-bridge advertise' runs (advertise --install keeps it running)."
      else echo "Fleet joins: off."; fi
      flog "fleet accept $on${net:+ network $net}" ;;
    *) die "fleet init | join | show | status | leave | accept on|off [--network CIDR]" ;;
  esac
}

# --- What pairing writes, and unpair removes (this machine only) ---
kh_file() { printf '%s/known_hosts' "$ssh_dir"; }
ak_file() { printf '%s/authorized_keys' "$ssh_dir"; }
sc_file() { printf '%s/config' "$ssh_dir"; }
key_file() { printf '%s/agent_bridge_%s_ed25519' "$ssh_dir" "$1"; }
backup_once() { [ -s "$1" ] && [ ! -f "$1.agent-bridge.bak" ] && cp -p "$1" "$1.agent-bridge.bak"; true; }

kh_set() { # <peer> <hk>: pin the host key under the alias bridge-<peer> (replacing an earlier pin for that alias)
  local f; f="$(kh_file)"; touch "$f"
  { awk -v a="bridge-$1" '$1 != a' "$f"; printf 'bridge-%s ssh-ed25519 %s\n' "$1" "$2"; } | write_atomic "$f" 644
}
kh_rm() { local f; f="$(kh_file)"; [ -f "$f" ] || return 0; awk -v a="bridge-$1" '$1 != a' "$f" | write_atomic "$f" 644; }

sc_block() { # <peer> <user> <host>
  cat <<EOF
# agent-bridge:$1 begin (written by agent-bridge pair; agent-bridge unpair $1 removes it)
Host bridge-$1
  HostName $3
  HostKeyAlias bridge-$1
  User $2
  IdentityFile "$(key_file "$1")"
  IdentitiesOnly yes
  StrictHostKeyChecking yes
  ForwardAgent no
  ForwardX11 no
  ClearAllForwardings yes
# agent-bridge:$1 end
EOF
}
sc_strip() { awk -v b="# agent-bridge:$1 begin" -v e="# agent-bridge:$1 end" 'index($0, b) == 1 { skip = 1; next } skip && index($0, e) == 1 { skip = 0; next } !skip' "$2"; }
sc_set() { # <peer> <user> <host>: the block goes before the first Host/Match line, so the global options above stay global
  local f; f="$(sc_file)"; touch "$f"; backup_once "$f"
  sc_strip "$1" "$f" > "$f.strip-$$"
  sc_block "$@" > "$f.block-$$"
  awk -v bf="$f.block-$$" 'BEGIN { while ((getline l < bf) > 0) blk = blk l "\n" }
    !done && $1 ~ /^([Hh][Oo][Ss][Tt]|[Mm][Aa][Tt][Cc][Hh])$/ { printf "%s\n", blk; done = 1 }
    { print } END { if (!done) { if (NR) print ""; printf "%s", blk } }' "$f.strip-$$" | write_atomic "$f" 600
  rm -f "$f.strip-$$" "$f.block-$$"
}
sc_rm() { local f; f="$(sc_file)"; [ -f "$f" ] || return 0; sc_strip "$1" "$f" | write_atomic "$f" 600; }

ak_tag() { printf 'agent-bridge %s to %s' "$1" "$self"; }
# Replaces this peer's earlier line, and an agent-bridge line for the same key under another name. A line for that key
# that agent-bridge didn't write (the owner's own, say) is left exactly as it is: a peer that announces someone
# else's public key must not be able to restrict it.
# The forced command of a messages-only key: the agent-bridge that install-cli keeps at a path that stays the same
# across plugin updates (sshd hands it to the user's shell, so the path is quoted)
MESSAGES_ONLY="${MESSAGES_ONLY:-}"
SERVE_NEEDS="a messages-only key runs the agent-bridge command, which must be at a path that stays: run 'agent-bridge install-cli' first (it writes ~/.local/bin/agent-bridge)"
serve_cmd() { # <peer>
  local w="$HOME/.local/bin/agent-bridge"
  [ -x "$w" ] || return 1
  case $w in *[\'\"\\\$\`]*) return 1 ;; esac
  printf "'%s' serve --peer %s" "$w" "$1"
}
ak_set() { # <peer> <ck> <from>
  local f tag opts=restrict; f="$(ak_file)"; tag="$(ak_tag "$1")"; touch "$f"; backup_once "$f"
  [ -z "$MESSAGES_ONLY" ] || opts="restrict,command=\"$(serve_cmd "$1")$( [ "$MESSAGES_ONLY" != safe ] || echo ' --safe')\""
  { awk -v k="$2" -v t=" $tag" 'substr($0, length($0) - length(t) + 1) == t { next }
      index($0, k) && $0 ~ / agent-bridge [a-z0-9-]+ to [a-z0-9-]+$/ { next } { print }' "$f"
    printf 'from="%s",%s ssh-ed25519 %s %s\n' "$3" "$opts" "$2" "$tag"; } | write_atomic "$f" 600
}
# pair <peer> --limit messages|safe|full: what a paired machine's key may do here, changed without pairing again
do_limit() {
  local f tag line from key
  [ -n "$1" ] || die "pair <peer> --limit messages|safe|full"
  f="$(ak_file)"; tag=" $(ak_tag "$1")"
  line="$(awk -v t="$tag" 'substr($0, length($0) - length(t) + 1) == t' "$f" 2>/dev/null | tail -1)"
  [ -n "$line" ] || die "$1 has no key here ($f has no line tagged '${tag# }'): pair with it first"
  from="$(sed -n 's/^from="\([^"]*\)".*/\1/p' <<< "$line")"
  key="$(awk '{ for (i = 1; i < NF; i++) if ($i == "ssh-ed25519") { print $(i + 1); exit } }' <<< "$line")"
  [ -n "$from" ] && [[ $key =~ ^[A-Za-z0-9+/=]+$ ]] || die "the line for $1 in $f isn't one agent-bridge wrote: left as it is"
  if [ "$2" = safe ]; then
    serve_cmd "$1" > /dev/null || die "$SERVE_NEEDS"
    [ "$(uname -s)" = Darwin ] || command -v unshare > /dev/null 2>&1 || die "the safe tier runs jobs in a sandbox, and this machine has none (no unshare): $1 stays as it is"
    MESSAGES_ONLY=safe; ak_set "$1" "$key" "$from"
    echo "$1's key now runs only this machine's serve, safe tier: messages and tasks, sync, and jobs inside this machine's sandbox (a private home without credentials; no network for a script $1 wrote; build and test from the repo's own config). No run, update-checkout or clean."
    echo "On $1, 'agent-bridge $self ping' notes that (\"link\": \"safe\")."
  elif [ "$2" = messages ]; then
    serve_cmd "$1" > /dev/null || die "$SERVE_NEEDS"
    MESSAGES_ONLY=1; ak_set "$1" "$key" "$from"
    echo "$1's key now runs only this machine's serve: it can exchange messages and tasks, see this project's sessions and ping. No jobs, sync or run."
    echo "On $1, 'agent-bridge $self ping' notes that (\"link\": \"messages\")."
  else
    MESSAGES_ONLY=""; ak_set "$1" "$key" "$from"
    echo "$1's key is a full one again: jobs, sync and run work from there."
    echo "On $1, remove \"link\" from this machine's entry in its peers.json."
  fi
}
ak_rm() { local f t; f="$(ak_file)"; [ -f "$f" ] || return 0; t=" $(ak_tag "$1")"; awk -v t="$t" 'substr($0, length($0) - length(t) + 1) != t' "$f" | write_atomic "$f" 600; }

# The peer's key as a signer of its messages (allowed_signers next to peers.json: "<peer> namespaces=... <key>"),
# written at pairing whichever way the link goes, and gone at unpair
signers_file() { printf '%s/allowed_signers' "$(dirname "$user_cfg")"; }
signer_set() { # <peer> <its client key> (empty: remove)
  local f t; f="$(signers_file)"; mkdir -p "$(dirname "$f")"; t="$f.tmp-$$"
  { [ ! -f "$f" ] || awk -v p="$1" '$1 != p' "$f"; [ -z "${2:-}" ] || printf '%s namespaces="agent-bridge" ssh-ed25519 %s\n' "$1" "$2"; } > "$t" && chmod 600 "$t" && mv -f "$t" "$f" || rm -f "$t"
}
cfg_set_peer() { # <peer> <os> <host> <ips> <unused> <allowed_from or "">
  mkdir -p "$(dirname "$user_cfg")"
  [ ! -f "$user_cfg" ] || CFG="$(cat "$user_cfg")"   # what's there now (another command may have changed it meanwhile)
  [ -f "$user_cfg" ] && backup_once "$user_cfg"
  "$jq" --arg self "$self" --arg p "$1" --arg os "$2" --arg host "$3" --arg ips "$4" --arg back "$5" --arg af "$6" '
    .self //= $self
    | .peers[$p] = ((.peers[$p] // {}) * ({ssh: ("bridge-" + $p), os: $os, name: $host, addresses: ($ips | split(","))}
        + (if $af != "" then {allowed_from: ($af | split(","))} else {} end)))
    | del(.peers[$p].back_ssh)' <<< "$CFG" | write_json "$user_cfg" 600   # (0.7 and earlier: a way back for done messages; they come by long poll now)
  CFG="$(cat "$user_cfg")"
}
cfg_rm_peer() {
  [ -f "$user_cfg" ] || return 0
  CFG="$(cat "$user_cfg")"
  "$jq" --arg p "$1" 'del(.peers[$p]) | if .default_peer == $p then del(.default_peer) else . end' <<< "$CFG" | write_json "$user_cfg" 600
  CFG="$(cat "$user_cfg")"
}

# sshd must let the peer in from its addresses: setup/enable-ssh-<os>.sh --add (needs sudo, so the owner's password)
sshd_etc="${AGENT_BRIDGE_SSHD_ETC:-/etc/ssh}"   # (the tests point it elsewhere; it's only ever read)
# Nothing in sshd's config limits who logs in (AllowUsers, AllowGroups, DenyUsers, DenyGroups outside agent-bridge's
# drop-in), and on macOS Remote Login isn't limited to a list without this user. A file it can't read: can't tell, so no.
sshd_unlimited() {
  local d="$sshd_etc/sshd_config.d/010-agent-bridge.conf" f
  for f in "$sshd_etc/sshd_config" "$sshd_etc"/sshd_config.d/*.conf; do
    [ "$f" != "$d" ] && [ -e "$f" ] || continue
    [ -r "$f" ] || return 1
    ! grep -qiE '^[[:space:]]*(AllowUsers|AllowGroups|DenyUsers|DenyGroups)[[:space:]]' "$f" || return 1
  done
  if [ "$my_os" = macos ] && [ -z "${AGENT_BRIDGE_SSHD_ETC:-}" ] && dseditgroup -o read com.apple.access_ssh >/dev/null 2>&1; then
    dseditgroup -o checkmember -m "$my_user" com.apple.access_ssh >/dev/null 2>&1 || return 1
  fi
}
# The drop-in already has <user>@<each source>: on its AllowUsers line (when the server limits logins), or on its
# sources line (when it doesn't, so nothing else may limit them either)
sshd_allows() { # <from list>
  local d="$sshd_etc/sshd_config.d/010-agent-bridge.conf" x
  [ -r "$d" ] || return 1
  IFS=, read -ra xs <<< "$1"
  for x in "${xs[@]}"; do
    awk -v e="$my_user@$x" '$1 == "AllowUsers" || ($1 == "#" && $2 == "agent-bridge-sources:") { for (i = 2; i <= NF; i++) if ($i == e) f = 1 } END { exit !f }' "$d" || return 1
  done
  grep -q '^AllowUsers ' "$d" || sshd_unlimited
}
port_open() { (exec 3<>/dev/tcp/127.0.0.1/22) 2>/dev/null; }
# A program run as root, asked of the owner in the system's own password dialog: an agent session has no terminal for
# sudo (macOS's administrator prompt; polkit's on a Linux desktop). Every value goes in as an argument, never as script
# text. Its stderr goes to ours; it returns the program's exit code, or 126 when the owner cancelled, nobody could be
# asked, or nobody answered within 3 minutes. Never for an unattended join (advertise): nobody is there to answer.
can_ask_admin() { [ -z "${AGENT_BRIDGE_UNATTENDED:-}" ] && { command -v osascript >/dev/null 2>&1 || { [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && command -v pkexec >/dev/null 2>&1; }; }; }
admin_dialog() { # <why, shown in the dialog> <program> <args>...
  local why=$1 err rc p w n; shift
  can_ask_admin || return 126
  err="$(mktemp "${TMPDIR:-/tmp}/ab-admin.XXXXXX")"
  if command -v osascript >/dev/null 2>&1; then
    osascript -e 'on run argv' -e 'set c to quoted form of item 2 of argv' -e 'repeat with i from 3 to count of argv' \
      -e 'set c to c & " " & quoted form of item i of argv' -e 'end repeat' \
      -e 'do shell script c with prompt (item 1 of argv) with administrator privileges' -e 'end run' "$why" "$@" > /dev/null 2> "$err" &
  else pkexec "$@" > /dev/null 2> "$err" & fi
  p=$!
  ( sleep "${AGENT_BRIDGE_ADMIN_SECONDS:-180}"; kill "$p" 2>/dev/null ) > /dev/null 2>&1 & w=$!
  wait "$p"; rc=$?
  kill "$w" 2>/dev/null; wait "$w" 2>/dev/null
  if (( rc != 0 )) && command -v osascript >/dev/null 2>&1; then
    # osascript ends the error with the program's exit code in brackets; -128 is the owner's Cancel
    n="$(sed -n 's/.*(\(-\{0,1\}[0-9]\{1,\}\))$/\1/p' "$err" | tail -1)"
    case $n in -128|"") rc=126 ;; *) rc=$n ;; esac
  elif (( rc == 127 )); then rc=126; fi   # pkexec: no polkit agent to ask with
  grep -v '^ *$' "$err" >&2; rm -f "$err"
  return "$rc"
}
# The setup script's lid rule (a laptop's jobs may keep it running with the lid closed) is here, or isn't needed: no
# lid, or (Linux) no polkit. A laptop paired before the rule existed gets it when it pairs again.
lid_ready() {
  [ -z "${AGENT_BRIDGE_SSHD_ETC:-}" ] || return 0   # (the tests' sshd isn't this machine's)
  if [ "$my_os" = macos ]; then
    case "$(pmset -g batt 2>/dev/null)" in *InternalBattery*) ;; *) return 0 ;; esac
    [ -e /etc/sudoers.d/agent-bridge ] && sudo -n -l /usr/bin/pmset -a disablesleep 1 > /dev/null 2>&1
  else
    { ls -d /proc/acpi/button/lid/* || ls -d /sys/class/power_supply/BAT*; } > /dev/null 2>&1 || return 0
    [ -d /etc/polkit-1/rules.d ] || [ -d /etc/polkit-1/localauthority ] || return 0
    [ -e /etc/polkit-1/rules.d/49-agent-bridge.rules ] || [ -e /etc/polkit-1/localauthority/50-local.d/49-agent-bridge.pkla ]
  fi
}
sshd_off() { if [ "$my_os" = macos ]; then echo "Remote Login is off: turn it on in System Settings > General > Sharing > Remote Login"; else echo "nothing listens on port 22: start the SSH server (sudo systemctl enable --now ssh, or sshd)"; fi; }
sshd_allow() { # <from list>; prints one line: what happened (the explanations for a sudo prompt go to stderr)
  local s="$plugin/setup/enable-ssh-$my_os.sh" rc lid=""
  lid_ready || lid=", and let its jobs keep this laptop running with the lid closed (on AC power)"
  if [ "${AGENT_BRIDGE_PAIR_SSHD:-}" = skip ]; then echo "sshd: left as it is (AGENT_BRIDGE_PAIR_SSHD=skip)"; return 0; fi
  if sshd_allows "$1" && port_open && [ -z "$lid" ]; then echo "sshd: already allows $my_user from $1"; return 0; fi
  if is_tty && [ -z "${PAIR_BG:-}" ]; then
    say "sshd must allow $my_user from $1$lid: running sudo $s --add $1 $my_user (your password)"
    sudo "$s" --add "$1" "$my_user" >&2; rc=$?
  elif sudo -n true 2>/dev/null; then sudo -n "$s" --add "$1" "$my_user" >/dev/null 2>&1; rc=$?
  else
    admin_dialog "agent-bridge pair: let ${peer:-the other machine} in over SSH, as $my_user, from $1 only (key only, no forwarding)$lid. Type your password only if you started this pairing." \
      /bin/bash "$s" --add "$1" "$my_user" 2>/dev/null; rc=$?
  fi
  case $rc in
    0) echo "sshd: allows $my_user from $1"; return 0 ;;
    3) echo "sshd: allows $my_user from $1, but $(sshd_off)"; return 1 ;;
  esac
  if sshd_unlimited && port_open; then   # not updated, but nothing here keeps the peer out: only the hardening is missing
    echo "sshd: lets $my_user in already (nothing here limits who logs in); to add the hardening for these logins (key only, no forwarding), the owner runs, on this machine: sudo '$s' --add $1 $my_user"
    return 0
  fi
  echo "sshd: NOT updated. The owner runs, on this machine: sudo '$s' --add $1 $my_user"
  return 1
}

# --- discover ---
do_discover() {
  local secs=4 json="" raw_p raw_a wp wa line inst name os host ip hk paired pin
  while (( $# )); do case $1 in --seconds) secs="${2:?}"; shift 2 ;; --json) json=1; shift ;; --porcelain) json=porcelain; shift ;; *) die "discover [--seconds N] [--json]" ;; esac; done
  [[ $secs =~ ^[0-9]+$ ]] || die "--seconds takes a number"
  ds_backend >/dev/null || exit 2
  raw_p="$(mktemp "${TMPDIR:-/tmp}/ab-disc.XXXXXX")"; raw_a="$(mktemp "${TMPDIR:-/tmp}/ab-disc.XXXXXX")"
  wp="$(ds_watch "$PT" "$raw_p")"; wa="$(ds_watch "$AT" "$raw_a")"
  sleep "$secs"; ds_unpublish "$wp"; ds_unpublish "$wa"
  { ds_list "$raw_a" | sed 's/^/advertising\t/'; ds_list "$raw_p" | awk -F'\t' '$1 !~ /_/' | sed 's/^/pairing\t/'; } > "$raw_a.all"
  rm -f "$raw_p" "$raw_a"
  [ -z "$json" ] || [ "$json" = porcelain ] || printf '['
  local first=1 seen=" "
  while IFS= read -r line; do
    local mode="${line%%$'\t'*}" rec="${line#*$'\t'}"
    inst="${rec%%$'\t'*}"; name="$(ds_get "$rec" name)"
    [ "$name" = "$inst" ] && valid_name "$name" && [ "$name" != "$self" ] || continue
    case $seen in *" $name "*) continue ;; esac; seen+="$name "
    os="$(ds_get "$rec" os)"; host="$(ds_get "$rec" host)"; ip="$(ds_get "$rec" ip)"; hk="$(ds_get "$rec" hk)"
    paired=no; pin=""
    if "$jq" -e --arg p "$name" '.peers[$p]' <<< "$CFG" >/dev/null 2>&1; then
      paired=yes
      pin="$(ssh-keygen -F "bridge-$name" -f "$(kh_file)" 2>/dev/null | awk '$2 == "ssh-ed25519" { print $3; exit }')"
      if [ -n "$hk" ] && valid_key "$hk" && [ -n "$pin" ] && [ "$pin" != "$hk" ]; then paired="yes, HOST KEY DIFFERS from the pinned one"; fi
    fi
    if [ "$json" = porcelain ]; then printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$name" "$mode" "$os" "$host" "$ip" "${paired%%,*}"
    elif [ -n "$json" ]; then
      (( first )) || printf ','; first=0
      "$jq" -cn --arg n "$name" --arg m "$mode" --arg os "$os" --arg h "$host" --arg ip "$ip" --arg p "$paired" --arg fp "$( [ -n "$hk" ] && valid_key "$hk" && fp_of "$hk")" \
        '{name: $n, mode: $m, os: $os, host: $h, addresses: ($ip | split(",") | map(select(. != ""))), paired: $p, host_key: $fp}'
    else
      printf '%-16s %-11s os=%-7s host=%s ip=%s paired=%s%s\n' "$name" "$mode" "${os:-?}" "${host:-?}" "${ip:-?}" "$paired" "$( [ -n "$hk" ] && valid_key "$hk" && printf ' host_key=%s' "$(fp_of "$hk")")"
    fi
  done < "$raw_a.all"
  rm -f "$raw_a.all"
  [ -z "$json" ] || [ "$json" = porcelain ] || echo ']'
  [ -n "$json" ] || [ "$seen" != " " ] || echo "No other agent-bridge machine is pairing or advertising on this LAN (looked for ${secs}s)."
  return 0
}

# lookup <peer> <alias>: the addresses <peer> announces, but only when its host key is the one pinned under <alias>
do_lookup() {
  local p=$1 alias=${2:-bridge-$1} pin raw w line hk
  valid_name "$p" || exit 2
  pin="$(ssh-keygen -F "$alias" -f "$(kh_file)" 2>/dev/null | awk '$2 == "ssh-ed25519" { print $3; exit }')"
  [ -n "$pin" ] || exit 1
  ds_backend >/dev/null 2>&1 || exit 1
  raw="$(mktemp "${TMPDIR:-/tmp}/ab-look.XXXXXX")"
  w="$(ds_watch "$AT" "$raw")"; sleep "${AGENT_BRIDGE_LOOKUP_SECONDS:-3}"; ds_unpublish "$w"
  line="$(ds_list "$raw" | awk -F'\t' -v p="$p" '$1 == p' | tail -1)"; rm -f "$raw"
  [ -n "$line" ] || exit 1
  hk="$(ds_get "$line" hk)"
  [ "$hk" = "$pin" ] || { say "$p announces a host key that isn't the pinned one: ignored"; exit 1; }
  ds_get "$line" ip | tr ',' '\n' | while read -r a; do valid_ipv4 "$a" && echo "$a"; done
}

# --- pair ---
state_dir="$cache_dir/pair"
st_file="$state_dir/state"
pair_usage() { die "pair [<peer>] [--network CIDR[,...]] [--no-accept] [--messages-only] [--host <ssh target>] [--timeout S] [--bg] | pair --check | --status | --confirm | --cancel | pair <peer> --limit messages|safe|full"; }
worker_alive() { [ -f "$state_dir/pid" ] && kill -0 "$(cat "$state_dir/pid")" 2>/dev/null; }

# pair --check: what this machine still needs before it can pair, one line each: "ok", "warn" (pairing deals with it,
# or it only matters sometimes) or "needs the owner:" with what to do. Read-only: nothing is announced, written or
# asked. Exit 1 when something needs the owner. pair --bg runs it first.
# Whether the owner can run agent-bridge in a terminal (for pairing there, and on the other machine): install-cli's state
cli_check() { # <ok fn> <warn fn>
  local st; st="$(bash "$plugin/lib/integrate/integrate.sh" install-cli --status 2>/dev/null)" || return 0
  case $st in
    *"command: none"*|*"is a link"*) "$2" "agent-bridge isn't a command in your terminal yet: agent-bridge install-cli puts it there (each new Claude Code session does it by itself)" ;;
    *"on PATH: no"*) "$2" "agent-bridge is in ~/.local/bin, which isn't on your terminal's PATH: agent-bridge install-cli adds it to your shell's profile" ;;
    *"on PATH: in new terminals"*) "$1" "agent-bridge in your terminal: open a new terminal window to have it" ;;
    *) "$1" "agent-bridge in your terminal: ~/.local/bin/agent-bridge" ;;
  esac
}
do_check() { # <accept: 1, or "" for --no-accept>
  local accept=$1 needs=0 b ips fk
  c_ok() { if [ -n "$UI" ]; then ui_check ok "$*"; else echo "ok    $*"; fi; }; c_warn() { if [ -n "$UI" ]; then ui_check warn "$*"; else echo "warn  $*"; fi; }
  c_need() { if [ -n "$UI" ]; then ui_check need "$*"; else echo "needs the owner: $*"; fi; needs=$((needs + 1)); }
  [ -z "$UI" ] || ui_head "Ready to pair?" "what this machine needs; nothing is changed"
  c_ok "jq: $jq"
  if command -v ssh-keygen >/dev/null 2>&1; then c_ok "OpenSSH: $(command -v ssh-keygen)"; else c_need "OpenSSH (ssh-keygen): install it with your package manager"; fi
  if b="$(ds_backend 2>/dev/null)"; then c_ok "finding machines on the LAN: $b"; else c_need "$(ds_backend 2>&1 >/dev/null)"; fi
  ips="$(my_ips)"
  if [ -n "$ips" ] && valid_list valid_ipv4 "$ips"; then c_ok "this machine: $self ($my_os, $my_user@$my_host, $ips)"; else c_need "a LAN IPv4 address: this machine has none"; fi
  [[ $my_user =~ ^[A-Za-z0-9._-]{1,64}$ ]] || c_need "a user name of letters, digits, . _ - only ('$my_user' can't be used for pairing)"
  if fk="$(fleet_hex)"; then c_ok "fleet $(fleet_id "$fk"): pairing with another member needs no code"; fi
  cli_check c_ok c_warn
  if [ -n "$accept" ]; then
    if [ -r "$host_key_file" ]; then c_ok "SSH host key: $(ssh-keygen -lf "$host_key_file" 2>/dev/null | awk '{ print $2 }')"
    elif is_tty; then c_warn "no SSH host key yet: pair makes it first (sudo ssh-keygen -A; it opens nothing)"
    elif can_ask_admin; then c_warn "no SSH host key yet: pair asks for the owner's password to make it first (ssh-keygen -A; it opens nothing)"
    else c_need "SSH host keys: sudo ssh-keygen -A (or pair --no-accept: this machine then only connects out)"; fi
    if [ "${AGENT_BRIDGE_PAIR_SSHD:-}" = skip ]; then c_ok "sshd: left as it is (AGENT_BRIDGE_PAIR_SSHD=skip)"
    elif port_open; then c_ok "the SSH server listens on port 22"
    elif [ "$my_os" = macos ]; then c_warn "Remote Login is off: pairing turns it on once the code is confirmed (the owner's password), or turn it on in System Settings > General > Sharing"
    elif command -v sshd >/dev/null 2>&1 || [ -x /usr/sbin/sshd ]; then c_warn "nothing listens on port 22: pairing starts the SSH server once the code is confirmed (the owner's password)"
    else c_need "an SSH server: apt install openssh-server (or dnf install openssh-server)"; fi
    if [ "$my_os" = linux ] && [ "${AGENT_BRIDGE_PAIR_SSHD:-}" != skip ] && [ -r "$sshd_etc/sshd_config" ] && ! grep -qsE '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/' "$sshd_etc/sshd_config"; then
      c_need "'Include /etc/ssh/sshd_config.d/*.conf' at the top of /etc/ssh/sshd_config (pairing's sshd settings go there)"
    fi
  fi
  # From an agent session (no terminal) this machine's code is shown in a window, and the owner confirms in a dialog
  if ! is_tty && [ -z "$fk" ]; then
    if [ "$my_os" = macos ] && [ "$(launchctl managername 2>/dev/null)" != Aqua ]; then
      c_warn "no desktop session here (an SSH login?): from an agent session, pairing can't show its code or ask for the other's; run 'agent-bridge pair' in a terminal on this machine"
    elif [ "$my_os" = linux ] && { [ -z "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] || ! { command -v zenity >/dev/null 2>&1 || command -v kdialog >/dev/null 2>&1; }; }; then
      c_warn "no desktop with zenity or kdialog here: the owner confirms in a terminal on this machine (agent-bridge pair --confirm, an SSH login is fine), which shows this machine's code too"
    fi
  fi
  if [ -n "$UI" ]; then
    echo
    if (( needs )); then printf '  %s\n' "$(ui_c '1;31' "Not ready yet: $needs to fix first (marked $(if [ -n "$UU" ]; then echo '✗'; else echo '[!!]'; fi) above)")"; echo; return 1; fi
    printf '  %s\n' "$(ui_c '1;32' "Ready to pair")"; ui_wrap 2 "Run this here and on the other machine, at about the same time:"; echo; ui_cmd "agent-bridge pair" ""; echo; return 0
  fi
  if (( needs )); then echo "Not ready to pair: $needs thing(s) above need the owner first."; return 1; fi
  echo "Ready to pair: run 'agent-bridge pair' here and on the other machine at about the same time."
}

do_pair() {
  local peer="" network="" accept=1 timeout=300 bg="" worker="" fleet="" fleet_only="" check="" limit="" host="" a=("$@")
  while (( $# )); do
    case $1 in
      --status) [ -f "$st_file" ] || { [ -s "$state_dir/log" ] || { echo "No pairing has run on this machine."; exit 0; }
          echo "phase=none (the last pairing stopped before it began)"; echo "--- log"; tail -15 "$state_dir/log"; exit 0; }
        cat "$st_file"; worker_alive || echo "(not running)"; [ -f "$state_dir/log" ] && { echo "--- log"; tail -15 "$state_dir/log"; }; exit 0 ;;
      --confirm) case ${2:-} in ""|-*) ;; *) die "pair --confirm takes no code: run it, and the owner types the code the OTHER machine shows into the prompt or dialog it opens here (an agent can't)" ;; esac
        worker_alive || die "no pairing is waiting here (agent-bridge pair --status)"
        grep -q '^phase=code' "$st_file" 2>/dev/null || die "this pairing isn't waiting for a code (agent-bridge pair --status)"
        local out rc=0; out="$(ask_owner_code)" || rc=$?
        (( rc != 2 )) || die "no terminal or desktop here to ask the owner: run 'agent-bridge pair --confirm' in a terminal on this machine"
        (( rc == 0 )) || die "not confirmed (cancelled, timed out, or not a 6-digit code): the pairing still waits; run pair --confirm again, or pair --cancel"
        # The code, and what the owner was shown about who gets in: the worker checks both, so a state file changed
        # under the dialog can't make the owner approve something else
        { sed -n 1p <<< "$out"; printf 'shown=%s\nwide=%s\n' "$(sed -n 2p <<< "$out")" "$(sed -n 3p <<< "$out")"; } > "$state_dir/confirm"
        local _i; for _i in $(seq 1 30); do sleep 1; grep -qE '^phase=(applying|applied|done|failed)' "$st_file" 2>/dev/null && break; done
        cat "$st_file"; exit 0 ;;
      --cancel) worker_alive || { echo "No pairing is running."; exit 0; }; touch "$state_dir/cancel"; echo "Cancelling."; exit 0 ;;
      --network) network="${2:?--network takes CIDR[,...]}"; valid_list valid_lan_cidr "$network" || die "--network takes LAN networks or addresses (private ranges, /16 or narrower), comma-separated: '$network'"; shift 2 ;;
      --no-accept) accept=""; shift ;;
      --messages-only) MESSAGES_ONLY=1; shift ;;
      --host) host="${2:-}"; [[ $host =~ ^[A-Za-z0-9_][A-Za-z0-9._@-]*$ ]] || die "--host takes an SSH target you can already log in to: a Host from ~/.ssh/config, or user@host"; shift 2 ;;
      --relay-start) relay_start; exit $? ;;
      --relay-sync) relay_sync; exit $? ;;
      --limit) limit="${2:-}"; case $limit in messages|safe|full) ;; *) die "--limit takes messages, safe or full" ;; esac; shift 2 ;;
      --timeout) timeout="${2:?}"; [[ $timeout =~ ^[0-9]+$ ]] || die "--timeout takes seconds"; shift 2 ;;
      --bg) bg=1; shift ;;
      --check) check=1; shift ;;
      --worker) worker=1; shift ;;
      --fleet) fleet=1; shift ;;
      --fleet-only) fleet_only=1; shift ;;
      -*) pair_usage ;;
      *) [ -z "$peer" ] || pair_usage; peer="$1"; shift ;;
    esac
  done
  [ -z "$peer" ] || valid_name "$peer" || die "a peer name is lowercase letters, digits and dashes (up to 24): '$peer'"
  [ "$peer" != "$self" ] || die "that's this machine's own name ($self)"
  if [ -n "$limit" ]; then do_limit "$peer" "$limit"; exit 0; fi
  if [ -n "$MESSAGES_ONLY" ]; then
    [ -n "$accept" ] || die "--messages-only says what the other machine may do here; with --no-accept it does nothing here at all"
    [ -z "$fleet" ] || die "--messages-only is for a pairing with one machine, not for a fleet"
    serve_cmd x > /dev/null || die "$SERVE_NEEDS"
  fi
  if [ -n "$check" ]; then do_check "$accept"; exit $?; fi
  mkdir -p "$state_dir"; chmod 700 "$state_dir" 2>/dev/null
  # pair --host: start the other machine's pairing over the login this one has there, and carry the records over it
  if [ -n "$host" ] && [ -z "${PAIR_RELAY_HOST:-}" ]; then
    [ -z "$fleet" ] || die "--host pairs with one machine, not with a fleet"
    worker_alive && die "a pairing is already running here (agent-bridge pair --status, or --cancel)"
    local rout rline rself rclient
    export PAIR_RELAY_HOST="$host"
    # agent-bridge on the other machine: on its PATH, or where install-cli puts it (~/.local/bin is on PATH only in a
    # login shell's profile on most Linux and macOS machines, and 'ssh host command' doesn't read that)
    export PAIR_RELAY_AB=agent-bridge
    rout="$(ssh -o ConnectTimeout=15 -- "$host" 'agent-bridge pair --relay-start' 2>&1)"
    if [ $? = 127 ] || grep -qiE 'agent-bridge: (command )?not found|not recognized' <<< "$rout"; then
      PAIR_RELAY_AB='~/.local/bin/agent-bridge'
      rout="$(ssh -o ConnectTimeout=15 -- "$host" "$PAIR_RELAY_AB pair --relay-start" 2>&1)"
    fi
    grep -q '^RELAY ' <<< "$rout" \
      || die "couldn't start the pairing on $host: $(grep -v '^$' <<< "$rout" | tail -1). It takes an SSH login you already have there, and agent-bridge on its PATH (agent-bridge install-cli on that machine)"
    rline="$(grep -m1 '^RELAY ' <<< "$rout" | tr -d '\r')"
    rself="$(sed -n 's/.* self=\([^ ]*\).*/\1/p' <<< "$rline")"; rclient="$(sed -n 's/.* client=\([^ ]*\).*/\1/p' <<< "$rline")"
    valid_name "$rself" && valid_ipv4 "$rclient" || die "$host didn't answer as agent-bridge pair --relay-start does: $(tail -1 <<< "$rout")"
    [ -z "$peer" ] || [ "$peer" = "$rself" ] || die "$host calls itself '$rself', not '$peer'"
    peer="$rself"
    rm -rf "$relay_dir"; mkdir -p "$relay_dir/$PT"
    # This machine announces the address the other one sees it at, and both find each other in the relay folder
    export AGENT_BRIDGE_DISCOVERY="dir:$relay_dir" AGENT_BRIDGE_MY_IPS="$rclient" DS_HOST="$rclient"
    my_host="$rclient"
    echo "Started the pairing on $rself ($host). Its owner confirms there: agent-bridge pair --confirm (a dialog on its desktop, or its terminal)."
  fi
  if [ -n "$fleet" ]; then pair_fleet "$timeout"; return; fi
  if [ -n "$bg" ]; then
    worker_alive && die "a pairing is already running here (agent-bridge pair --status, or --cancel)"
    # What would stop it, before the other machine is asked to start: said now, with what the owner does about it
    local pre prc=0; pre="$(UI=""; do_check "$accept")" || prc=$?
    grep -E '^(warn|needs)' <<< "$pre" || true
    if (( prc )); then
      rm -f "$state_dir/confirm" "$state_dir/cancel"
      st failed "reason=$(grep -m1 '^needs the owner: ' <<< "$pre" | sed 's/^needs the owner: /needs the owner first: /')"
      tail -1 <<< "$pre"; exit 1
    fi
    rm -f "$state_dir/confirm" "$state_dir/cancel" "$state_dir/code" "$st_file"
    local w=() x; for x in "${a[@]}"; do [ "$x" = --bg ] || w+=("$x"); done
    PAIR_BG=1 nohup bash "$src" pair --worker ${w[@]+"${w[@]}"} </dev/null > "$state_dir/log" 2>&1 &
    echo $! > "$state_dir/pid"
    local _i; for _i in $(seq 1 "${PAIR_BG_WAIT:-60}"); do
      sleep 1; grep -qE '^phase=(code|failed|done)' "$st_file" 2>/dev/null && break
      worker_alive || { sleep 1; break; }   # it stopped: say why, now
    done
    if [ ! -f "$st_file" ] && ! worker_alive; then   # it stopped before it could write anything: its log says why
      st failed "reason=$(grep -v '^ *$' "$state_dir/log" 2>/dev/null | tail -1 | sed 's/^agent-bridge: //')"
    fi
    cat "$st_file" 2>/dev/null
    grep -q '^phase=failed' "$st_file" 2>/dev/null && exit 1
    grep -q '^phase=code' "$st_file" 2>/dev/null && echo "Next: agent-bridge pair --confirm. It asks the owner, in a dialog on this machine (or this terminal), for the code the OTHER machine shows; an agent can't answer it"
    worker_alive && ! grep -qE '^phase=(code|done)' "$st_file" 2>/dev/null && echo "Still looking (agent-bridge pair --status)."
    exit 0
  fi
  [ -n "$worker" ] || { worker_alive && die "a pairing is already running here (agent-bridge pair --status, or --cancel)"; echo $$ > "$state_dir/pid"; rm -f "$state_dir/confirm" "$state_dir/cancel" "$state_dir/code"; }
  pair_run "$peer" "$network" "$accept" "$timeout" "$fleet_only"
}

# pair --fleet: every fleet member that accepts joins (it advertises fl=<our fleet> acc=1) and isn't paired here yet
pair_fleet() {
  local timeout=${1:-300} k fl raw w line n done_any="" failed=0
  k="$(fleet_hex)" || die "no fleet key here: agent-bridge fleet join first"
  fl="$(fleet_id "$k")"
  ds_backend >/dev/null || exit 2
  raw="$(mktemp "${TMPDIR:-/tmp}/ab-fleet.XXXXXX")"
  w="$(ds_watch "$AT" "$raw")"; sleep "${AGENT_BRIDGE_LOOKUP_SECONDS:-4}"; ds_unpublish "$w"
  while IFS= read -r line; do
    n="${line%%$'\t'*}"
    valid_name "$n" && [ "$n" != "$self" ] && [ "$(ds_get "$line" fl)" = "$fl" ] && [ "$(ds_get "$line" acc)" = 1 ] || continue
    if "$jq" -e --arg p "$n" '.peers[$p]' <<< "$CFG" >/dev/null 2>&1; then echo "$n: already paired here"; continue; fi
    echo "== pairing with $n (fleet $fl)"
    if bash "$src" pair "$n" --fleet-only --timeout "$timeout"; then done_any=1; else failed=$((failed + 1)); fi
    CFG="$(cat "$user_cfg" 2>/dev/null || echo '{}')"
  done < <(ds_list "$raw")
  rm -f "$raw"
  [ -n "$done_any" ] || (( failed )) || echo "No fleet member that accepts joins is advertising on this LAN (fleet $fl). On those machines: agent-bridge fleet accept on, and agent-bridge advertise --install."
  (( failed == 0 ))
}

PUBS=(); WATCH=""; NEW_KEY=""; APPLIED=""; RAW=""; OK_AT=0; CODE_PID=""; TELL_C=""; TELL_TO=""; TELLING=""
# --- Pairing by address: pair --host <ssh target> ---
# Two machines that can't hear each other's mDNS (a VPN, another subnet) can still pair when this one already has an
# SSH login on the other: the announcements each side would send on the LAN are carried over that login instead. This
# side starts the other's pairing (`pair --relay-start` there, which pairs in the background with a folder as its
# network) and then passes the two sides' records back and forth once a second (`pair --relay-sync`). The protocol,
# the code and both owners' confirmations are the same; each machine announces the address the SSH connection shows
# for it (SSH_CONNECTION), which is the one the other can reach.
relay_dir="$state_dir/relay"
RELAY_PID=""
relay_recs() { # this machine's own records in the relay folder, as "<instance> TAB <host> TAB <port> TAB <txt>" lines
  local f n
  for f in "$relay_dir/$PT"/*; do
    n="${f##*/}"
    case $n in *.tmp) continue ;; "$self"|"${self}_"*) [ ! -f "$f" ] || head -1 "$f" ;; esac
  done
}
relay_take() { # stdin: "SELF <name>", then that machine's records: they replace the ones held for it here
  local d="$relay_dir/$PT" line other inst rest f seen=" "
  IFS= read -r line || return 1
  line="${line%$'\r'}"; other="${line#SELF }"; valid_name "$other" && [ "$other" != "$self" ] || return 1
  mkdir -p "$d"
  while IFS=$'\t' read -r inst rest; do
    rest="${rest%$'\r'}"
    [[ $inst == "$other" || $inst =~ ^"$other"_[a-z0-9]{1,8}$ ]] || continue
    case $rest in *$'\n'*|"") continue ;; esac
    printf '%s\t%s\n' "$inst" "$rest" > "$d/$inst.tmp" && mv -f "$d/$inst.tmp" "$d/$inst"; seen+="$inst "
  done
  for f in "$d/$other" "$d/${other}_"*; do
    [ -f "$f" ] || continue
    case $f in *.tmp) continue ;; esac
    case $seen in *" ${f##*/} "*) ;; *) rm -f "$f" ;; esac   # (withdrawn there)
  done
}
relay_ssh() { ssh -o BatchMode=yes -o ConnectTimeout=10 ${RELAY_CTL[@]+"${RELAY_CTL[@]}"} -- "$PAIR_RELAY_HOST" "$@"; }
relay_loop() {
  local out
  while :; do
    if out="$( { echo "SELF $self"; relay_recs; } | relay_ssh "${PAIR_RELAY_AB:-agent-bridge} pair --relay-sync" 2>/dev/null)"; then relay_take <<< "$out" || true; fi
    sleep 1
  done
}
relay_start() { # (the other machine runs this here, over its SSH login)
  local c s x
  read -r c x s x <<< "${SSH_CONNECTION:-}"
  valid_ipv4 "$c" && valid_ipv4 "$s" || die "pair --relay-start is run over SSH by 'agent-bridge pair --host' on the other machine (and over IPv4)"
  worker_alive && die "a pairing is already running on $self (agent-bridge pair --status there, or --cancel)"
  mkdir -p "$state_dir"; chmod 700 "$state_dir" 2>/dev/null
  rm -rf "$relay_dir"; mkdir -p "$relay_dir/$PT"
  echo "RELAY self=$self client=$c server=$s"
  # (it waits only for an early failure: the code needs the records the other machine relays once this returns)
  PAIR_BG_WAIT=3 AGENT_BRIDGE_DISCOVERY="dir:$relay_dir" AGENT_BRIDGE_MY_IPS="$s" DS_HOST="$s" bash "$src" pair --bg
}
relay_sync() {
  [ -d "$relay_dir/$PT" ] || die "no pairing by address is running on $self"
  relay_take || die "not a relay request"
  echo "SELF $self"; relay_recs
}
pair_cleanup() {
  local p left=$(( OK_AT + 6 - $(date +%s) ))
  [ -z "$CODE_PID" ] || kill "$CODE_PID" 2>/dev/null   # this machine's code window: the pairing is over
  rm -f "$state_dir/code"
  if [ -n "$NEW_KEY" ] && [ -z "$APPLIED" ]; then rm -f "$NEW_KEY" "$NEW_KEY.pub"; fi
  # Keep "<self>_ok" up a few seconds after it went out, so the other side sees it even when this side ends first
  [ -z "$TELLING" ] || ui_wait "Letting $TELL_TO know"
  (( OK_AT == 0 || left <= 0 )) || sleep "$left"
  [ -z "$TELLING" ] || ui_clear
  for p in ${PUBS[@]+"${PUBS[@]}"}; do ds_unpublish "$p"; done
  [ -z "$WATCH" ] || ds_unpublish "$WATCH"
  [ -z "$RELAY_PID" ] || { kill "$RELAY_PID" 2>/dev/null; RELAY_PID=""; }
  [ -z "$RAW" ] || rm -f "$RAW" "$RAW.new"
  rm -f "$state_dir/pid"
}
# The code from the owner, for pair --confirm: typed at this terminal, or into a dialog on this machine's desktop.
# Never from an argument, a pipe or a file, so an agent can't confirm a pairing in the owner's place.
# 0 and two lines: the code, and the addresses the owner was told the peer would be let in from; 1 not confirmed;
# 2 no terminal and no desktop to ask on.
# The owner may let the peer in from its whole network instead of only the addresses it announced, for a machine that
# moves between DHCP leases there. Offered only to the owner (the prompt or dialog that asks for the code), only when
# that's a LAN network and the addresses weren't chosen otherwise (--network, a fleet's network). Its whole network is
# the one this machine shares with it, as wide as this machine's interface there says (a /22 at home, a /16 in an
# office; never wider than /16); when they share none, the /24 around the peer's first address. Prints the network, or
# nothing. (AGENT_BRIDGE_MY_NETS, "<address>/<bits>,...": this machine's networks, for the tests.)
lan_nets() { # "<address> <bits>" per LAN address of this machine
  if [ -n "${AGENT_BRIDGE_MY_NETS:-}" ]; then tr ',' '\n' <<< "$AGENT_BRIDGE_MY_NETS" | awk -F/ 'NF == 2 { print $1, $2 }'; return; fi
  local all lan
  all="$(if_addrs | awk '$2 !~ /^(127|169\.254)\./')"
  lan="$(awk -v x="$NOT_LAN_IF" '$1 !~ x' <<< "$all")"
  awk '{ print $2, $3 }' <<< "${lan:-$all}"
}
wide_net() { # <peer addresses> <what it would be let in from>
  local first="${1%%,*}" n bits=24 a b
  [ -n "$first" ] && [ "$2" = "$1" ] && valid_ipv4 "$first" || return 0
  while read -r a b; do
    valid_ipv4 "$a" && [[ $b =~ ^[0-9]+$ ]] && (( b >= 1 && b <= 32 )) || continue
    if [ "$(net_of "$first" "$b")" = "$(net_of "$a" "$b")" ]; then bits=$(( b < 16 ? 16 : b )); break; fi
  done < <(lan_nets)
  n="$(net_of "$first" "$bits")/$bits"; if valid_lan_cidr "$n"; then printf '%s' "$n"; fi
}
ask_owner_code() {
  local peer addr fp from msg c="" out btn="" wide=0 net w
  st_kv() { sed -n "s/^$1=//p" "$st_file" | head -1; }
  peer="$(st_kv peer)"; addr="$(st_kv peer_addresses)"; fp="$(st_kv peer_host_key)"; from="$(st_kv accept_from)"
  net="$( [ -z "$from" ] || [ "$from" = - ] || wide_net "$addr" "$from")"
  msg="Pairing $self with $peer ($addr), host key $fp."
  [ -z "$from" ] || [ "$from" = - ] || msg+=" $peer will be let in here from $from."
  [ -z "$net" ] || msg+=" (Or from all of $net, its network, if it moves between addresses there: your choice.)"
  msg+=" Type the 6-digit code that $peer shows (the other machine's screen, not this one's):"
  if is_tty; then
    # A machine with no desktop (a server reached over SSH) had nowhere to show its own code: it's shown here, on the
    # owner's terminal, for the owner to type on the other machine
    if [ -n "$UI" ]; then
      local bl=("Pairing $self $(ui_arrow) $peer" "address   $addr" "host key  $fp")
      [ -z "$from" ] || [ "$from" = - ] || bl+=("let in    $from")
      [ ! -s "$state_dir/code" ] || bl+=("" "CODE   $(cat "$state_dir/code")   (this machine's: type it on $peer)")
      ui_box "${bl[@]}" > /dev/tty
      printf '  Type the 6-digit code that %s shows (the other machine'"'"'s screen, not this one'"'"'s)\n  Code: ' "$peer" > /dev/tty
    else
      [ ! -s "$state_dir/code" ] || printf '\n  This machine'"'"'s code, to type on %s:  %s\n\n' "$peer" "$(cat "$state_dir/code")" > /dev/tty
      printf '%s\nCode: ' "$msg" > /dev/tty
    fi
    IFS= read -r c < /dev/tty
    if [ -n "$net" ]; then if [ -n "$UI" ]; then ui_q_net "$peer" "$from" "$net"; else printf 'Let %s in from %s only (Enter), or from all of %s (w)? ' "$peer" "$from" "$net"; fi > /dev/tty; IFS= read -r w < /dev/tty; [ -z "$UI" ] || case $w in [Yy]|[Yy][Ee][Ss]) w=w ;; *) w="" ;; esac; [ "$w" != w ] || wide=1; fi
  elif command -v osascript >/dev/null 2>&1; then
    out="$(osascript -e 'on run argv' -e 'if item 2 of argv is "" then' -e 'set b to {"Cancel", "Pair"}' -e 'else' \
      -e 'set b to {"Cancel", "Pair: all of " & item 2 of argv, "Pair"}' -e 'end if' \
      -e 'set r to display dialog (item 1 of argv) default answer "" with title "agent-bridge pair" buttons b default button "Pair" with icon caution giving up after 240' \
      -e 'return (button returned of r) & "|" & (text returned of r)' -e 'end run' "$msg" "$net" 2>/dev/null)" || return 1
    case $out in *"|"*) btn="${out%%|*}"; c="${out#*|}" ;; *) c="$out" ;; esac
    case $btn in "Pair: all of "*) wide=1 ;; esac
  elif [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && command -v zenity >/dev/null 2>&1; then
    if [ -n "$net" ]; then
      out="$(zenity --forms --title "agent-bridge pair" --text "$msg" --add-entry=Code --add-combo="Let $peer in from" --combo-values="$from only|all of $net" --timeout 240 2>/dev/null)" || return 1
      c="${out%%|*}"; case $out in *"|all of "*) wide=1 ;; esac
    else c="$(zenity --entry --title "agent-bridge pair" --text "$msg" --timeout 240 2>/dev/null)" || return 1; fi
  elif [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && command -v kdialog >/dev/null 2>&1; then
    c="$(kdialog --title "agent-bridge pair" --inputbox "$msg" 2>/dev/null)" || return 1
    if [ -n "$net" ] && kdialog --title "agent-bridge pair" --yesno "Let $peer in from all of $net (its network) instead of $from only?" 2>/dev/null; then wide=1; fi
  else return 2; fi
  c="$(printf '%s' "$c" | tr -dc 0-9)"
  [[ $c =~ ^[0-9]{6}$ ]] || return 1
  printf '%s\n%s\n%s\n' "$c" "${from:--}" "$wide"
}
# This machine's code, for the owner to type on the OTHER machine (an agent session has no terminal to print it on): a
# window on this machine's desktop that stays until the pairing ends, since a notification is easily missed. Its text
# goes in on stdin, never on a command line, where any process of this user (an agent too) could read it. Linux
# without zenity gets a notification only (notify-send takes the text as an argument, for a moment).
show_code_window() { # <peer> <code, "123 456"> <seconds to show it>
  [ "${AGENT_BRIDGE_PAIR_NOTIFY:-}" != off ] || return 0
  local t="This machine ($self) shows code $2 for pairing with $1. Type it into agent-bridge's dialog on $1 (not on this machine)."
  if command -v osascript >/dev/null 2>&1; then
    printf 'display notification "Code %s: type it on %s." with title "agent-bridge pair"\n' "$2" "$1" | osascript - >/dev/null 2>&1 || true
    printf 'display dialog "%s" with title "agent-bridge pair" buttons {"OK"} default button "OK" giving up after %d\n' "$t" "$3" \
      | osascript - >/dev/null 2>&1 &
    CODE_PID=$!
  elif [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && command -v zenity >/dev/null 2>&1; then
    printf '%s\n' "$t" | zenity --text-info --title "agent-bridge pair" --width 460 --height 160 --timeout "$3" >/dev/null 2>&1 &
    CODE_PID=$!
  elif [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && command -v notify-send >/dev/null 2>&1; then
    notify-send -u critical "agent-bridge pair" "Code $2: type it on $1." >/dev/null 2>&1 || true
  else   # no desktop: agent-bridge pair --confirm shows it, on a terminal only (the folder is the owner's alone)
    (umask 077; printf '%s\n' "$2" > "$state_dir/code"); return 1
  fi
}
st() { { echo "phase=$1"; shift; (( $# == 0 )) || printf '%s\n' "$@"; } > "$st_file.tmp" && mv -f "$st_file.tmp" "$st_file"; }   # phase, then key=value lines
# This side stops after it committed and before it applied: "<self>_no" says so, so the other one needn't wait for its
# time to run out. It names this side's commitment, so one from another pairing doesn't count; it stops a pairing, as
# anything on the LAN already could, and never confirms one. (An older agent-bridge doesn't read it, and waits.)
tell_no() { # <why: no (the owner's answer) or stopped>
  [ -n "$TELL_C" ] && [ -z "$APPLIED" ] || return 0
  PUBS+=("$(ds_publish "${self}_no" "$PT" 22 v=1 "name=$self" "to=$TELL_TO" "c=$TELL_C" "why=$1" 2>/dev/null)") || true
  TELL_C=""; TELLING=1; OK_AT=$(date +%s)
}
check_no() { # <peer> <its commitment>: did it stop?
  local l w; l="$(latest "${1}_no")"
  [ -n "$l" ] && [ "$(ds_get "$l" to)" = "$self" ] && [ "$(ds_get "$l" c)" = "$2" ] || return 0
  TELL_C=""; w="stopped the pairing"; [ "$(ds_get "$l" why)" != no ] || w="answered no"
  if [ -n "$APPLIED" ]; then fail "$1 $w. This machine had said yes already and let it in: agent-bridge unpair $1 takes that back"
  else fail "$1 $w. Nothing was written"; fi
}
fail() {
  st failed "reason=$*"
  case $* in "not confirmed"*|"the code entered"*) tell_no no ;; *) tell_no stopped ;; esac
  if [ -n "$UI" ] && [ -t 2 ]; then ui_stopped "$*"; else say "pairing stopped: $*"; fi
  exit 1
}
check_cancel() { [ ! -e "$state_dir/cancel" ] || fail "cancelled"; }
latest() { ds_list "$RAW" | awk -F'\t' -v i="$1" '$1 == i' | tail -1; }   # the latest record of one instance

# For a code that doesn't match: whether the two machines run different agent-bridge versions (a newer one may compute
# the code differently), from the commitment the peer announced. Empty when they match
ver_hint() {
  local v; v="$(ds_get "$1" ab)"
  if [ -z "$v" ]; then [ -z "$my_ab" ] || printf ' (%s runs an agent-bridge older than this one, %s: run agent-bridge update there, then pair again)' "$peer" "$my_ab"
  elif [[ $v =~ ^[0-9]{1,4}(\.[0-9]{1,4}){1,3}$ ]] && [ "$v" != "$my_ab" ]; then printf ' (%s runs agent-bridge %s, this machine %s: run agent-bridge update on the older one, then pair again)' "$peer" "$v" "${my_ab:-?}"; fi
}
pair_run() {
  local peer=$1 network=$2 accept=$3 timeout=$4 fleet_only=${5:-} deadline line c n fk="" fl=""
  trap pair_cleanup EXIT
  trap 'tell_no stopped; [ -z "$UI" ] || ui_stopped cancelled; exit 1' INT TERM
  # What would stop the pairing goes through fail: the reason lands in the state file (pair --bg, pair --status say it)
  if fk="$(fleet_hex)"; then fl="$(fleet_id "$fk")"; else fk=""; [ -z "$fleet_only" ] || fail "no fleet key here (agent-bridge fleet join)"; fi
  deadline=$(( $(date +%s) + timeout ))
  local why; why="$(ds_backend 2>&1 >/dev/null)" || fail "${why:-no way to find other machines on the LAN (mDNS)}"
  command -v ssh-keygen >/dev/null || fail "ssh-keygen is needed (OpenSSH)"
  local ips; ips="$(my_ips)"; [ -n "$ips" ] && valid_list valid_ipv4 "$ips" || fail "this machine has no LAN IPv4 address"
  [[ $my_user =~ ^[A-Za-z0-9._-]{1,64}$ ]] || fail "this user name ($my_user) can't be used for pairing (letters, digits, . _ - only)"
  local hk=-
  if [ -n "$accept" ]; then
    if [ ! -r "$host_key_file" ] && [ "${AGENT_BRIDGE_PAIR_SSHD:-}" != skip ]; then
      # The host keys only (part of what both sides commit to): nothing is turned on or opened before the code
      local kg=/usr/bin/ssh-keygen; [ -x "$kg" ] || kg="$(command -v ssh-keygen)"
      if is_tty && [ -z "${PAIR_BG:-}" ]; then
        say "this machine has no SSH host key yet: making them (sudo ssh-keygen -A)"
        sudo "$kg" -A >/dev/null || fail "couldn't make the host keys"
      elif can_ask_admin; then
        st preparing "self=$self" "waiting=the owner's password, for this machine's SSH host keys (ssh-keygen -A)"
        admin_dialog "agent-bridge pair: make this machine's SSH host keys (ssh-keygen -A), so it can pair. Nothing is turned on or opened to the network." "$kg" -A 2>/dev/null || true
      fi
    fi
    [ -r "$host_key_file" ] || fail "no SSH host key here ($host_key_file): run 'sudo ssh-keygen -A' first, or pair with --no-accept (this machine then only connects out)"
    hk="$(awk '{ print $2; exit }' "$host_key_file")"; valid_key "$hk" || fail "$host_key_file isn't an ssh-ed25519 public key"
  fi

  RAW="$(mktemp "${TMPDIR:-/tmp}/ab-pair.XXXXXX")"
  if [ -n "${PAIR_RELAY_HOST:-}" ]; then relay_loop </dev/null >/dev/null 2>&1 & RELAY_PID=$!; fi   # (pair --host: the records travel over SSH)
  WATCH="$(ds_watch "$PT" "$RAW")" || fail "couldn't watch the LAN for other machines (mDNS)"
  PUBS+=("$(ds_publish "$self" "$PT" 22 v=1 "name=$self" "os=$my_os" "host=$my_host" ${fl:+"fl=$fl"} ${peer:+"want=$peer"})") || fail "couldn't announce this machine on the LAN (mDNS)"
  st looking "self=$self"
  if [ -n "$UI" ]; then
    ui_head "Pair two machines" "this one is $self$(ui_dot)$ips"
    printf '  %s\n\n' "Now run this on the other machine:"
    ui_cmd "agent-bridge pair" ""; echo
    ui_step 1 now "Waiting for the other machine"
  else echo "Pairing as $self ($my_os, $my_user@$my_host, $ips). Run 'agent-bridge pair' on the other machine now."; fi

  # 1. The other machine: the one named, or the only one pairing (waiting a moment in case a second one shows up)
  local cands since=0
  while :; do
    check_cancel; (( $(date +%s) < deadline )) || fail "no other machine started pairing within ${timeout}s"
    cands="$(ds_list "$RAW" | awk -F'\t' -v s="$self" '$1 !~ /_/ && $1 != s { print $1 }')"
    if [ -n "$peer" ]; then grep -qx "$peer" <<< "$cands" && break
    else
      local nc; nc="$(grep -c . <<< "$cands")"
      if [ "$nc" = 1 ]; then (( since )) || since=$(date +%s); (( $(date +%s) - since >= 3 )) && { peer="$cands"; break; }
      elif (( nc > 1 )); then
        if is_tty && [ -z "${PAIR_BG:-}" ]; then
          if [ -n "$UI" ]; then
            ui_clear; ui_q "More than one machine is pairing. Which one?"; while IFS= read -r c; do printf '      %s\n' "$(ui_c 36 "$c")"; done <<< "$cands"
            printf '\n    Its name: ' > /dev/tty
          else echo "Machines pairing now: $(paste -sd' ' - <<< "$cands")"; printf 'Pair with which one? ' > /dev/tty; fi
          read -r peer < /dev/tty
          grep -qx "$peer" <<< "$cands" || fail "'$peer' isn't one of them"; break
        fi
        fail "more than one machine is pairing ($(paste -sd, - <<< "$cands")): run agent-bridge pair <name>"
      else since=0; fi
    fi
    sleep 1; ui_tick "$deadline"
  done
  valid_name "$peer" || fail "the other machine's name isn't usable: '$peer'"
  case "$peer-" in "$self-"*) fail "'$peer' starts with this machine's name and a dash: job folders could collide; rename one (\"self\")" ;; esac
  case "$self-" in "$peer-"*) fail "this machine's name starts with '$peer' and a dash: job folders could collide; rename one (\"self\")" ;; esac
  for n in $("$jq" -r '(.peers // {}) | keys[]' <<< "$CFG"); do
    [ "$n" = "$peer" ] && continue
    case "$peer-" in "$n-"*) fail "'$peer' starts with '$n-', a peer already here: job folders could collide" ;; esac
    case "$n-" in "$peer-"*) fail "'$n', a peer already here, starts with '$peer-': job folders could collide" ;; esac
  done
  if [ -n "$UI" ]; then ui_step 1 "done" "Found $peer"; ui_step 2 now "Exchanging public keys with $peer"; else echo "Found $peer."; fi
  st found "peer=$peer"

  # 2. This side's key for that peer, and the commitment
  local kf; kf="$(key_file "$peer")"
  mkdir -p "$ssh_dir"; chmod 700 "$ssh_dir"
  if [ ! -f "$kf" ]; then ssh-keygen -q -t ed25519 -N '' -C "agent-bridge $self to $peer" -f "$kf" || fail "ssh-keygen failed"; NEW_KEY="$kf"; fi
  local ck; ck="$(awk '{ print $2 }' "$kf.pub")"; valid_key "$ck" || fail "$kf.pub isn't an ssh-ed25519 key"
  local nonce; nonce="$(rand_hex 16)"
  local tier=full; [ -z "$MESSAGES_ONLY" ] || tier=messages; [ "$hk" != - ] || tier=none
  local mine; mine="$(side_str "$self" "$my_os" "$my_user" "$my_host" "$ips" "$hk" "$ck" "$tier" "$nonce")"
  local my_c; my_c="$(commit_of "$mine")"
  PUBS+=("$(ds_publish "${self}_c" "$PT" 22 v=1 "name=$self" "to=$peer" "os=$my_os" "user=$my_user" "host=$my_host" "ip=$ips" "hk=$hk" "ck=$ck" "tr=$tier" "c=$my_c" ${my_ab:+"ab=$my_ab"} ${fl:+"fl=$fl"})")
  [ -n "${PUBS[${#PUBS[@]}-1]}" ] || fail "couldn't announce this machine on the LAN (the line above says why)"

  TELL_C="$my_c"; TELL_TO="$peer"

  local pc_line p_os p_user p_host p_ip p_hk p_ck p_c
  while :; do
    check_cancel; (( $(date +%s) < deadline )) || fail "$peer didn't get as far as committing"
    pc_line="$(latest "${peer}_c")"
    [ -n "$pc_line" ] && [ "$(ds_get "$pc_line" to)" = "$self" ] && [ "$(ds_get "$pc_line" name)" = "$peer" ] && break
    sleep 1; ui_tick "$deadline"
  done
  p_os="$(ds_get "$pc_line" os)"; p_user="$(ds_get "$pc_line" user)"; p_host="$(ds_get "$pc_line" host)"; p_ip="$(ds_get "$pc_line" ip)"
  p_hk="$(ds_get "$pc_line" hk)"; p_ck="$(ds_get "$pc_line" ck)"; p_c="$(ds_get "$pc_line" c)"; p_tr="$(ds_get "$pc_line" tr)"
  case $p_os in macos|linux|windows) ;; *) fail "$peer's announcement has no usable os" ;; esac
  [[ $p_user =~ ^[A-Za-z0-9._-]{1,64}$ ]] || fail "$peer's announcement has no usable user"
  [[ $p_host =~ ^[A-Za-z0-9][A-Za-z0-9.-]{0,252}$ ]] || fail "$peer's announcement has no usable host name"
  valid_list valid_ipv4 "$p_ip" || fail "$peer's announcement has no usable addresses"
  { [ "$p_hk" = - ] || valid_key "$p_hk"; } || fail "$peer's announcement has no usable host key"
  valid_key "$p_ck" || fail "$peer's announcement has no usable client key"
  [[ $p_c =~ ^[0-9a-f]{64}$ ]] || fail "$peer's announcement has no usable commitment"
  [ "$p_hk" != - ] || [ "$hk" != - ] || fail "neither side accepts connections (both --no-accept): nothing to pair"

  # 3. Reveal, then check the other's reveal against the commitment seen first
  PUBS+=("$(ds_publish "${self}_r" "$PT" 22 v=1 "name=$self" "to=$peer" "c=$my_c" "n=$nonce")")
  [ -n "${PUBS[${#PUBS[@]}-1]}" ] || fail "couldn't announce this machine on the LAN (the line above says why)"
  local pr_line p_n
  while :; do
    check_cancel; check_no "$peer" "$p_c"; (( $(date +%s) < deadline )) || fail "$peer didn't reveal"
    [ "$(ds_get "$(latest "${peer}_c")" c)" = "$p_c" ] || fail "$peer's commitment changed (it restarted pairing): run pair again on both machines"
    pr_line="$(latest "${peer}_r")"
    if [ -n "$pr_line" ] && [ "$(ds_get "$pr_line" to)" = "$self" ]; then
      [ "$(ds_get "$pr_line" c)" = "$p_c" ] || fail "$peer's reveal belongs to another commitment: run pair again on both machines"
      break
    fi
    sleep 1; ui_tick "$deadline"
  done
  p_n="$(ds_get "$pr_line" n)"
  [[ $p_n =~ ^[0-9a-f]{32}$ ]] || fail "$peer's reveal has no usable nonce"
  case $p_tr in full|messages|none) ;; *) fail "$peer announces no tier (it runs an agent-bridge before 0.9, whose pairing differs: agent-bridge update there)" ;; esac
  local theirs; theirs="$(side_str "$peer" "$p_os" "$p_user" "$p_host" "$p_ip" "$p_hk" "$p_ck" "$p_tr" "$p_n")"
  [ "$(commit_of "$theirs")" = "$p_c" ] || fail "$peer's reveal doesn't match its commitment: something on the network is interfering. Nothing was written"

  # 4. The fleet key, when both hold the same one: each proves it with an HMAC over both sides; then no code is needed
  local fleet_ok="" p_fl; p_fl="$(ds_get "$pc_line" fl)"
  if [ -n "$fk" ] && [ "$p_fl" = "$fl" ]; then
    PUBS+=("$(ds_publish "${self}_m" "$PT" 22 v=1 "name=$self" "to=$peer" "mac=$(mac_of "$fk" "$self" "$mine" "$theirs")")")
    local pm_line mac_until=$(( $(date +%s) + 30 ))
    while :; do
      check_cancel
      pm_line="$(latest "${peer}_m")"
      [ -n "$pm_line" ] && [ "$(ds_get "$pm_line" to)" = "$self" ] && break
      (( $(date +%s) < mac_until )) || break
      sleep 1
    done
    if [ -n "$pm_line" ]; then
      [ "$(ds_get "$pm_line" mac)" = "$(mac_of "$fk" "$peer" "$mine" "$theirs")" ] \
        || { flog "pair $peer: REFUSED, its fleet proof is wrong"; fail "$peer announces this fleet ($fl) but its proof is wrong: it doesn't hold the key, or something is interfering. Nothing was written"; }
      fleet_ok=1
    fi
  fi
  [ -z "$fleet_only" ] || [ -n "$fleet_ok" ] || fail "$peer didn't prove it holds this fleet's key: pair with the code instead (agent-bridge pair $peer, on both)"

  # 5. The code
  local code; code="$(code_of "$mine" "$theirs")"
  [ -z "${AGENT_BRIDGE_FLEET_NET:-}" ] || valid_list valid_lan_cidr "$AGENT_BRIDGE_FLEET_NET" \
    || fail "AGENT_BRIDGE_FLEET_NET isn't a list of LAN networks or addresses: '$AGENT_BRIDGE_FLEET_NET'. Nothing was written"
  local from="${network:-${AGENT_BRIDGE_FLEET_NET:-}}"
  if [ -z "$from" ] && [ -n "$fleet_ok" ]; then
    from="$(cfg_fleet network)"   # (a file anyone with the account can edit: checked like the option and the variable)
    [ -z "$from" ] || valid_list valid_lan_cidr "$from" || fail "\"fleet\": {\"network\"} in $user_cfg isn't a list of LAN networks or addresses: '$from'. Nothing was written"
  fi
  from="${from:-$p_ip}"
  st code "peer=$peer" "peer_os=$p_os" "peer_user=$p_user" "peer_host=$p_host" "peer_addresses=$p_ip" \
    "peer_host_key=$( [ "$p_hk" = - ] && echo 'none (it only connects out)' || fp_of "$p_hk")" "accept_from=$( [ "$hk" = - ] && echo '-' || echo "$from")"
  if [ -n "$UI" ]; then
    ui_step 2 "done" "Exchanged public keys with $peer"
    ui_step 3 now "$( [ -n "$fleet_ok" ] && echo "Check the fleet key" || echo "Check the code")"
    local bl=("Pairing $self $(ui_arrow) $peer" "$(ui_os "$p_os")$(ui_dot)$p_user@$p_host$(ui_dot)$p_ip")
    [ "$p_hk" = - ] || bl+=("host key  $(fp_of "$p_hk")")
    [ "$hk" = - ] || bl+=("let in    $from")
    if [ -z "$fleet_ok" ] && is_tty; then bl+=("" "CODE   $(show_code "$code")"); ui_box "${bl[@]}" > /dev/tty; else ui_box "${bl[@]}"; fi
  else
    echo
    echo "  Pairing $self with $peer ($p_os, $p_user@$p_host, $p_ip)"
    [ "$p_hk" = - ] || echo "  $peer's host key: $(fp_of "$p_hk")"
    [ "$hk" = - ] || echo "  $peer will be let in here from: $from"
  fi
  # The code goes only where the owner, not an agent, reads it: this terminal, or a desktop notification
  if [ -z "$fleet_ok" ]; then
    if is_tty && [ -z "${PAIR_BG:-}" ]; then [ -n "$UI" ] || printf '\n  CODE:  %s\n\n' "$(show_code "$code")" > /dev/tty
    else
      if show_code_window "$peer" "$(show_code "$code")" $(( deadline - $(date +%s) )); then
        echo "This machine's code isn't printed here (an agent could read it): it's in a window on this machine's desktop,"
        echo "for the owner to type on $peer. agent-bridge pair --confirm asks the owner here for the code $peer shows"
      else
        echo "This machine's code isn't printed here (an agent could read it), and it has no desktop to show it on: the owner"
        echo "runs agent-bridge pair --confirm in a terminal here (an SSH login is fine), which shows it, then asks for the code $peer shows"
      fi
    fi
  fi
  local ok=""
  if [ -n "$fleet_ok" ]; then
    if [ -n "$UI" ]; then ui_step 3 "done" "Both machines hold fleet $fl's key: no code needed."; else echo "Both machines hold fleet $fl's key: no code needed."; fi
    flog "pair $peer ($p_os, $p_user@$p_host, $p_ip): fleet key verified, letting it in from $from"
  elif is_tty && [ -z "${PAIR_BG:-}" ]; then
    if [ -n "$UI" ]; then ui_q_code "$peer"; else printf 'Does %s show the same code? [y/N] ' "$peer"; fi > /dev/tty
    local ans; read -r ans < /dev/tty
    case $ans in y|Y|yes|YES) ok=1 ;; esac
    [ -n "$ok" ] || fail "not confirmed. Nothing was written"
    local net; net="$( [ "$hk" = - ] || wide_net "$p_ip" "$from")"
    if [ -n "$net" ]; then
      if [ -n "$UI" ]; then ui_q_net "$peer" "$from" "$net"; else printf 'Let %s in from %s only (Enter), or from all of %s, its network, if it moves between addresses there (w)? ' "$peer" "$from" "$net"; fi > /dev/tty
      read -r ans < /dev/tty; [ -z "$UI" ] || case $ans in [Yy]|[Yy][Ee][Ss]) ans=w ;; *) ans="" ;; esac; [ "$ans" != w ] || { from="$net"; [ -n "$UI" ] || echo "Letting $peer in from $from."; }
    fi
    [ -z "$UI" ] || { echo; ui_step 3 "done" "You confirmed the code"; export SUDO_PROMPT="  ? Your password on $self, so its SSH server lets $peer in: "; }
  else
    echo "Waiting for the owner: agent-bridge pair --confirm (the owner types the code $peer shows)"
    while :; do
      check_cancel; check_no "$peer" "$p_c"; (( $(date +%s) < deadline )) || fail "not confirmed within ${timeout}s. Nothing was written"
      if [ -s "$state_dir/confirm" ]; then
        local got shown want wide; got="$(head -1 "$state_dir/confirm" | tr -dc 0-9)"; shown="$(sed -n 's/^shown=//p' "$state_dir/confirm" | head -1)"
        wide="$(sed -n 's/^wide=//p' "$state_dir/confirm" | head -1)"; rm -f "$state_dir/confirm"
        [ "$got" = "$code" ] || fail "the code entered isn't this machine's: the two sides don't see the same thing. Nothing was written$(ver_hint "$pc_line")"
        want="$( [ "$hk" = - ] && echo - || echo "$from")"
        [ "$shown" = "$want" ] || fail "the owner was shown that $peer would be let in from '$shown', but this pairing lets it in from '$want' (the state file changed under the dialog). Nothing was written"
        if [ "$wide" = 1 ]; then   # the owner chose the peer's whole network: computed here again, from what it announced
          local net; net="$( [ "$hk" = - ] || wide_net "$p_ip" "$from")"
          [ -n "$net" ] || fail "the owner chose $peer's whole network, but this pairing can't offer one. Nothing was written"
          from="$net"; echo "The owner chose to let $peer in from $from."
        fi
        break
      fi
      sleep 1
    done
  fi

  # 6. Write this side's files (not when the other side said no while this one was being asked)
  check_no "$peer" "$p_c"
  st applying "peer=$peer"
  ui_step 4 now "Setting up this machine"
  APPLIED=1
  local sshd_line=""
  valid_key "$p_ck" && signer_set "$peer" "$p_ck"   # (its messages are signed with that key)
  if [ "$p_hk" != - ]; then
    kh_set "$peer" "$p_hk"; sc_set "$peer" "$p_user" "$p_host"
    cfg_set_peer "$peer" "$p_os" "$p_host" "$p_ip" "$( [ "$hk" != - ] && echo "bridge-$self")" "$ips"
    ui_line detail "Pinned $peer's host key as bridge-$peer, added 'Host bridge-$peer' to $(sc_file), and $peer to $user_cfg."
  fi
  if [ "$hk" != - ]; then
    ak_set "$peer" "$p_ck" "$from"
    ui_line detail "Let $peer's key in from $from$( [ -z "$MESSAGES_ONLY" ] || echo ", for messages only (it runs this machine's serve: no jobs, sync or run)") ($(ak_file))."
    sshd_line="$(sshd_allow "$from")"
    if [[ $sshd_line == "sshd: NOT updated"* || $sshd_line == *", but "* ]]; then ui_line warn "$sshd_line"; else ui_line detail "$sshd_line"; fi
  fi
  PUBS+=("$(ds_publish "${self}_ok" "$PT" 22 v=1 "name=$self" "to=$peer" "af=$( [ "$hk" = - ] && echo - || echo "$from")")"); OK_AT=$(date +%s)
  st applied "peer=$peer" "sshd=$sshd_line"

  # 7. The other side's confirmation, then a ping over the new link
  # The other side sends "_ok" only after its own owner confirmed there and answered its sudo or UAC prompt: wait for it
  # as long as the pairing itself may take, and two minutes more for that prompt
  local ok_line af wait_until=$(( deadline + 120 ))
  if [ -n "$UI" ]; then ui_wait "$( [ -n "$fleet_ok" ] && echo "Waiting for $peer to finish" || echo "Waiting for the yes on $peer")"
  elif [ -n "$fleet_ok" ]; then ui_line detail "Waiting for $peer to finish..."; else ui_line detail "Waiting for $peer's owner to confirm there too..."; fi
  while :; do
    check_cancel; check_no "$peer" "$p_c"
    ok_line="$(latest "${peer}_ok")"
    [ -n "$ok_line" ] && [ "$(ds_get "$ok_line" to)" = "$self" ] && break
    (( $(date +%s) < wait_until )) || { st "done" "peer=$peer" ${sshd_line:+"sshd=$sshd_line"} "link=unknown: $peer didn't confirm in time (agent-bridge $peer ping shows whether it did; else run pair again on both)"; if [ -n "$UI" ]; then ui_clear; ui_line warn "No yes from $peer in time"; ui_wrap 4 "This machine is set up, but $peer may not be (someone there answered no, or didn't answer). Run agent-bridge $peer ping to see, or agent-bridge pair again on both machines." 0; echo; else echo "$peer didn't confirm in time."; fi; return 0; }
    sleep 1; ui_tick "$wait_until"
  done
  [ -z "$UI" ] || ui_step 4 "done" "Set up here, and confirmed on $peer"
  af="$(ds_get "$ok_line" af)"
  if [ "$p_hk" != - ] && [ -n "$af" ] && [ "$af" != - ] && valid_list valid_cidr "$af"; then cfg_set_peer "$peer" "$p_os" "$p_host" "$p_ip" "$( [ "$hk" != - ] && echo "bridge-$self")" "$af"; fi
  if [ "$p_hk" = - ]; then st "done" "peer=$peer" ${sshd_line:+"sshd=$sshd_line"} "link=$peer connects to this machine; this machine doesn't connect to it (it paired with --no-accept)"; ui_line ok "Paired: $peer can now reach $self."; return 0; fi
  if [ "${AGENT_BRIDGE_PAIR_PING:-}" = skip ]; then st "done" "peer=$peer" ${sshd_line:+"sshd=$sshd_line"} "link=not checked"; ui_line ok "Paired with $peer."; return 0; fi
  local rc=1 out="" _t; ui_wait "Testing the link to $peer"
  for _ in $(seq 1 12); do
    out="$(AGENT_BRIDGE_DISCOVERY=off "$plugin/bin/agent-bridge" "$peer" ping 2>&1)" && { rc=0; break; }
    for _t in 1 2 3 4 5; do sleep 1; ui_tick; done
  done
  ui_clear
  # The ping goes this way only: when this machine's sshd wasn't updated, the other one can't come back in
  if (( rc == 0 )) && [[ "$sshd_line" == "sshd: NOT updated"* ]]; then
    st "done" "peer=$peer" "sshd=$sshd_line" "link=one way: this machine reaches $peer, $peer can't reach this machine until its sshd lets it in" "ping=$(tail -1 <<< "$out")"
    ui_line err "Half paired: this machine reaches $peer ($(tail -1 <<< "$out")), but $peer can't reach this machine yet."
    ui_line detail "To finish: ${sshd_line#sshd: NOT updated. }"
    return 1
  elif (( rc == 0 )); then
    st "done" "peer=$peer" ${sshd_line:+"sshd=$sshd_line"} "link=up" "ping=$(tail -1 <<< "$out")"
    if [ -n "$UI" ]; then ui_paired "$peer"; return 0; fi
    echo "Paired, and the link works: $(tail -1 <<< "$out")"
    echo "Next, in a project: agent-bridge $peer doctor (its repo there is found by itself the first time)."
  else
    st "done" "peer=$peer" ${sshd_line:+"sshd=$sshd_line"} "link=down: $(tail -1 <<< "$out")"
    ui_line warn "Paired, but $peer doesn't answer over SSH yet: $(tail -1 <<< "$out")"
    ui_line detail "Check on $peer that its SSH server lets this machine in (its pair output says), then: agent-bridge $peer doctor"
  fi
}

# --- unpair ---
do_unpair() {
  local p="" yes=""
  while (( $# )); do case $1 in --yes|-y) yes=1; shift ;; -*) die "unpair <peer> [--yes]" ;; *) p="$1"; shift ;; esac; done
  valid_name "$p" || die "unpair <peer> [--yes]"
  if [ -n "$UI" ]; then ui_head "Unpair $p" "on this machine only"; ui_wrap 2 "$p will no longer be able to connect to this machine, and this machine forgets $p." 0; echo; fi
  { echo "This removes, on this machine only: the bridge-$p host-key pin, the 'Host bridge-$p' block, $p in $user_cfg, the"
  echo "authorized_keys line tagged '$(ak_tag "$p")', and the key $(key_file "$p"). sshd's allow list is left as it is."; } | if [ -n "$UI" ]; then ui_wrap 2 "$(paste -sd' ' -)"; else cat; fi
  if [ -z "$yes" ]; then
    is_tty || die "add --yes to remove them (the owner's decision)"
    if [ -n "$UI" ]; then echo; ui_q "Remove $p?"; ui_opt y "yes, remove it"; ui_opt n "no, keep it"; printf '\n    Type y or n: '; else printf 'Remove them? [y/N] '; fi > /dev/tty
    local ans; read -r ans < /dev/tty
    case $ans in y|Y|yes) ;; *) if [ -n "$UI" ]; then printf '\n  %s %s\n\n' "$(ui_g todo)" "Nothing was removed"; else echo "Nothing removed."; fi; exit 0 ;; esac
  fi
  kh_rm "$p"; sc_rm "$p"; ak_rm "$p"; cfg_rm_peer "$p"; signer_set "$p" ""
  rm -f "$(key_file "$p")" "$(key_file "$p").pub" "$cache_dir/$p.addr"
  if [ -n "$UI" ]; then echo; ui_line ok "$p is unpaired here"; echo; ui_wrap 2 "To finish, run this on $p too:" 0; echo; ui_cmd "agent-bridge unpair $self" ""; echo; return 0; fi
  echo "Unpaired $p here. Run 'agent-bridge unpair $self' on $p too."
}

# --- advertise ---
adv_dir="${XDG_DATA_HOME:-$HOME/.local/share}/agent-bridge/advertise"
adv_label=com.cruxbitlabs.agent-bridge.advertise
adv_plist="$HOME/Library/LaunchAgents/$adv_label.plist"
adv_unit="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/agent-bridge-advertise.service"
# The process that started this advertiser: the nearest ancestor that isn't agent-bridge itself (the agent's shell,
# not the wrapper in between, which may outlive it), "" when that's init or launchd
# ab_self_cmd: 0 when a command line runs agent-bridge itself (the wrapper, a client, pair.sh or pair.ps1, directly or
# as the script a shell or pwsh is given), not a shell running a command line that only mentions it (bash -c "...")
ab_self_cmd() {
  awk 'function ab(t) { return t ~ /(^|[\/\\])(agent-bridge(\.ps1|\.cmd)?|pair\.(sh|ps1))$/ }
    { if (ab($1)) exit 0
      n = split($1, x, /[\/\\]/); if (x[n] !~ /^((ba|z|da|k)?sh|pwsh)(\.exe)?$/) exit 1
      for (i = 2; i <= NF; i++) { t = tolower($i)
        if (t !~ /^-/) exit !ab($i)
        if (t == "-c" || t == "-command" || t == "-encodedcommand" || (x[n] !~ /pwsh/ && $i ~ /^-[a-zA-Z]*c[a-zA-Z]*$/)) exit 1
        if (t == "-executionpolicy" || t == "-windowstyle") i++ }
      exit 1 }'
}
adv_starter() {
  local p=$PPID
  while [ -n "$p" ] && [ "$p" -gt 1 ] && ps -o command= -p "$p" 2>/dev/null | ab_self_cmd; do
    p="$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')"
  done
  [ -n "$p" ] && [ "$p" -gt 1 ] && echo "$p"
}
do_advertise() {
  case "${1:-}" in
    --run)
      local hk=- ips pid="" last="" fk="" fl="" acc="" raw="" wp="" tick=0 line n tried=""
      [ -r "$host_key_file" ] && hk="$(awk '{ print $2; exit }' "$host_key_file")"
      valid_key "$hk" || hk=-
      # Fleet joins: with a fleet key and "fleet": {"accept": true}, answer a member's `pair --fleet` aimed at this machine
      if fk="$(fleet_hex)" && [ "$(cfg_fleet accept)" = true ] && [ "$hk" != - ]; then fl="$(fleet_id "$fk")"; acc=1
        raw="$(mktemp "${TMPDIR:-/tmp}/ab-adv.XXXXXX")"; wp="$(ds_watch "$PT" "$raw")"; flog "advertise: accepting fleet joins ($fl)"; fi
      trap '[ -z "$pid" ] || ds_unpublish "$pid"; [ -z "$wp" ] || ds_unpublish "$wp"; [ -z "$raw" ] || rm -f "$raw"; exit 0' INT TERM
      # Who it lives for. Run as a service (launchd, systemd, the owner's own startup) it stays up; started from an
      # agent session or a test it goes when that does (--keep: it stays), and any copy goes once its script is
      # deleted (a temp folder, a scratchpad): no advertiser outlives what started it, announcing for days
      local follow=""
      if [ "${2:-}" != --keep ]; then
        if [ -n "${AGENT_BRIDGE_ADVERTISE_PARENT:-}" ]; then follow="$AGENT_BRIDGE_ADVERTISE_PARENT"
        elif [ -n "${CLAUDECODE:-}${CODEX_SANDBOX:-}${GEMINI_CLI:-}" ]; then follow="$(adv_starter)"; fi
      fi
      while [ -z "$follow" ] || kill -0 "$follow" 2>/dev/null; do   # re-announce when this machine's addresses change
        [ -f "$src" ] || break
        if (( tick % 30 == 0 )); then
          # "fleet accept off" reaches a running advertiser here (turning it on takes a restart of advertise)
          CFG="$(cat "$user_cfg" 2>/dev/null || echo '{}')"
          if [ -n "$acc" ] && [ "$(cfg_fleet accept)" != true ]; then acc=""; last=""; flog "advertise: fleet accept is off now: no more joins"; fi
          ips="$(my_ips)"
          if [ "$ips" != "$last" ]; then
            [ -z "$pid" ] || ds_unpublish "$pid"
            pid=""; last="$ips"
            [ -n "$ips" ] && pid="$(ds_publish "$self" "$AT" 22 v=1 "name=$self" "os=$my_os" "host=$my_host" "ip=$ips" "hk=$hk" ${fl:+"fl=$fl"} ${acc:+"acc=1"})"
          fi
        fi
        if [ -n "$acc" ]; then
          while IFS= read -r line; do
            n="${line%%$'\t'*}"
            valid_name "$n" && [ "$n" != "$self" ] && [ "$(ds_get "$line" fl)" = "$fl" ] && [ "$(ds_get "$line" want)" = "$self" ] || continue
            CFG="$(cat "$user_cfg" 2>/dev/null || echo '{}')"
            [ "$(cfg_fleet accept)" = true ] || { acc=""; flog "advertise: $n asks to join, but fleet accept is off now: refused"; break; }
            "$jq" -e --arg p "$n" '.peers[$p]' <<< "$CFG" >/dev/null 2>&1 && continue   # paired already: the owner re-pairs by hand
            worker_alive && continue
            # One try per machine every 10 minutes: a stale or forged join request can't keep this loop busy
            case " $tried " in *" $n:"*) [ $(( $(date +%s) - $(printf '%s' "$tried" | tr ' ' '\n' | sed -n "s/^$n://p" | tail -1) )) -ge 600 ] || continue ;; esac
            tried="$(printf '%s' "$tried" | tr ' ' '\n' | grep -v "^$n:" | tr '\n' ' ') $n:$(date +%s)"
            flog "advertise: $n asks to join (fleet $fl)"
            if AGENT_BRIDGE_UNATTENDED=1 bash "$src" pair "$n" --fleet-only --timeout 120 >> "$fleet_log" 2>&1; then flog "advertise: paired with $n"; else flog "advertise: pairing with $n failed"; fi
          done < <(ds_list "$raw" | awk -F'\t' '$1 !~ /_/')
        fi
        # The browser's record of what it saw only grows: start it afresh every 10 minutes (it drops what's gone)
        if [ -n "$acc" ] && (( tick % 300 == 299 )); then ds_unpublish "$wp"; wp="$(ds_watch "$PT" "$raw")"; fi
        # A publisher that died (mDNSResponder restarted, say) is started again at the next address check
        if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then last=""; pid=""; tick=$(( (tick / 30 + 1) * 30 - 1 )); fi
        sleep 2; tick=$(( tick + 1 ))
      done
      flog "advertise: stopped (what started it is gone, or its script is)"
      [ -z "$pid" ] || ds_unpublish "$pid"; [ -z "$wp" ] || ds_unpublish "$wp"; [ -z "$raw" ] || rm -f "$raw"
      exit 0 ;;
    --install)
      ds_backend >/dev/null || exit 2
      # A copy of the plugin's scripts, so a plugin update (which moves its folder) doesn't break the running agent
      rm -rf "$adv_dir"; mkdir -p "$adv_dir"; cp -R "$plugin/bin" "$plugin/lib" "$plugin/setup" "$adv_dir/"
      if [ "$my_os" = macos ]; then
        mkdir -p "$(dirname "$adv_plist")"
        cat > "$adv_plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$adv_label</string>
  <key>ProgramArguments</key><array><string>/bin/bash</string><string>$adv_dir/lib/pair/pair.sh</string><string>advertise</string><string>--run</string></array>
  <key>EnvironmentVariables</key><dict><key>AGENT_BRIDGE_CONFIG</key><string>$user_cfg</string><key>PATH</key><string>/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin</string></dict>
  <key>RunAtLoad</key><true/><key>KeepAlive</key><true/>
</dict></plist>
EOF
        launchctl bootout "gui/$(id -u)/$adv_label" >/dev/null 2>&1 || true
        launchctl bootstrap "gui/$(id -u)" "$adv_plist" || die "launchctl couldn't load $adv_plist"
        echo "Advertising $self on the LAN from now on (launchd agent $adv_label). Stop: agent-bridge advertise --uninstall"
      else
        command -v systemctl >/dev/null 2>&1 || die "no systemd here: run 'agent-bridge advertise --run' from your own startup instead"
        mkdir -p "$(dirname "$adv_unit")"
        cat > "$adv_unit" <<EOF
[Unit]
Description=agent-bridge: announce this machine on the LAN (mDNS)
After=network-online.target

[Service]
Environment=AGENT_BRIDGE_CONFIG=$user_cfg
ExecStart=/bin/bash $adv_dir/lib/pair/pair.sh advertise --run
Restart=always
RestartSec=10

[Install]
WantedBy=default.target
EOF
        systemctl --user daemon-reload && systemctl --user enable --now agent-bridge-advertise.service || die "systemctl --user couldn't start it"
        echo "Advertising $self on the LAN from now on (systemd user unit agent-bridge-advertise). Stop: agent-bridge advertise --uninstall"
      fi
      echo "What it announces: name=$self os=$my_os host=$my_host, this machine's addresses and SSH host key (public). No project, path or user name." ;;
    --uninstall)
      if [ "$my_os" = macos ]; then launchctl bootout "gui/$(id -u)/$adv_label" >/dev/null 2>&1 || true; rm -f "$adv_plist"
      else systemctl --user disable --now agent-bridge-advertise.service >/dev/null 2>&1 || true; rm -f "$adv_unit"; fi
      rm -rf "$adv_dir"; echo "No longer advertising." ;;
    --status|"")
      if [ "$my_os" = macos ]; then
        if launchctl print "gui/$(id -u)/$adv_label" >/dev/null 2>&1; then echo "advertising: on (launchd $adv_label)"; else echo "advertising: off (agent-bridge advertise --install)"; fi
      else
        if systemctl --user is-active --quiet agent-bridge-advertise.service 2>/dev/null; then echo "advertising: on (systemd user unit)"; else echo "advertising: off (agent-bridge advertise --install)"; fi
      fi ;;
    *) die "advertise --install | --uninstall | --status | --run" ;;
  esac
}

# --- For the tests: the pairing arithmetic, so other implementations can be checked against it ---
do_selftest() { # commit <side> | code <side a> <side b> | mac <key hex> <signer> <side a> <side b>
  case "${1:-}" in commit) commit_of "$2"; echo ;; code) code_of "$2" "$3"; echo ;; mac) mac_of "$2" "$3" "$4" "$5"; echo ;; *) die "_crypto commit <side> | code <a> <b> | mac <key> <signer> <a> <b>" ;; esac
}

cmd="${1:-}"; shift || true
case $cmd in
  discover) do_discover "$@" ;;
  pair) do_pair "$@" ;;
  unpair) do_unpair "$@" ;;
  advertise) do_advertise "$@" ;;
  fleet) do_fleet "$@" ;;
  lookup) do_lookup "$@" ;;
  _crypto) do_selftest "$@" ;;
  _sshd_allows) if sshd_allows "${1:?}"; then echo allows; else echo "doesn't allow"; fi ;;   # (for the tests)
  _wide_net) wide_net "${1:?}" "$1"; echo ;;   # (for the tests: the whole network offered for a peer at these addresses)
  *) die "pair.sh: discover | pair | unpair | advertise" ;;
esac
