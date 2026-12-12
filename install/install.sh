#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge's installer for macOS and Linux, for a machine with or without Claude Code:
#
#   curl -fsSL https://cruxbitlabs.github.io/agent-bridge/install.sh | sh
#   sh install.sh [--version X.Y.Z] [--yes] [--no-setup] [--force] [--dry-run]
#   sh install.sh --update | --uninstall
#
# It installs only a signed release: the newest tag v<version> of the repository, cloned at that tag and checked with
# git's own SSH signing against the release key written below (the same one .claude-plugin/release-signers pins).
# Anything else stops it before it changes a thing. Then:
#   ~/.local/share/agent-bridge/releases/<version>/   the release (the two newest are kept)
#   ~/.local/share/agent-bridge/current               a link to the one the command runs
#   ~/.local/bin/agent-bridge                          the command (agent-bridge install-cli), and ~/.local/bin on
#                                                      PATH through one marked line in your login profile when needed
#   agent-bridge setup                                 asks, once for each agent CLI it finds (Claude Code, Codex,
#                                                      Gemini CLI, Grok, Antigravity), whether to wire agent-bridge in
# It never uses sudo, never touches SSH (pairing does that, and asks), and never moves the command off a newer copy or
# a git clone you pointed it at (--force does). Plain POSIX sh: `| sh` is dash on Debian and Ubuntu.
set -eu

REPO="${AGENT_BRIDGE_REPO:-https://github.com/cruxbitlabs/agent-bridge.git}"
# The release key (agent-bridge-release): a release is installed only when its tag verifies against it
SIGNERS='agent-bridge-release namespaces="git" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMjJkMyZFyyi70Pax1tv6LWYWyq69npKp/UN43HsJpRy
agent-bridge-release namespaces="git" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBAfh0ptvAZXKVgpuQO10hr4YC7We611GISU/os+QetJ'
[ -z "${AGENT_BRIDGE_TEST_SIGNERS:-}" ] || SIGNERS="$(cat "$AGENT_BRIDGE_TEST_SIGNERS")"   # (the tests' own key)

DATA="${XDG_DATA_HOME:-$HOME/.local/share}/agent-bridge"
REL="$DATA/releases"; CUR="$DATA/current"
want=""; yes=""; setup=1; force=""; dry=""; mode=install
while [ $# -gt 0 ]; do
  case $1 in
    --version) want="${2:-}"; shift 2 || { echo "install.sh: --version takes X.Y.Z" >&2; exit 2; } ;;
    --yes|-y) yes=1; shift ;;
    --no-setup) setup=""; shift ;;
    --force) force=1; shift ;;
    --dry-run) dry=1; shift ;;
    --update) mode=update; setup=""; shift ;;
    --uninstall) mode=uninstall; shift ;;
    -h|--help) sed -n '4,22p' "$0" 2>/dev/null | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "install.sh: unknown option $1 (--help)" >&2; exit 2 ;;
  esac
done
# How it looks: in a terminal, steps with marks (NO_COLOR: without colors); piped, the plain lines. (Its own few lines:
# it runs before there is a lib/ui/ui.sh to use, and in plain sh.)
tty=""; if [ -t 1 ] && [ "${TERM:-dumb}" != dumb ]; then tty=1; fi
paint() { if [ -n "$tty" ] && [ -z "${NO_COLOR:-}" ]; then printf '\033[%sm%s\033[0m' "$1" "$2"; else printf '%s' "$2"; fi; }
case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in *[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*) m_ok='✓'; m_no='✗'; m_go='◐'; m_ab='⇄' ;; *) m_ok='[ok]'; m_no='[!!]'; m_go='[..]'; m_ab='<->' ;; esac
open=""
now() { [ -z "$tty" ] || { printf '  %s %s' "$(paint 36 "$m_go")" "$1"; open=1; }; }   # a step that is going on
ok() { [ -z "$tty" ] || { [ -z "$open" ] || printf '\r\033[K'; open=""; printf '  %s %s\n' "$(paint 32 "$m_ok")" "$1"; }; }   # ...and done
say() { printf '%s\n' "agent-bridge install: $*"; }
die() {
  if [ -n "$tty" ] && [ -t 2 ]; then [ -z "$open" ] || printf '\r\033[K'; printf '\n  %s %s\n    %s\n\n' "$(paint 31 "$m_no")" "$(paint '1;31' "Not installed")" "$*" >&2
  else printf '%s\n' "agent-bridge install: $*" >&2; fi
  exit 1
}
os="$(uname -s)"
case $os in Darwin|Linux) ;; MINGW*|MSYS*|CYGWIN*) die "this is the macOS/Linux installer: on Windows use install.ps1 (irm https://cruxbitlabs.github.io/agent-bridge/install.ps1 | iex)" ;; *) die "$os isn't supported (macOS and Linux; Windows has install.ps1)" ;; esac
[ "$(id -u)" != 0 ] || [ -n "${AGENT_BRIDGE_ALLOW_ROOT:-}" ] || die "don't run it as root: it installs for your own user, without sudo"

