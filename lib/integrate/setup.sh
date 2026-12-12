# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge setup and uninstall (macOS/Linux; the Windows twin is setup.ps1).
#
#   agent-bridge setup [--yes]              for each agent CLI on this machine, ask once whether to wire agent-bridge in
#   agent-bridge setup --status             what's here, what you answered, what's wired, which copy the command runs
#   agent-bridge setup --forget <cli>       ask about <cli> again next time
#   agent-bridge uninstall [--yes] [--dry-run] [--purge]
#
# The CLIs: Claude Code (the plugin, through `claude plugin`), and Codex, Gemini CLI, Grok Build and Antigravity
# (through `agent-bridge integrate`, which prints every file it changes). The answers are kept in
# ~/.config/agent-bridge/setup.json ({"codex": "yes"|"no", ...}): setup asks only about a CLI it hasn't asked about.
# With no terminal to ask on, it wires nothing and says so (--yes wires every CLI found, without asking).
#
# uninstall takes back what setup, install-cli and install.sh put in place: each CLI's wiring, the command and its PATH
# line, and the releases install.sh keeps. It leaves your configuration, keys, mail and pairings, unless --purge, which
# lists them first (and stops while you still have peers: unpair them first, so no key of theirs stays trusted here).
# A Claude Code plugin or a Homebrew install is removed by Claude Code or brew: it says how.
set -eo pipefail
here_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"; plugin="$(cd "$here_dir/../.." && pwd -P)"
die() {   # (in a terminal, as lib/ui/ui.sh draws it; piped, the plain line)
  if [ -t 2 ] && [ "${TERM:-dumb}" != dumb ] && [ -r "${plugin:-}/lib/ui/ui.sh" ]; then { . "$plugin/lib/ui/ui.sh"; ui_err "$*"; } >&2
  else echo "agent-bridge: $*" >&2; fi
  exit 2
}
. "$plugin/lib/ui/ui.sh"; [ -t 2 ] || UI=""   # how setup looks in a terminal (ui_*); piped, the plain lines
what="${1:-}"; shift || true   # "setup" or "uninstall"
USAGE="setup [--yes] | setup --status | setup --forget <cli> | uninstall [--yes] [--dry-run] [--purge]"
mode=run; yes=""; purge=""; dry=""; forget=""
while (( $# )); do
  case $1 in
    --yes|-y) yes=1 ;; --status) mode=status ;; --dry-run) dry=1 ;; --purge) purge=1 ;;
    --forget) mode=forget; forget="${2:-}"; [ -n "$forget" ] || die "setup --forget <cli>"; shift ;;
    *) die "$USAGE" ;;
  esac; shift
done
command -v jq > /dev/null 2>&1 || die "setup needs jq (macOS: brew install jq; Debian/Ubuntu: sudo apt install jq)"

cfgdir="${XDG_CONFIG_HOME:-$HOME/.config}/agent-bridge"; sj="$cfgdir/setup.json"
datadir="${XDG_DATA_HOME:-$HOME/.local/share}/agent-bridge"
statedir="${XDG_STATE_HOME:-$HOME/.local/state}/agent-bridge"
cdir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
CLIS="claude codex gemini grok antigravity"
label() { case $1 in claude) echo "Claude Code" ;; codex) echo "Codex" ;; gemini) echo "Gemini CLI" ;; grok) echo "Grok Build" ;; antigravity) echo "Antigravity" ;; esac; }
bins_of() { case $1 in antigravity) echo "agy antigravity" ;; *) echo "$1" ;; esac; }
home_of() { case $1 in claude) echo "$cdir" ;; codex) echo "$HOME/.codex" ;; gemini) echo "$HOME/.gemini/settings.json" ;; grok) echo "$HOME/.grok" ;; antigravity) echo "$HOME/.gemini/config" ;; esac; }
version_of() { sed -n 's/.*"version" *: *"\([0-9][0-9.]*\)".*/\1/p' "$1/.claude-plugin/plugin.json" 2>/dev/null | head -1; }

