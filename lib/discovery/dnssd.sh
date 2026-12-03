# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge: LAN discovery over mDNS/DNS-SD for macOS and Linux (sourced by lib/pair/pair.sh; bash 3.2+).
#
# No new port: the services advertised are the machine's SSH port, and the TXT record carries only the machine's
# agent-bridge name, OS, user, mDNS host name, LAN addresses and public keys (never a project, path or secret).
#
# Backends, picked in this order unless AGENT_BRIDGE_DISCOVERY names one:
#   dns-sd  macOS (mDNSResponder), no root needed
#   avahi   Linux (avahi-publish, avahi-browse from avahi-utils)
#   pwsh    lib/discovery/mdns.ps1, a small mDNS responder and browser in PowerShell 7 (any OS with pwsh)
#   dir:<path>  a folder standing in for the network (tests): publishing writes a file there, browsing reads them
#   off     no discovery (pairing and discover refuse; address following skips the LAN step)
#
#   ds_backend                                  the backend's name, or nothing (and a reason on stderr)
#   ds_publish <instance> <type> <port> <k=v>... start advertising in the background; prints its pid
#   ds_unpublish <pid>                          stop it (the backend sends the goodbye)
#   ds_watch <type> <raw file>                  start a browser in the background that appends to <raw file>;
#                                               prints its pid
#   ds_list <raw file>                          one line per instance seen so far, its latest record:
#                                               <instance> TAB <host> TAB <port> TAB <k=v k=v ...>
# TXT values are restricted to [A-Za-z0-9+/=.,:_@-] (no spaces), so a line splits without quoting.

DS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

ds_backend() {
  local b="${AGENT_BRIDGE_DISCOVERY:-}"
  case $b in
    dir:*) printf '%s' "$b"; return 0 ;;
    dns-sd|avahi|pwsh) printf '%s' "$b"; return 0 ;;
    off) echo "discovery is off here (AGENT_BRIDGE_DISCOVERY=off)" >&2; return 1 ;;
    "") ;;
    *) echo "AGENT_BRIDGE_DISCOVERY is dns-sd, avahi, pwsh or dir:<path> (has '$b')" >&2; return 1 ;;
  esac
  if command -v dns-sd >/dev/null 2>&1; then echo dns-sd
  elif command -v avahi-publish >/dev/null 2>&1 && command -v avahi-browse >/dev/null 2>&1; then echo avahi
  elif command -v pwsh >/dev/null 2>&1; then echo pwsh
  else echo "no mDNS tool: install avahi-utils (Linux: apt install avahi-utils, dnf install avahi-tools) or PowerShell 7" >&2; return 1; fi
}

ds_txt_ok() { [[ ${1:-} =~ ^[a-z]{1,8}=[A-Za-z0-9+/=.,:_@-]{0,240}$ ]]; }

# A killed agent-bridge (kill -9, a closed terminal) can't stop what it started: this ends the announcer or browser
# $1 once the agent-bridge process that started it ($$) is gone, and ends itself when $1 is gone
ds_follow() { ( p=$$ c=$1; while kill -0 "$p" 2>/dev/null && kill -0 "$c" 2>/dev/null; do sleep 5; done; kill "$c" 2>/dev/null ) </dev/null >/dev/null 2>&1 & }

ds_publish() {
  local inst=$1 type=$2 port=$3 b t c; shift 3
  for t in "$@"; do ds_txt_ok "$t" || { echo "not a valid TXT entry: '$t'" >&2; return 2; }; done
  b="$(ds_backend)" || return 1
  case $b in
    dir:*)
      local d="${b#dir:}/$type" f
      mkdir -p "$d" || return 1
      f="$d/$inst"
      printf '%s\t%s\t%s\t%s\n' "$inst" "${DS_HOST:-$(ds_host)}" "$port" "$*" > "$f.tmp" && mv -f "$f.tmp" "$f"
      # A process that holds the record, like the real backends: killing it withdraws the record
      ( trap 'rm -f "$f"; exit 0' TERM INT; while [ -f "$f" ]; do sleep 1; done ) </dev/null >/dev/null 2>&1 &
      echo $! ;;
    dns-sd) dns-sd -R "$inst" "$type" local "$port" "$@" </dev/null >/dev/null 2>&1 & c=$!; ds_follow "$c"; echo "$c" ;;
    avahi) avahi-publish -s "$inst" "$type" "$port" "$@" </dev/null >/dev/null 2>&1 & c=$!; ds_follow "$c"; echo "$c" ;;
    pwsh)
      local txt; txt="$(IFS='|'; printf '%s' "$*")"   # | can't be in an entry; values may hold commas
      pwsh -NoProfile -NonInteractive -File "$DS_DIR/mdns.ps1" -Announce -Instance "$inst" -Type "$type" -Port "$port" -Txt "$txt" -Parent "$$" </dev/null >/dev/null 2>&1 &
      echo $! ;;
  esac
}

