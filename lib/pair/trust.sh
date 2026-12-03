#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge's one-way trust, kept by itself (macOS, Linux): bash trust.sh [--quiet]
#
# Done messages need no way back (watch takes them from the peer's outbox), so a peer that only ever *receives* work
# from this machine needs no key here. Each machine tidies only its own authorized_keys, from what it saw itself:
#
#   started-on/<peer>   this machine started work there (job, sync, run, checkout): written by the client
#   used-by/<peer>      that peer started work here: written by the peer side when such an operation ran here
#
# A peer's line here ("... agent-bridge <peer> to <this machine>") goes when this machine starts work there and that
# peer has never started any here. Nothing goes on a guess: with no evidence, or with work going both ways, the line
# stays. What the peer can still do afterwards: leave messages for this machine's agents (this machine's watch takes
# them from its outbox). A new pairing grants the key again; the next tidy takes it out again only if, by then, the
# peer still hasn't started any work here. Run by `agent-bridge update` and, quietly, at each session's start.
set -o pipefail
quiet=""; [ "${1:-}" != --quiet ] || quiet=1
state="${XDG_STATE_HOME:-$HOME/.local/state}/agent-bridge"
cfg="${AGENT_BRIDGE_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/agent-bridge/peers.json}"
ak="${AGENT_BRIDGE_SSH_DIR:-$HOME/.ssh}/authorized_keys"
[ -d "$state/started-on" ] && [ -f "$ak" ] || exit 0
jq="$(command -v jq || echo /usr/bin/jq)"; [ -x "$jq" ] || exit 0
self="$("$jq" -r '.self // empty' "$cfg" 2>/dev/null)"
[[ $self =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || exit 0
log() { printf '%s %s\n' "$(date +%s)" "$*" >> "$state/trust.log" 2>/dev/null; [ -n "$quiet" ] || echo "$*"; }
for f in "$state"/started-on/*; do
  [ -f "$f" ] || continue
  p="${f##*/}"; [[ $p =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || continue
  [ ! -e "$state/used-by/$p" ] || continue   # (work goes both ways: the key stays)
  tag=" agent-bridge $p to $self"
  grep -qF -- "$tag" "$ak" || continue
  t="$ak.agent-bridge-trust.$$"
  # (only lines agent-bridge wrote for that peer: an owner's own line for the same key stays)
  awk -v t="$tag" 'substr($0, length($0) - length(t) + 1) != t' "$ak" > "$t" && chmod 600 "$t" && mv -f "$t" "$ak" || { rm -f "$t"; continue; }
  log "one-way trust: $p can no longer log in here (this machine starts work on $p, and $p has started none here). Its messages still arrive: this machine's watch takes them from $p. Pairing again grants the key again."
done
exit 0