# Where to look for the CLIs: this PATH, and on macOS a login shell's too (Homebrew's CLIs are only on that one)
# (AGENT_BRIDGE_SETUP_PATH: the only place to look, for the tests, which must never find this machine's real CLIs)
lpath="${AGENT_BRIDGE_SETUP_PATH:-$PATH}"
if [ -z "${AGENT_BRIDGE_SETUP_PATH:-}" ] && [ "$(uname -s)" = Darwin ]; then
  lp="$(zsh -lc 'printf %s "$PATH"' < /dev/null 2> /dev/null || true)"; [ -z "$lp" ] || lpath="$PATH:$lp"
fi
find_bin() { local b; for b in $(bins_of "$1"); do PATH="$lpath" command -v "$b" 2> /dev/null && return 0; done; return 1; }
found() { find_bin "$1" || { [ -e "$(home_of "$1")" ] && home_of "$1"; }; }

# The answers
ans_get() { [ -f "$sj" ] && jq -r --arg k "$1" 'if type == "object" then .[$k] // empty else empty end' "$sj" 2> /dev/null || true; }
ans_put() { # <cli> <yes|no|""> ("" forgets)
  mkdir -p "$cfgdir"; local t; t="$(mktemp "$cfgdir/.setup.XXXXXX")"
  { if [ -f "$sj" ] && jq -e 'type == "object"' "$sj" > /dev/null 2>&1; then cat "$sj"; else echo '{}'; fi; } |
    jq --arg k "$1" --arg v "$2" 'if $v == "" then del(.[$k]) else .[$k] = $v end' > "$t" && mv -f "$t" "$sj"
}

# Asking: on this terminal, or on /dev/tty when stdin is a pipe (curl | sh); AGENT_BRIDGE_SETUP_INPUT=- reads stdin
# (the tests). With no terminal at all, nothing is asked and nothing is wired.
tty_in=""
if [ "${AGENT_BRIDGE_SETUP_INPUT:-}" = - ] || [ -t 0 ]; then tty_in=/dev/stdin
elif { : < /dev/tty; } 2> /dev/null; then tty_in=/dev/tty; fi
ask() { # <question> [default y|n] -> 0 yes, 1 no, 2 nobody to ask
  [ -z "$yes" ] || return 0
  [ -n "$tty_in" ] || return 2
  local a def="${2:-y}"; if [ -n "$UI" ]; then ui_q "$1" >&2; printf '    %s ' "$(ui_c 2 "$( [ "$def" = y ] && echo "Type y or n (just Enter means yes):" || echo "Type y or n (just Enter means no):")")" >&2
  elif [ "$def" = y ]; then printf '%s [Y/n] ' "$1" >&2; else printf '%s [y/N] ' "$1" >&2; fi
  if [ "$tty_in" = /dev/stdin ]; then IFS= read -r a; else IFS= read -r a < "$tty_in"; fi || { echo >&2; return 2; }
  case $a in [Yy]|[Yy][Ee][Ss]) return 0 ;; [Nn]|[Nn][Oo]) return 1 ;; "") [ "$def" = y ] && return 0 || return 1 ;; *) return 1 ;; esac
}

