#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge update [--check | --auto]: this machine's agent-bridge, brought up to date from where it came from.
#
#   update            a plugin from a marketplace: Claude Code's own `claude plugin marketplace update` and
#                     `claude plugin update`, then the terminal command pointed at the new folder; a git clone: a
#                     fast-forward of its branch from its upstream, only when it has no changes of its own
#   update --check    says whether there is a newer version, and changes nothing
#   update --auto     says whether Claude Code updates the plugin by itself (its marketplace's auto-update), and where
#                     that's switched. It doesn't switch it: that is the owner's or the admin's choice, in Claude Code
#
# Works from a plain terminal, so a machine where nobody opens Claude Code (a build server) keeps up too. It never
# updates another machine: a peer updates itself (`agent-bridge update` there, or its own auto-update).
#
#   update --self     what each session's start runs, in the background, at most once a day: the same as update for a
#                     plugin from a marketplace, quietly (a git clone, a developer's copy, is left to its developer)
#
# Only a release is installed: a commit that a tag signed by a key in .claude-plugin/release-signers points at (git's
# own SSH signing; tools/release.sh makes them). That file is read from the copy installed now, so a release can't
# vouch for itself. Without it (a copy from before 0.9), update installs as before, and --self installs nothing.
set -o pipefail
here_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"; plugin="$(cd "$here_dir/../.." && pwd -P)"
die() {   # (in a terminal, as lib/ui/ui.sh draws it; piped, the plain line)
  if [ -t 2 ] && [ "${TERM:-dumb}" != dumb ] && [ -r "${plugin:-}/lib/ui/ui.sh" ]; then { . "$plugin/lib/ui/ui.sh"; ui_err "$*"; } >&2
  else echo "agent-bridge: $*" >&2; fi
  # (--self that couldn't: again in an hour, not tomorrow)
  [ "${mode:-}" != self ] || [ -z "${stamp:-}" ] || echo $(( $(date +%s) - 82800 )) > "$stamp"
  exit 2
}
mode=update
while (( $# )); do case $1 in --check) mode=check ;; --auto) mode=auto ;; --self) mode=self ;; *) die "update [--check | --auto]" ;; esac; shift; done

ver_of() { sed -n 's/^[[:space:]]*"version":[[:space:]]*"\([0-9][0-9.]*\)".*/\1/p' "$1/.claude-plugin/plugin.json" 2>/dev/null | head -1; }
ver_lt() { [ -n "$1" ] && [ -n "$2" ] && [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n -k4,4n | head -1)" = "$1" ]; }
real() { local p=$1; command -v cygpath >/dev/null 2>&1 && p="$(cygpath -u "$p")"; (cd "$p" 2>/dev/null && pwd -P); }
mine="$(ver_of "$plugin")"
pinned="$plugin/.claude-plugin/release-signers"
# A release: a tag on <commit> signed by a key in this copy's release-signers (0 when one verifies)
verified_release() { # <git folder> <commit>
  local t
  [ -s "$pinned" ] || return 2
  for t in $(git -C "$1" tag --points-at "$2" 'v*' 2>/dev/null); do
    git -C "$1" -c gpg.ssh.allowedSignersFile="$pinned" verify-tag "$t" > /dev/null 2>&1 && return 0
  done
  return 1
}
# The newest signed release among a folder's tags: its tag. A tag counts when its signature verifies and the version in
# it is the one its name says (so an old release's tag under a new name is no release)
newest_release() { # <git folder>
  local t v
  [ -s "$pinned" ] || return 2
  while IFS= read -r t; do
    v="${t#v}"; [[ $v =~ ^[0-9]{1,4}(\.[0-9]{1,4}){1,3}$ ]] || continue
    git -C "$1" -c gpg.ssh.allowedSignersFile="$pinned" verify-tag "$t" > /dev/null 2>&1 || continue
    [ "$(git -C "$1" show "$t:.claude-plugin/plugin.json" 2>/dev/null | sed -n 's/^[[:space:]]*"version":[[:space:]]*"\([0-9][0-9.]*\)".*/\1/p' | head -1)" = "$v" ] || continue
    echo "$t"; return 0
  done < <(git -C "$1" tag -l 'v*' 2>/dev/null | sed 's/^v//' | sort -t. -k1,1nr -k2,2nr -k3,3nr -k4,4nr | sed 's/^/v/')
  return 1
}
# What the owner is told (bin/agent-bridge in a terminal, the session hook in a session): "update-available" holds a
# newer version than this copy's, "update-done" what an update by itself did: <old> <new>
st="${XDG_STATE_HOME:-$HOME/.local/state}/agent-bridge"
tell_available() { if ver_lt "$mine" "$1"; then mkdir -p "$st" && echo "$1" > "$st/update-available"; else rm -f "$st/update-available"; fi; }
tell_done() { rm -f "$st/update-available"; [ "$mode" != self ] || echo "$mine $1" > "$st/update-done"; }
if [ "$mode" = self ]; then
  # (at most once a day, and never in the way: a quiet run whose output goes to the state folder's update.log)
  mkdir -p "$st"; stamp="$st/update-checked"
  case "$plugin" in */agent-bridge/releases/[0-9]*) stamp="$st/update-checked-release" ;; *) [ ! -e "$plugin/.git" ] || exit 0 ;; esac
  case "$plugin" in */Cellar/agent-bridge/*) exit 0 ;; esac   # (Homebrew's: brew updates it)   # (a release install.sh put there updates itself; a developer's clone doesn't)
  [ -s "$pinned" ] || exit 0
  last="$(head -1 "$stamp" 2>/dev/null)"; [[ $last =~ ^[0-9]{1,12}$ ]] || last=0
  (( $(date +%s) - 10#$last >= 86400 )) || exit 0
  date +%s > "$stamp"
  exec >> "$st/update.log" 2>&1; echo "--- $(date '+%Y-%m-%d %H:%M:%S') update --self"
fi
# One-way trust, kept by itself: a key here that only served as a way back goes (lib/pair/trust.sh says which)
[ "$mode" != update ] || bash "$plugin/lib/pair/trust.sh" || true

# --- Homebrew's copy: brew updates it (the formula pins the release's checksum) ---
case "$plugin" in */Cellar/agent-bridge/*)
  [ "$mode" != self ] || exit 0
  if [ "$mode" = check ]; then echo "agent-bridge $mine is Homebrew's: brew outdated agent-bridge says whether a newer one is out"
  else echo "agent-bridge $mine is Homebrew's: brew upgrade agent-bridge updates it"; fi
  exit 0 ;;
esac

# --- A release install.sh put in releases/<version>: the newest signed release, through this copy's own installer (so
# the release key is the one installed now, never the new release's word) ---
case "$plugin" in */agent-bridge/releases/[0-9]*)
  [ -f "$plugin/install/install.sh" ] || die "$plugin came from install.sh but has no install/install.sh: run the installer again"
  repo="$(git -C "$plugin" remote get-url origin 2>/dev/null || true)"
  latest=""; case $mode in check|self) latest="$(git ls-remote --tags --refs "${repo:-https://github.com/cruxbitlabs/agent-bridge.git}" 'v*' 2>/dev/null | sed -n 's|.*refs/tags/v\([0-9][0-9.]*\)$|\1|p' | sort -t. -k1,1n -k2,2n -k3,3n -k4,4n | tail -1)"
    [ -n "$latest" ] || die "couldn't read the releases (offline?)"; tell_available "$latest" ;; esac
  case $mode in
    auto) echo "agent-bridge $mine was installed by install.sh: it updates itself (agent-bridge update, and once a day by itself from a session's start)"; exit 0 ;;
    check)
      if ver_lt "$mine" "$latest"; then echo "agent-bridge $mine (install.sh): $latest is out: agent-bridge update"; else echo "agent-bridge $mine (install.sh): up to date"; fi
      exit 0 ;;
    self)
      ver_lt "$mine" "$latest" || { echo "agent-bridge $mine is up to date (install.sh)."; exit 0; }
      AGENT_BRIDGE_REPO="${repo:-https://github.com/cruxbitlabs/agent-bridge.git}" sh "$plugin/install/install.sh" --update || die "the installer didn't finish: agent-bridge $mine stays"
      tell_done "$latest"; exit 0 ;;
  esac
  AGENT_BRIDGE_REPO="${repo:-https://github.com/cruxbitlabs/agent-bridge.git}" exec sh "$plugin/install/install.sh" --update ;;