if [ "$mode" = uninstall ]; then
  [ -x "$CUR/bin/agent-bridge" ] || die "nothing to uninstall here ($CUR isn't an agent-bridge)"
  exec "$CUR/bin/agent-bridge" uninstall
fi

[ -z "$tty" ] || printf '\n  %s %s\n\n' "$(paint '1;94' "$m_ab")" "$(paint 1 "Installing agent-bridge")"

# 1. What it needs (it installs none of it: it says how)
hint() { # <tool>
  if [ "$os" = Darwin ]; then case $1 in git) echo "xcode-select --install" ;; jq) echo "brew install jq (macOS 15 and later ship /usr/bin/jq)" ;; *) echo "it comes with macOS" ;; esac
  elif command -v apt-get >/dev/null 2>&1; then echo "sudo apt-get install ${1%%-*}$( [ "$1" = ssh-keygen ] && echo ' (openssh-client)')"
  elif command -v dnf >/dev/null 2>&1; then echo "sudo dnf install $( [ "$1" = ssh-keygen ] && echo openssh-clients || echo "$1")"
  elif command -v pacman >/dev/null 2>&1; then echo "sudo pacman -S $( [ "$1" = ssh-keygen ] && echo openssh || echo "$1")"
  else echo "your distribution's $1 package"; fi
}
missing=""
for t in git ssh ssh-keygen jq bash; do command -v "$t" >/dev/null 2>&1 || { [ "$t" = jq ] && [ -x /usr/bin/jq ]; } || missing="$missing $t"; done
if [ -n "$missing" ]; then
  for t in $missing; do echo "  missing: $t  ($(hint "$t"))" >&2; done
  die "install what's missing, then run this again"
fi
# git's SSH signing (verify-tag with an SSH key) needs git 2.34 and ssh-keygen -Y (OpenSSH 8.2)
gv="$(git --version | sed -n 's/^git version \([0-9]*\)\.\([0-9]*\).*/\1 \2/p')"
set -- $gv; [ "${1:-0}" -gt 2 ] || { [ "${1:-0}" -eq 2 ] && [ "${2:-0}" -ge 34 ]; } || die "git ${1:-?}.${2:-?} is too old to check a signed release (2.34 or later)"
ok "This machine has what it needs"

# 2. The release: the newest v<version> tag (or --version), from git itself (no API, no rate limit)
vsort() { sort -t. -k1,1n -k2,2n -k3,3n -k4,4n; }
if [ -z "$want" ]; then
  want="$(git ls-remote --tags --refs "$REPO" 'v*' 2>/dev/null | sed -n 's|.*refs/tags/v\([0-9][0-9.]*\)$|\1|p' | vsort | tail -1)"
  [ -n "$want" ] || die "couldn't read the releases from $REPO (offline, or behind a proxy? git honours https_proxy)"
fi
case $want in *[!0-9.]*|"") die "--version takes X.Y.Z" ;; esac
ver_of() { sed -n 's/.*"version" *: *"\([0-9][0-9.]*\)".*/\1/p' "$1/.claude-plugin/plugin.json" 2>/dev/null | head -1; }
newer() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | vsort | tail -1)" = "$1" ]; }   # <a> <b>: a > b
# The oldest release this installer installs: the first with setup and uninstall, and an update that knows releases/
MIN=0.14.0
! newer "$MIN" "$want" || die "agent-bridge $want is older than $MIN, the first release this installer installs (none out yet? until then, the Claude Code plugin: https://cruxbitlabs.github.io/agent-bridge/docs/install.html)"