# Claude Code: the plugin
claude_has_plugin() {
  case "$plugin/" in "$cdir/plugins/"*) return 0 ;; esac
  [ -f "$cdir/plugins/installed_plugins.json" ] &&
    jq -e '(.plugins // {}) | keys | any(startswith("agent-bridge@"))' "$cdir/plugins/installed_plugins.json" > /dev/null 2>&1
}
by_hand_claude() { echo "  in Claude Code: /plugin marketplace add cruxbitlabs/agent-bridge, then /plugin install agent-bridge@cruxbitlabs"; }
wire_claude() {
  if claude_has_plugin; then echo "Claude Code: the agent-bridge plugin is installed already"; return 0; fi
  local cb; cb="$(find_bin claude)" || { echo "Claude Code: no claude command here (an IDE-only install?):"; by_hand_claude; return 0; }
  if ! jq -e 'has("cruxbitlabs")' "$cdir/plugins/known_marketplaces.json" > /dev/null 2>&1; then
    echo "Claude Code: claude plugin marketplace add cruxbitlabs/agent-bridge"
    "$cb" plugin marketplace add cruxbitlabs/agent-bridge < /dev/null || { echo "Claude Code: that didn't work (offline?):"; by_hand_claude; return 0; }
  fi
  echo "Claude Code: claude plugin install agent-bridge@cruxbitlabs"
  "$cb" plugin install agent-bridge@cruxbitlabs < /dev/null || { echo "Claude Code: that didn't work:"; by_hand_claude; return 0; }
}
integrate() { bash "$here_dir/integrate.sh" integrate "$@" < /dev/null; }
wire() { # <cli>
  if [ "$1" = claude ]; then wire_claude; return 0; fi
  local h; h="$(home_of "$1")"
  [ -e "$h" ] || echo "$(label "$1"): $h isn't there yet (it hasn't been run here): integrate makes what agent-bridge needs"
  integrate "$1" || echo "$(label "$1"): integrate didn't finish (above): agent-bridge integrate $1 tries again"
}