esac

# --- A git clone (a developer's copy): its branch, fast-forwarded from its upstream ---
if [ -e "$plugin/.git" ]; then
  [ "$mode" != auto ] || { echo "agent-bridge $mine runs from a git clone ($plugin): Claude Code's auto-update is for plugins from a marketplace; this one updates with git (agent-bridge update)"; exit 0; }
  command -v git >/dev/null 2>&1 || die "git isn't on PATH: $plugin is a git clone"
  br="$(git -C "$plugin" symbolic-ref -q --short HEAD)" || die "the clone at $plugin isn't on a branch (a detached HEAD): update it with git yourself"
  up="$(git -C "$plugin" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null)" || die "branch $br of $plugin has no upstream to update from: update it with git yourself"
  git -C "$plugin" fetch -q 2>/dev/null || die "couldn't fetch $up for $plugin (offline?)"
  behind="$(git -C "$plugin" rev-list --count 'HEAD..@{u}')"; ahead="$(git -C "$plugin" rev-list --count '@{u}..HEAD')"
  latest="$(git -C "$plugin" show '@{u}:.claude-plugin/plugin.json' 2>/dev/null | sed -n 's/^[[:space:]]*"version":[[:space:]]*"\([0-9][0-9.]*\)".*/\1/p' | head -1)"
  if [ "$mode" = check ]; then
    if (( behind )); then echo "agent-bridge $mine (git clone, branch $br): $behind commit(s) behind $up${latest:+, which is $latest}: agent-bridge update"
    else echo "agent-bridge $mine (git clone, branch $br): up to date with $up"; fi
    exit 0
  fi
  (( behind )) || { echo "agent-bridge $mine is up to date with $up."; exit 0; }
  [ -z "$(git -C "$plugin" status --porcelain --untracked-files=no)" ] || die "$plugin has changes of its own: nothing updated (commit or stash them, then agent-bridge update)"
  (( ahead == 0 )) || die "branch $br has $ahead commit(s) $up doesn't: nothing updated (merge or rebase it yourself)"
  if [ -s "$pinned" ]; then
    git -C "$plugin" fetch -q --tags 2>/dev/null || true
    verified_release "$plugin" '@{u}' || die "the newest commit on $up isn't a signed release (no tag on it that release-signers verifies): nothing updated"
  fi
  git -C "$plugin" merge -q --ff-only '@{u}' || die "the fast-forward from $up failed: nothing updated"
  echo "Updated: agent-bridge $mine -> $(ver_of "$plugin") ($behind commit(s) from $up). Claude Code sessions open now load it after /reload-plugins."
  exit 0
