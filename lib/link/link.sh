#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge link id | listen [--relay none|n0] [--port <udp>] [--to 127.0.0.1:<port>] | status
# The off-LAN path, experimental (docs/protocol.md, "Off the LAN"): ab-link (tools/ab-link) carries SSH's own bytes
# between machines dialled by key. SSH stays the trust layer; this only decides who may reach this machine's sshd.
#
#   link id       this machine's endpoint id (its key, ~/.config/agent-bridge/ab-link.key, is made on first use): the
#                 owner gives it to the other machine, as "via": {"ab_link": "<id>"} in that machine's entry here
#   link listen   in the foreground: lets in only the peers whose entry has "via": {"ab_link": ...}, to this machine's
#                 SSH port. sshd then sees them from 127.0.0.1, so their key's from= must allow 127.0.0.1 (the owner's
#                 choice: pairing doesn't do that yet)
#   link status   where ab-link is, this machine's id, and the peers that go through it
#
# ab-link is found as AGENT_BRIDGE_AB_LINK, else on PATH (build it with cargo build --release in tools/ab-link).
set -o pipefail
die() {   # (in a terminal, as lib/ui/ui.sh draws it; piped, the plain line)
  if [ -t 2 ] && [ "${TERM:-dumb}" != dumb ] && [ -r "${BASH_SOURCE[0]%/*}/../ui/ui.sh" ]; then { . "${BASH_SOURCE[0]%/*}/../ui/ui.sh"; ui_err "$*"; } >&2
  else echo "agent-bridge: $*" >&2; fi
  exit 2
}
jq="$(command -v jq)" || die "jq is needed"
cfg="${AGENT_BRIDGE_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/agent-bridge/peers.json}"
ablink="${AGENT_BRIDGE_AB_LINK:-$(command -v ab-link 2>/dev/null)}"
need_ablink() { [ -n "$ablink" ] && [ -x "$ablink" ] || die "ab-link isn't here: build it (cargo build --release in the plugin's tools/ab-link) and put it on PATH, or set AGENT_BRIDGE_AB_LINK to it"; }
# The peers that go through ab-link: "<peer> <endpoint id>" lines (an id is 64 hex digits; anything else is skipped)
via_peers() { "$jq" -r '(.peers // {}) | to_entries[] | select(.value.via.ab_link? | type == "string") | "\(.key) \(.value.via.ab_link)"' "$cfg" 2>/dev/null | grep -E '^[a-z0-9-]+ [0-9a-f]{64}$' || true; }

sub="${1:-status}"; shift || true
case $sub in
  id) need_ablink; exec "$ablink" id ;;
  listen)
    need_ablink
    relay=none port=47100 to=127.0.0.1:22
    while (( $# )); do case $1 in
      --relay) relay="${2:-}"; shift 2 ;; --port) port="${2:-}"; shift 2 ;; --to) to="${2:-}"; shift 2 ;;
      *) die "link listen [--relay none|n0] [--port <udp>] [--to 127.0.0.1:<port>]" ;; esac; done
    case $relay in none|n0) ;; *) die "--relay is none (direct only, no outside service) or n0 (n0's public relays and lookup: they see ids, addresses and timing)" ;; esac
    [[ $port =~ ^[0-9]{1,5}$ ]] && (( port > 0 && port < 65536 )) || die "--port is a UDP port"
    [[ $to =~ ^(127\.0\.0\.1|\[::1\]):[0-9]{1,5}$ ]] || die "--to is this machine's own SSH port (127.0.0.1:<port>)"
    ids="$(via_peers | awk '{ print $2 }' | paste -sd, -)"
    [ -n "$ids" ] || die "no peer in $cfg has \"via\": {\"ab_link\": \"<its endpoint id>\"}: nobody would be let in"
    echo "agent-bridge: letting in $(via_peers | awk '{ print $1 }' | paste -sd' ' -) through ab-link (UDP $port, relay $relay), to $to" >&2
    exec "$ablink" listen --allow "$ids" --relay "$relay" --port "$port" --to "$to" ;;
  status)
    if [ -n "$ablink" ] && [ -x "$ablink" ]; then echo "ab-link: $ablink"; echo "this machine: $("$ablink" id 2>/dev/null)"
    else echo "ab-link: not here (cargo build --release in tools/ab-link; AGENT_BRIDGE_AB_LINK or PATH)"; fi
    n="$(via_peers)"; if [ -n "$n" ]; then echo "peers through ab-link:"; printf '%s\n' "$n" | sed 's/^/  /'; else echo "no peer goes through ab-link"; fi ;;
  *) die "link id | listen [--relay none|n0] [--port <udp>] [--to 127.0.0.1:<port>] | status" ;;
esac
