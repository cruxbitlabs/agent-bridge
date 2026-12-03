#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge serve --peer <name>: what a machine paired "messages only" may do here (macOS and Linux).
#
# Never run by hand. sshd runs it as the forced command of that machine's key (authorized_keys:
# command="... agent-bridge serve --peer <name>"), so whatever the other side asks for, this is what runs: this
# machine's own installed code, not a script the other side sent. It reads one request on stdin:
#
#   agent-bridge-serve/1
#   OP <ping|exchange|confirm|activity>
#   PROJECT <name>            ROOT <the project's first commit>     SESSION <the asking session's name>
#   INCOMING <base64>         IDS <ids>      REFUSED <ids>          SINCE <epoch>
#   WAIT <seconds>            (exchange: hold the answer up to that long, 45 at most, for a message to it)
#   END
#
# and answers as the peer side does for that operation (lib/peer/posix.sh). What it never takes from the request: who
# is asking (that is <name>, fixed by the key), where the project is (found here, by its first commit), the message
# rule, a shell command, a path. A request that isn't one (an ordinary client sends a script) is answered with
# SERVE_ONLY=1 and exit 78: that client then knows what this link is for.
#
# activity answers with less than it does for a fully paired machine: this machine's line and the state of the agent
# sessions in that one project. No tool calls, no prompts, no jobs, no other project.
set -eo pipefail
src="${BASH_SOURCE[0]}"
plugin="$(cd "$(dirname "$src")/../.." && pwd -P)"
fail() { echo "agent-bridge serve: $*" >&2; exit "${2:-2}"; }
q_sh() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }

peer=""
while (( $# )); do case $1 in --peer) peer="${2:-}"; shift; shift || true ;; *) shift ;; esac; done
[[ $peer =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || fail "sshd runs this, as the command of a key paired with --messages-only (serve --peer <name>)"
jq="$(command -v jq || true)"
if [ -z "$jq" ] && [ ! -x /usr/bin/jq ]; then   # (sshd gives a forced command a short PATH: the login shell's has the rest)
  lp="$("${SHELL:-/bin/sh}" -lc 'printf %s "$PATH"' < /dev/null 2>/dev/null || true)"; [ -z "$lp" ] || PATH="$lp"
  jq="$(command -v jq || true)"
fi
jq="${jq:-/usr/bin/jq}"
[ -n "$jq" ] && [ -x "$jq" ] || fail "jq is needed on this machine"
cfg="${AGENT_BRIDGE_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/agent-bridge/peers.json}"
self="${AGENT_BRIDGE_SELF:-$("$jq" -r '.self // empty' "$cfg" 2>/dev/null || true)}"
[ -n "$self" ] || self="$(hostname -s 2>/dev/null | tr 'A-Z' 'a-z' | tr -c 'a-z0-9-\n' '-' | sed 's/^-*//' | cut -c1-24)"

tmpd="$(mktemp -d "${TMPDIR:-/tmp}/agent-bridge-serve.XXXXXX")"
trap 'rm -rf "$tmpd"' EXIT
head -c 67108864 > "$tmpd/req" || true   # (64 MB: more than a full outbox of the largest messages)
IFS= read -r first < "$tmpd/req" || true
if [ "${first%$'\r'}" != "agent-bridge-serve/1" ]; then
  printf 'SERVE_ONLY=1\nSELF=%s\n' "$self"
  echo "agent-bridge: $self takes only messages from $peer (it is paired messages-only): messages, tasks, sessions and ping work; jobs, sync, run and the rest don't. Run 'agent-bridge <this peer> ping' once on $peer: it notes that." >&2
  exit 78
fi

op=""; project=""; root=""; session=""; incoming=""; ids=""; refused=""; since=0; wait=0; ended=""
while IFS=' ' read -r k v; do
  v="${v%$'\r'}"
  case ${k%$'\r'} in
    OP) op="$v" ;; PROJECT) project="$v" ;; ROOT) root="$v" ;; SESSION) session="$v" ;; INCOMING) incoming="$v" ;;
    IDS) ids="$v" ;; REFUSED) refused="$v" ;; SINCE) since="$v" ;; WAIT) wait="$v" ;; END) ended=1; break ;;
  esac