fi

# --- A plugin from a marketplace: through Claude Code's own commands ---
# Claude Code's CLI: on PATH, or where its installers put it (~/.local/bin is on PATH only in a login shell's profile
# on most machines, and `ssh host command` doesn't read that)
claude="$(command -v claude 2>/dev/null)"
for c in "$HOME/.local/bin/claude" "$HOME/.claude/local/claude" /opt/homebrew/bin/claude /usr/local/bin/claude; do [ -n "$claude" ] || { [ -x "$c" ] && claude="$c"; }; done
[ -n "$claude" ] || die "agent-bridge at $plugin isn't a git clone, and Claude Code's CLI (claude) isn't here to update it: update it in Claude Code (/plugin), or where it came from"
claude() { "$claude" "$@"; }
jq="$(command -v jq)" || die "jq is needed"
list="$(claude plugin list --json 2>/dev/null)" || die "claude plugin list failed"
here_real="$(real "$plugin")"
# The installed agent-bridge this copy is (its folder), else the only one installed
entry="$("$jq" -c '[.[] | select(.id | startswith("agent-bridge@"))]' <<< "$list" 2>/dev/null)" || die "claude plugin list gave no list"
pick=""
while IFS= read -r e; do
  [ -n "$e" ] || continue
  [ "$(real "$("$jq" -r .installPath <<< "$e")")" = "$here_real" ] && { pick="$e"; break; }
