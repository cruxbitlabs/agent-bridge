#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge, with no command, in a terminal: who this machine is, who it's paired with, and what to type next
# (macOS/Linux; welcome.ps1 is the Windows twin). It reads peers.json and nothing else: no network, so it's instant,
# and it doesn't say whether a peer is up (agent-bridge peers does).
set -uo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/ui.sh"
jq="$(command -v jq || true)"; [ -n "$jq" ] || { [ -x /usr/bin/jq ] && jq=/usr/bin/jq; } || true
user_cfg="${AGENT_BRIDGE_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/agent-bridge/peers.json}"
os_name() { case $1 in macos|Darwin) echo macOS ;; linux|Linux) echo Linux ;; windows) echo Windows ;; *) echo "?" ;; esac; }

self=""; def=""; peers=""; note=""
if [ -z "$jq" ]; then note="jq is needed (macOS 15+ ships /usr/bin/jq; on Linux install it with your package manager)"
elif [ -f "$user_cfg" ]; then
  if "$jq" -e 'type == "object" and ((.peers // {}) | type == "object")' "$user_cfg" > /dev/null 2>&1; then
    self="$("$jq" -r '.self // empty' "$user_cfg")"; def="$("$jq" -r '.default_peer // empty' "$user_cfg")"
    peers="$("$jq" -r '(.peers // {}) | to_entries[] | select(.key | test("^[a-z0-9][a-z0-9-]*$")) | "\(.key) \((.value | if type == "object" then .os else null end) // "-")"' "$user_cfg")"
  else note="$user_cfg isn't valid: check it with: jq . '$user_cfg'"; fi
fi
self="${AGENT_BRIDGE_SELF:-$self}"
[ -n "$self" ] || self="$(hostname -s 2>/dev/null | tr 'A-Z' 'a-z' | tr -c 'a-z0-9-\n' '-' | sed 's/^-*//' | cut -c1-24)"

row() { printf '  %s  %s\n' "$(ui_c 2 "$(printf '%-12s' "$1")")" "$2"; }
cmd() { printf '    %s  %s\n' "$(ui_c 36 "$(printf '%-26s' "$1")")" "$2"; }

# The logo (logo.ans, 79 columns: both clients print that one file), where it fits and can be drawn; else the name
cols="$({ stty size < /dev/tty; } 2>/dev/null | cut -d' ' -f2)"; [[ $cols =~ ^[1-9][0-9]{0,4}$ ]] || cols=80
echo
if [ -n "$UU" ] && (( cols >= 79 )); then
  if [ -n "$UC" ]; then cat "$(dirname "${BASH_SOURCE[0]}")/logo.ans"; else sed $'s/\033\\[[0-9;]*m//g' "$(dirname "${BASH_SOURCE[0]}")/logo.ans"; fi
  echo
else printf '  %s %s\n' "$(ui_c '1;36' "$(ui_arrow)")" "$(ui_c 1 agent-bridge)"; fi
printf '  %s  %s\n\n' "Your other machines, one command away." "$(ui_c 2 "${AB_VERSION:+v$AB_VERSION}")"
row "This machine" "$(ui_c 1 "$self")  $(ui_c 2 "$(os_name "$(uname -s)")")"
if [ -n "$peers" ]; then
  l="Paired with"
  while read -r n o; do
    d="$(os_name "$o")"; [ "$n" != "$def" ] || d="$d$(ui_dot)default"
    row "$l" "$(ui_c 1 "$n")  $(ui_c 2 "$d")"; l=""
  done <<< "$peers"
elif [ -z "$note" ]; then row "Paired with" "no machines yet"; fi

if [ -n "$note" ]; then echo; ui_line warn "$note"; fi
echo
if [ -n "$peers" ]; then
  printf '  %s\n' "$(ui_c 1 "What next")"
  cmd "agent-bridge peers" "see which machines are up"
  cmd "agent-bridge monitor" "watch every machine, agent and job"
  cmd "agent-bridge pair" "add another machine"
elif [ -z "$note" ]; then
  printf '  %s\n' "$(ui_c 1 "Connect your first machine")"
  cmd "agent-bridge pair --check" "see if this machine is ready"
  cmd "agent-bridge pair" "run it on both machines, then compare the code"
fi
cmd "agent-bridge help" "every command"
echo