done < <(tail -n +2 "$tmpd/req")
[ -n "$ended" ] || fail "the request is cut short (no END)"
case $op in ping|exchange|confirm|activity) ;; *) fail "'$op' isn't offered to a machine paired messages-only (ping, exchange, confirm, activity are)" 78 ;; esac
[[ $project =~ ^[A-Za-z0-9._-]{0,64}$ ]] || fail "a project's name is letters, digits, . _ -"
[[ $root =~ ^([0-9a-f]{40,64})?$ ]] || fail "ROOT is a commit id"
[[ $session =~ ^[A-Za-z0-9._/-]{0,64}$ ]] || session=""
[[ $since =~ ^[0-9]{1,12}$ ]] || since=0
[[ $wait =~ ^[0-9]{1,2}$ ]] || wait=0
[[ $ids =~ ^[A-Za-z0-9\ -]*$ ]] || fail "IDS holds message ids"
[[ $refused =~ ^[A-Za-z0-9\ -]*$ ]] || fail "REFUSED holds message ids"
[[ $incoming =~ ^[A-Za-z0-9+/=]*$ ]] || fail "INCOMING is base64"

# One operation of this machine's own peer side, with the variables given here and nothing from the request but data
peer_side() { # <operation> [<VAR> <value>]...
  local o=$1 f="$tmpd/run.sh"; shift
  { printf 'AB_ORIGIN=%s\nAB_PEER=%s\nAB_SESSION=%s\nAB_PROJECT=%s\nAB_NAME=\nAB_SHELL=\nAB_FORCE=\n' \
      "$(q_sh "$peer")" "$(q_sh "$self")" "$(q_sh "$session")" "$(q_sh "$project")"
    while (( $# >= 2 )); do printf '%s=%s\n' "$1" "$(q_sh "$2")"; shift 2; done
    tr -d '\r' < "$plugin/lib/activity/journal.sh"; echo
    tr -d '\r' < "$plugin/lib/peer/posix.sh"; echo
    printf 'ab_op %s\n' "$(q_sh "$o")"; } > "$f"
  bash "$f" < /dev/null
}

# This machine's clone of the project, the one that holds its first commit: one of "serve": {"repos": [...]} in this
# machine's config, else the one found before, else (unless "serve": {"search": false}) one in the usual source folders
repo=""
if [ -n "$root" ]; then
  memo="${XDG_CACHE_HOME:-$HOME/.cache}/agent-bridge/serve/$root"
  has_root() { [ -n "$1" ] && { [ -d "$1/.git" ] || [ -f "$1/.git" ]; } && git -C "$1" cat-file -e "$root^{commit}" 2>/dev/null; }
  while IFS= read -r c; do
    case $c in "~") c="$HOME" ;; "~/"*) c="$HOME/${c#\~/}" ;; esac
    if has_root "$c"; then repo="$c"; break; fi
  done < <("$jq" -r '(.serve.repos // [])[] | strings' "$cfg" 2>/dev/null || true)
  if [ -z "$repo" ] && [ "$("$jq" -r '.serve.search' "$cfg" 2>/dev/null || true)" != false ]; then
    [ ! -f "$memo" ] || repo="$(head -1 "$memo")"
    if ! has_root "$repo"; then
      repo="$(peer_side locate_repo AB_REPO "" AB_ROOT_COMMIT "$root" 2>/dev/null | sed -n 's/^REPO //p' | head -1 || true)"
      if has_root "$repo"; then mkdir -p "${memo%/*}"; printf '%s\n' "$repo" > "$memo.tmp-$$" && mv -f "$memo.tmp-$$" "$memo"; else repo=""; fi
    fi
  fi
fi

case $op in
  ping) peer_side ping AB_REPO "$repo" ;;
  exchange)
    if [ -z "$repo" ]; then echo NOREPO; exit 0; fi   # (no clone of this project here: no mailbox, and none is made)
    peer_side exchange AB_REPO "$repo" AB_INCOMING "$incoming" AB_WAIT "$wait" AB_MSG_DEFS "$(tr -d '\r' < "$plugin/lib/msg/check.jq")" ;;
  confirm)
    [ -n "$repo" ] || exit 0
    peer_side confirm AB_REPO "$repo" AB_IDS "$ids" AB_REFUSED "$refused" ;;
  activity)
    rc=0; peer_side activity AB_REPO "$repo" AB_SINCE "$since" > "$tmpd/act" || rc=$?
    grep -E '^(MACHINE|NOW) ' "$tmpd/act" || true
    if [ -n "$repo" ]; then
      sed -n 's/^SESSION //p' "$tmpd/act" | "$jq" -c --arg p "${repo##*/}" 'select(type == "object" and .project == $p) | del(.prompt, .detail, .tool)' 2>/dev/null | sed 's/^/SESSION /' || true
    fi
    exit "$rc" ;;
esac