done < <("$jq" -c '.[]' <<< "$entry")
[ -n "$pick" ] || { [ "$("$jq" length <<< "$entry")" = 1 ] && pick="$("$jq" -c '.[0]' <<< "$entry")"; }
[ -n "$pick" ] || die "this agent-bridge ($plugin) isn't a plugin Claude Code has installed: update it where it came from"
id="$("$jq" -r .id <<< "$pick")"; scope="$("$jq" -r '.scope // "user"' <<< "$pick")"; mkt="${id#agent-bridge@}"
[[ $mkt =~ ^[A-Za-z0-9._-]+$ ]] || die "unexpected marketplace name '$mkt'"

if [ "$mode" = auto ]; then
  # Where Claude Code reads it, first that answers: a settings file's extraKnownMarketplaces entry, then the
  # /plugin toggle (known_marketplaces.json), then its default (on only for Anthropic's own marketplaces)
  v="" from=""
  f="$HOME/.claude/settings.json"
  if [ -f "$f" ]; then
    x="$("$jq" -r --arg m "$mkt" '.extraKnownMarketplaces[$m].autoUpdate // empty' "$f" 2>/dev/null)"; [ -z "$x" ] || { v=$x; from="$f (extraKnownMarketplaces)"; }
  fi
  if [ -z "$v" ] && [ -f "$HOME/.claude/plugins/known_marketplaces.json" ]; then
    x="$("$jq" -r --arg m "$mkt" '.[$m].autoUpdate // empty' "$HOME/.claude/plugins/known_marketplaces.json" 2>/dev/null)"; [ -z "$x" ] || { v=$x; from="the /plugin toggle"; }
  fi
  [ -n "$v" ] || { v=false; from="not set: Claude Code's default is off for a marketplace that isn't Anthropic's, unless it was added from claude.ai"; }
  if [ "$v" = true ]; then echo "Auto-update is on for $mkt ($from): Claude Code updates agent-bridge by itself, in the background a few minutes into a session."
  else echo "Auto-update is off for $mkt ($from). To turn it on: /plugin > Marketplaces > $mkt > Enable auto-update (or \"autoUpdate\": true on its extraKnownMarketplaces entry in your settings). Until then: agent-bridge update."; fi
  [ -z "${DISABLE_AUTOUPDATER:-}${DISABLE_UPDATES:-}" ] || echo "Note: DISABLE_AUTOUPDATER or DISABLE_UPDATES is set here, which turns Claude Code's updates off (FORCE_AUTOUPDATE_PLUGINS=1 keeps plugins updating)."
  echo "(Settings an admin manages override all of these.)"
  exit 0
fi