ds_unpublish() {
  [ -n "${1:-}" ] || return 0
  kill -TERM "$1" 2>/dev/null || true
  wait "$1" 2>/dev/null || true
}

ds_watch() {
  local type=$1 raw=$2 b c
  b="$(ds_backend)" || return 1
  : > "$raw"
  case $b in
    dir:*)
      local d="${b#dir:}/$type"
      mkdir -p "$d"
      ( trap 'exit 0' TERM INT
        while :; do for f in "$d"/*; do case $f in *.tmp) continue ;; esac; [ -f "$f" ] && cat "$f"; done > "$raw.new" 2>/dev/null
          mv -f "$raw.new" "$raw"; sleep 1; done ) </dev/null >/dev/null 2>&1 &
      echo $! ;;
    dns-sd) dns-sd -Z "$type" local </dev/null > "$raw" 2>/dev/null & c=$!; ds_follow "$c"; echo "$c" ;;
    avahi) avahi-browse -rp "$type" </dev/null > "$raw" 2>/dev/null & c=$!; ds_follow "$c"; echo "$c" ;;
    pwsh) pwsh -NoProfile -NonInteractive -File "$DS_DIR/mdns.ps1" -Browse -Type "$type" -Parent "$$" </dev/null > "$raw" 2>/dev/null & echo $! ;;
  esac
}

# The raw browser output, as "<instance> TAB <host> TAB <port> TAB <txt>" lines: the last record of each instance.
# Records whose TXT entries aren't all valid are dropped (nothing from the network is trusted to be well formed).
ds_list() {
  local raw=$1 b
  b="$(ds_backend)" || return 1
  [ -f "$raw" ] || return 0
  case $b in
    dir:*|pwsh) cat "$raw" ;;
    # dns-sd -Z prints zone-file lines: "<inst>._t._tcp SRV 0 0 <port> <host>." and "<inst>._t._tcp TXT "k=v" ..."
    dns-sd) awk '
      $2 == "SRV" { i = $1; sub(/\._[^.]*\._(tcp|udp)$/, "", i); h = $6; sub(/\.$/, "", h); host[i] = h; port[i] = $5 }
      $2 == "TXT" { i = $1; sub(/\._[^.]*\._(tcp|udp)$/, "", i); t = $0; sub(/^[^"]*/, "", t); gsub(/" "/, " ", t); gsub(/"/, "", t)
                    if (i in host) printf "%s\t%s\t%s\t%s\n", i, host[i], port[i], t }' "$raw" ;;
    # avahi-browse -rp: "=;<if>;IPv4;<inst>;<type>;local;<host>;<addr>;<port>;"k=v" "k=v""
    avahi) awk -F';' '$1 == "=" && $3 == "IPv4" { t = $10; for (k = 11; k <= NF; k++) t = t ";" $k; gsub(/" "/, " ", t); gsub(/"/, "", t)
                    printf "%s\t%s\t%s\t%s\n", $4, $7, $9, t }' "$raw" ;;
  esac | awk -F'\t' 'NF == 4 && $1 ~ /^[a-z0-9][a-z0-9_-]*$/ {
      n = split($4, kv, " "); ok = 1
      for (k = 1; k <= n; k++) if (kv[k] !~ /^[a-z]+=[A-Za-z0-9+\/=.,:_@-]*$/) ok = 0
      if (ok) { last[$1] = $0; if (!($1 in seen)) { seen[$1] = 1; order[++m] = $1 } } }
    END { for (k = 1; k <= m; k++) print last[order[k]] }'
}

# One TXT value from a ds_list line: ds_get <line> <key>
ds_get() { printf '%s\n' "$1" | awk -F'\t' -v k="$2" '{ n = split($4, kv, " "); for (i = 1; i <= n; i++) if (index(kv[i], k "=") == 1) { print substr(kv[i], length(k) + 2); exit } }'; }

# This machine's mDNS host name (what other machines reach it as)
ds_host() {
  local h=""
  if [ "$(uname -s)" = Darwin ]; then h="$(scutil --get LocalHostName 2>/dev/null)"; fi
  [ -n "$h" ] || h="$(hostname -s 2>/dev/null || hostname)"
  printf '%s.local' "$h"
}