# What the command runs now, and whether this may take over (never from a newer copy or a git clone, unless --force).
# (paths compared as the system resolves them: on macOS /var is /private/var, and install-cli links the resolved one)
mkdir -p "$REL"; REL="$(cd "$REL" && pwd -P)"
cur_t=""; cur_v=""
if [ -L "$CUR" ]; then cur_t="$(readlink "$CUR")"; cur_t="$(cd "$cur_t" 2>/dev/null && pwd -P || printf '%s' "$cur_t")"; cur_v="$(ver_of "$cur_t")"; fi
if [ -n "$cur_t" ] && [ -x "$cur_t/bin/agent-bridge" ] && [ -z "$force" ]; then
  case $cur_t in "$REL"/*) ;; *) if [ -e "$cur_t/.git" ]; then die "the command runs a git clone ($cur_t): not replacing it (--force does)"; fi ;; esac
  if [ -n "$cur_v" ] && newer "$cur_v" "$want"; then die "the command runs $cur_v already ($cur_t), newer than $want (--force installs $want anyway)"; fi
  if [ "$cur_v" = "$want" ] && [ "$mode" = update ]; then say "up to date ($want)"; exit 0; fi
fi
[ -z "$dry" ] || { say "would install $want into $REL/$want, point $CUR at it, put agent-bridge on your PATH$( [ -n "$setup" ] && echo ', then run agent-bridge setup')"; exit 0; }

# 3. Fetch it at that tag, and check the tag's signature before anything else is changed
mkdir -p "$REL"
tmp="$REL/.tmp-$want-$$"; rm -rf "$REL"/.tmp-*   # (what an interrupted run left)
trap 'rm -rf "$tmp" "$tmp.signers"' EXIT INT TERM
if [ -n "$tty" ]; then now "Downloading agent-bridge $want"; else say "fetching agent-bridge $want"; fi
git -c advice.detachedHead=false clone -q --depth 1 --branch "v$want" "$REPO" "$tmp" 2>/dev/null || die "couldn't fetch v$want from $REPO"
printf '%s\n' "$SIGNERS" > "$tmp.signers"
git -C "$tmp" -c gpg.ssh.allowedSignersFile="$tmp.signers" verify-tag "v$want" > /dev/null 2>&1 \
  || die "v$want isn't signed by the release key this installer pins: nothing installed"
[ "$(git -C "$tmp" rev-parse HEAD)" = "$(git -C "$tmp" rev-parse "v$want^{commit}")" ] || die "the clone isn't at v$want: nothing installed"
[ "$(ver_of "$tmp")" = "$want" ] || die "v$want's plugin.json says $(ver_of "$tmp"): nothing installed"
rm -f "$tmp.signers"
ok "Downloaded agent-bridge $want, and its signature is genuine"

# 4. In place: the release, the link the command runs, the command on PATH
rm -rf "$REL/$want"; mv "$tmp" "$REL/$want"; trap - EXIT INT TERM
ln -sfn "$REL/$want" "$CUR.new-$$" && mv -f "$CUR.new-$$" "$CUR" 2>/dev/null || { rm -f "$CUR"; ln -s "$REL/$want" "$CUR"; }
bash "$REL/$want/lib/integrate/integrate.sh" install-cli > /dev/null || die "the release is in $REL/$want, but agent-bridge couldn't be put on your PATH (agent-bridge install-cli says why)"
# (the two newest releases stay: a way back if this one misbehaves)
vers="$(ls "$REL" 2>/dev/null | grep -E '^[0-9][0-9.]*$' | vsort)"; n="$(printf '%s\n' "$vers" | grep -c . || true)"
if [ "${n:-0}" -gt 2 ]; then printf '%s\n' "$vers" | head -n "$((n - 2))" | while read -r old; do [ "$old" = "$want" ] || rm -rf "${REL:?}/$old"; done; fi
if [ -n "$tty" ]; then
  ok "Installed: the command is agent-bridge (open a new terminal if it isn't found)"
  # (the welcome screen, unless setup is next, which ends with what to do then; a release from before it has none)
  if [ -z "$setup" ] && [ "$mode" != update ] && [ -f "$REL/$want/lib/ui/welcome.sh" ]; then "$REL/$want/bin/agent-bridge" || true; fi
else say "installed agent-bridge $want ($REL/$want); the command is ~/.local/bin/agent-bridge (open a new terminal if it isn't found)"; fi

# 5. The agent CLIs on this machine, each wired in if you say so (asked once each)
if [ -n "$setup" ]; then
  if [ -n "$yes" ]; then "$REL/$want/bin/agent-bridge" setup --yes || true
  elif [ -r /dev/tty ] && (exec < /dev/tty) 2>/dev/null; then "$REL/$want/bin/agent-bridge" setup < /dev/tty || true
  else say "next: agent-bridge setup (it asks, for each agent CLI here, whether to wire agent-bridge in)"; fi
fi