claude plugin marketplace update "$mkt" > /dev/null 2>&1 || die "couldn't refresh the $mkt marketplace (offline?): claude plugin marketplace update $mkt"
# The version the marketplace offers now: its catalog's agent-bridge entry, when that is a folder in the marketplace
loc="$(claude plugin marketplace list --json 2>/dev/null | "$jq" -r --arg m "$mkt" '.[] | select(.name == $m) | .installLocation // empty' 2>/dev/null)"
latest=""
if [ -n "$loc" ]; then
  loc="$(real "$loc")"
  s="$("$jq" -r '.plugins[]? | select(.name == "agent-bridge") | .source | strings' "$loc/.claude-plugin/marketplace.json" 2>/dev/null | head -1)"
  [ -z "$s" ] || latest="$(ver_of "$loc/${s#./}")"
fi
# What counts is the newest signed release, not the newest commit: commits after a release (work for the next one)
# must not keep anybody from that release, and aren't installed either
rel=""
if [ -s "$pinned" ] && [ -n "$loc" ] && [ "$(git -C "$loc" rev-parse --show-toplevel 2>/dev/null)" = "$loc" ]; then
  git -C "$loc" fetch -q --tags 2>/dev/null || true
  rel="$(newest_release "$loc" || true)"; [ -z "$rel" ] || latest="${rel#v}"
  # (a newer tag none of this copy's keys signed: never installed, and never passed over in silence)
  odd="$(git -C "$loc" tag -l 'v[0-9]*' | sed 's/^v//' | grep -E '^[0-9]{1,4}(\.[0-9]{1,4}){1,3}$' | sort -t. -k1,1n -k2,2n -k3,3n -k4,4n | tail -1)"
  if ver_lt "${rel#v}" "$odd" && ver_lt "$mine" "$odd"; then echo "agent-bridge: $odd is out, but no release key this copy knows signed it: not installed (docs/install.md, Updating, says what to do)" >&2; fi
fi
[ -z "$latest" ] || tell_available "$latest"
if [ "$mode" = check ]; then
  if [ -z "$latest" ]; then echo "agent-bridge $mine ($id): the $mkt marketplace doesn't say its version here: agent-bridge update gets the latest"
  elif ver_lt "$mine" "$latest"; then echo "agent-bridge $mine ($id): $latest is out: agent-bridge update"
  else echo "agent-bridge $mine ($id): up to date"; fi
  exit 0
fi
if [ -n "$latest" ] && ! ver_lt "$mine" "$latest"; then echo "agent-bridge $mine is up to date ($id)."; exit 0; fi
# Only a release: the marketplace's clone must sit on a commit a signed tag points at
if [ -s "$pinned" ]; then
  [ -n "$loc" ] && git -C "$loc" rev-parse -q --verify HEAD > /dev/null 2>&1 || die "the $mkt marketplace isn't a git clone here, so its release can't be verified: nothing updated"
  [ -n "$rel" ] || die "the $mkt marketplace has no signed release (no tag that release-signers verifies): nothing updated"
  # Claude Code installs what the marketplace's clone holds: that is the release for this one update, then its branch again
  if ! verified_release "$loc" HEAD || [ "$(git -C "$loc" rev-parse HEAD)" != "$(git -C "$loc" rev-parse "$rel^{commit}")" ]; then
    [ -z "$(git -C "$loc" status --porcelain --untracked-files=no)" ] || die "the $mkt marketplace's clone ($loc) has changes of its own: nothing updated"
    back="$(git -C "$loc" symbolic-ref -q --short HEAD)" || back="$(git -C "$loc" rev-parse HEAD)"
    trap 'git -C "$loc" checkout -q "$back" > /dev/null 2>&1 || true' EXIT
    git -C "$loc" checkout -q --detach "$rel" 2>/dev/null || die "couldn't put the $mkt marketplace's clone on $rel: nothing updated"
  fi
fi
# No -y: a marketplace-declared install command is shown to a person and confirmed, never accepted for them
out="$(claude plugin update "$id" --scope "$scope" 2>&1)" || die "claude plugin update $id failed: $(grep -v '^$' <<< "$out" | tail -1)"
new="$(claude plugin list --json 2>/dev/null | "$jq" -r --arg i "$id" --arg s "$scope" '[.[] | select(.id == $i)] | (map(select(.scope == $s)) + .)[0].installPath // empty')"
[ -n "$new" ] && new="$(real "$new")" && [ -d "$new" ] || die "claude plugin update $id ran, but Claude Code doesn't say where agent-bridge is now: start a Claude Code session once (its hook finds it)"
[ -z "$rel" ] || [ "$(ver_of "$new")" = "${rel#v}" ] || die "Claude Code installed agent-bridge $(ver_of "$new"), not the release ${rel#v}: look at it with claude plugin list"
tell_done "$(ver_of "$new")"
# The terminal command, on the new folder (what the session hook does at the next session, now)
bash "$new/lib/integrate/integrate.sh" install-cli --auto > /dev/null 2>&1 || true
echo "Updated: agent-bridge $mine -> $(ver_of "$new") ($id). The terminal command runs it now; Claude Code sessions open now load it after /reload-plugins."