# Which copy this is: what installed it decides what updates and removes it
source_of() { # <plugin folder>
  local rel="/nonexistent/"; [ ! -d "$datadir/releases" ] || rel="$(cd "$datadir/releases" && pwd -P)/"
  case "$1/" in
    "$rel"*) echo "install.sh" ;;
    "$cdir/plugins/"*) echo "Claude Code plugin" ;;
    */Cellar/*|*/homebrew/*|*/linuxbrew/*) echo "Homebrew" ;;
    *) if [ -e "$1/.git" ]; then echo "git clone"; else echo "other"; fi ;;
  esac
}

case $what in
setup)
  case $mode in
  forget)
    case " $CLIS " in *" $forget "*) ;; *) die "setup --forget <$(echo $CLIS | tr ' ' '|')>" ;; esac
    ans_put "$forget" ""; echo "agent-bridge setup asks about $(label "$forget") again next time" ;;
  status)
    if [ -n "$UI" ]; then
      ui_head "agent-bridge setup" "v$(version_of "$plugin")$(ui_dot)$(source_of "$plugin")"
      st="$(bash "$here_dir/integrate.sh" integrate --status 2> /dev/null || true)"
      for c in $CLIS; do
        w="$(found "$c" || true)"; n="$(ui_c 1 "$(printf '%-12s' "$(label "$c")")")"
        if [ -z "$w" ]; then printf '  %s %s  %s\n' "$(ui_g todo)" "$n" "$(ui_c 2 "not on this machine")"; continue; fi
        on=""; if [ "$c" = claude ]; then ! claude_has_plugin || on=1; else case "$(awk -v c="$c" '$1 == c' <<< "$st")" in *"skill: yes"*) on=1 ;; esac; fi
        if [ -n "$on" ]; then printf '  %s %s  %s  %s\n' "$(ui_g "done")" "$n" "connected    " "$(ui_c 2 "$w")"; else printf '  %s %s  %s  %s\n' "$(ui_g warn)" "$n" "$(ui_c 33 "not connected")" "$(ui_c 2 "$w")"; fi
      done
      echo; if [ -L "$datadir/current" ]; then c="$(readlink "$datadir/current")"; [ -x "$c/bin/agent-bridge" ] || c="$c (missing)"; ui_wrap 2 "The agent-bridge command runs $c"; else ui_wrap 2 "The agent-bridge command isn't in your terminal yet: agent-bridge install-cli"; fi
      echo; exit 0
    fi
    echo "agent-bridge $(version_of "$plugin"), from $plugin ($(source_of "$plugin"))"
    if [ -L "$datadir/current" ]; then c="$(readlink "$datadir/current")"; [ -x "$c/bin/agent-bridge" ] || c="$c (missing)"; echo "the command runs: $c"
    else echo "the command runs: nothing yet (agent-bridge install-cli)"; fi
    st="$(bash "$here_dir/integrate.sh" integrate --status 2> /dev/null || true)"
    for c in $CLIS; do
      w="$(found "$c" || true)"; a="$(ans_get "$c")"
      if [ "$c" = claude ]; then wired="$(claude_has_plugin && echo "plugin: installed" || echo "plugin: not installed")"
      else wired="$(printf '%s\n' "$st" | awk -v c="$c" '$1 == c { $1 = ""; sub(/^ +/, ""); print; exit }')"; fi
      printf '%-12s %-34s answer: %-9s %s\n' "$c" "${w:-not found}" "${a:-not asked}" "$wired"
    done ;;
  run)
    any=""; asked=""; nobody=""
    [ -z "$UI" ] || ui_head "Set up agent-bridge" "in the agent tools on this machine"
    for c in $CLIS; do
      w="$(found "$c")" || continue; any=1
      a="$(ans_get "$c")"
      if [ -n "$a" ] && [ -z "$yes" ] && [ -n "$UI" ]; then
        if [ "$a" = yes ]; then ui_check ok "$(label "$c"): you said yes before"; else printf '  %s %s  %s\n' "$(ui_g todo)" "$(label "$c")" "$(ui_c 2 "you said no before")"; fi
        again=1; continue
      fi
      if [ -n "$a" ] && [ -z "$yes" ]; then echo "$(label "$c"): $a (answered before; agent-bridge setup --forget $c asks again)"; continue; fi
      q="Wire agent-bridge into $(label "$c") ($w)?"; [ "$c" != claude ] || q="Install the agent-bridge plugin in Claude Code ($w)?"
      if [ -n "$UI" ]; then q="Connect agent-bridge to $(label "$c")?"; [ -n "$yes" ] || { echo; ui_wrap 4 "found at $w"; }; fi
      rc=0; ask "$q" || rc=$?
      case $rc in
        0) ans_put "$c" yes; asked=1; if [ -n "$UI" ]; then echo; wire "$c" 2>&1 | while IFS= read -r l; do ui_wrap 4 "$l"; done; else wire "$c"; fi ;;
        1) ans_put "$c" no; asked=1; if [ -n "$UI" ]; then printf '  %s %s\n' "$(ui_g todo)" "$(label "$c"): skipped, nothing changed"; else echo "$(label "$c"): left as it is"; fi ;;
        *) nobody=1 ;;
      esac
    done
    if [ -n "$UI" ]; then
      echo
      if [ -z "$any" ]; then ui_line warn "No agent tools found here"; ui_wrap 4 "Looked for Claude Code, Codex, Gemini CLI, Grok Build and Antigravity. The agent-bridge command works on its own." 0
      elif [ -n "$nobody" ]; then ui_line warn "Nothing was connected"; ui_wrap 4 "There was no terminal to ask on. Run agent-bridge setup in a terminal, or agent-bridge setup --yes." 0
      else ui_line ok "Setup is done"; echo; ui_title "What next"; ui_cmd "agent-bridge setup --status" "see what's connected" 34; [ -z "${again:-}" ] || ui_cmd "agent-bridge setup --forget <cli>" "be asked about a tool again" 34; ui_cmd "agent-bridge pair" "connect another machine" 34; fi
      echo; exit 0
    fi
    [ -n "$any" ] || echo "agent-bridge setup: no agent CLI found here (Claude Code, Codex, Gemini CLI, Grok Build, Antigravity); the command works on its own"
    [ -z "$nobody" ] || echo "agent-bridge setup: no terminal to ask on, so nothing was wired: run agent-bridge setup in a terminal (or setup --yes)"
    [ -z "$asked" ] || echo "agent-bridge setup: done (agent-bridge setup --status shows it all)" ;;
  esac ;;

uninstall)
  src="$(source_of "$plugin")"
  wired=""; for c in codex gemini grok antigravity; do
    s="$(bash "$here_dir/integrate.sh" integrate --status 2> /dev/null | awk -v c="$c" '$1 == c' || true)"
    case $s in *"skill: yes"*|*"hooks: yes"*|*"commands: "[1-9]*) wired="$wired $c" ;; esac
  done
  if [ -n "$UI" ]; then ui_head "Uninstall agent-bridge" "from this machine"; ui_title "This will be removed"; else echo "agent-bridge uninstall takes back, on this machine:"; fi
  for c in $wired; do echo "  - agent-bridge's wiring in $(label "$c") (integrate $c --uninstall)"; done
  echo "  - the agent-bridge command and the PATH line install-cli added (install-cli --uninstall)"
  [ ! -d "$datadir/releases" ] || echo "  - the releases install.sh keeps ($datadir/releases)"
  [ ! -f "$sj" ] || echo "  - setup's answers ($sj)"
  if [ -n "$purge" ]; then
    peers="$(jq -r '(.peers // {}) | keys[]' "$cfgdir/peers.json" 2> /dev/null || true)"
    if [ -n "$peers" ]; then
      echo "--purge: you still have peers; unpair each first, so no key of theirs stays trusted here:" >&2
      for p in $peers; do echo "  agent-bridge unpair $p" >&2; done; exit 1
    fi
    keys="$(ls -d "$HOME"/.ssh/agent_bridge_* 2> /dev/null || true)"
    echo "  and with --purge, your agent-bridge data too:"
    [ ! -d "$cfgdir" ] || echo "  - $cfgdir (configuration)"
    [ ! -d "$statedir" ] || echo "  - $statedir (mail, logs, activity)"
    for k in $keys; do echo "  - $k"; done
  else echo "  (your configuration, keys, mail and pairings stay: --purge lists those too)"; fi
  case $src in
    "Claude Code plugin") echo "  The Claude Code plugin itself stays: claude plugin uninstall agent-bridge@cruxbitlabs removes it." ;;
    Homebrew) echo "  Homebrew's copy stays: brew uninstall agent-bridge removes it." ;;
    "git clone") echo "  This git clone ($plugin) stays." ;;
  esac
  ! claude_has_plugin || [ "$src" = "Claude Code plugin" ] || echo "  The Claude Code plugin stays too: claude plugin uninstall agent-bridge@cruxbitlabs removes it."
  [ -z "$dry" ] || exit 0
  [ -z "$UI" ] || echo
  rc=0; ask "$( [ -n "$UI" ] && echo "Remove agent-bridge from this machine?" || echo "Go ahead?")" n || rc=$?
  case $rc in 0) ;; 1) if [ -n "$UI" ]; then printf '\n  %s %s\n\n' "$(ui_g todo)" "Nothing was removed"; else echo "nothing removed"; fi; exit 0 ;; *) die "no terminal to ask on: agent-bridge uninstall --yes" ;; esac
  for c in $wired; do integrate "$c" --uninstall || echo "($(label "$c"): integrate $c --uninstall didn't finish)"; done
  bash "$here_dir/integrate.sh" install-cli --uninstall | grep -v '^(other agent CLIs' || true
  rm -f "$sj"
  if [ -d "$datadir/releases" ]; then echo "remove $datadir/releases"; rm -rf "${datadir:?}/releases"; fi
  if [ -n "$purge" ]; then
    for d in "$cfgdir" "$statedir"; do [ ! -d "$d" ] || { echo "remove $d"; rm -rf "${d:?}"; }; done
    for k in $keys; do echo "remove $k"; rm -f "$k"; done
  fi
  if [ -n "$UI" ]; then echo; ui_line ok "agent-bridge is uninstalled"; ui_wrap 4 "Open a new terminal: this one still remembers the old command."; echo; exit 0; fi
  echo "agent-bridge is uninstalled from this machine (open a new terminal: the old PATH stays in this one)" ;;
*) die "$USAGE" ;;
esac
