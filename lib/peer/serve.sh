#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge serve --peer <name> [--safe]: what a machine paired "messages only" (or "safe") may do here (macOS and
# Linux).
#
# Never run by hand. sshd runs it as the forced command of that machine's key (authorized_keys:
# command="... agent-bridge serve --peer <name>"), so whatever the other side asks for, this is what runs: this
# machine's own installed code, not a script the other side sent. It reads one request on stdin:
#
#   agent-bridge-serve/1
#   OP <operation>
#   PROJECT <name>            ROOT <the project's first commit>     SESSION <the asking session's name>
#   INCOMING <base64>         IDS <ids>      REFUSED <ids>          SINCE <epoch>
#   WAIT <seconds>            (exchange: hold the answer up to that long, 45 at most, for a message to it)
#   VAR <name> <base64>       (an operation's own value, the safe tier's: taken only when that operation takes it,
#                             and only in the shape it takes; anything else is dropped)
#   END
#   (put: the file follows)
#
# and answers as the peer side does for that operation (lib/peer/posix.sh). What it never takes from the request: who
# is asking (that is <name>, fixed by the key), where the project is (found here, by its first commit), the message
# rule, a shell, a path, environment variables, the job runner. A request that isn't one (an ordinary client sends a
# script) is answered with SERVE_ONLY=1 (and TIER=) and exit 78: that client then knows what this link is for.
#
# Messages only: ping, exchange, confirm, activity. activity answers with less than it does for a fully paired machine:
# this machine's line and the state of the agent sessions in that one project.
#
# Safe (--safe, 0.10): also jobs, under rules this machine keeps whatever the request says.
#   - The code a job runs is this machine's installed runner, inside a sandbox (lib/job/sandbox.sh): a private home
#     (no SSH keys, no cloud or git credentials, no SSH agent), the owner's credential folders hidden, writes only to
#     the job's worktree, build folder and temp (macOS), and no network for a script the peer wrote.
#   - "build" and "test" (job --op) are found in the synced repo's own config (package.json, Cargo.toml, Makefile,
#     go.mod, Package.swift, pyproject.toml); they may use the network (package registries).
#   - Before a script runs, the deny rules (lib/job/deny.json) are checked: a push, a branch deleted, credentials read,
#     agent-bridge's or sshd's config touched is REJECTED, with the reason.
#   - status, ls, logs, wait, stop, result, sync (a git bundle in, as `put`), fetch (a bundle out, as `get`), get (a job's
#     file), rm_bundles. No run, no update-checkout, no clean.
#
# Every request is in this machine's audit log (audit/<day>.jsonl in its state folder): when, from which machine, the
# operation, a hash of what it was given (never the content), the decision, its exit code and duration. Each line
# carries the hash of the one before it, each day's last hash is signed (ssh-keygen -Y sign, a key of its own), and
# days older than 30 go.
set -eo pipefail
src="${BASH_SOURCE[0]}"
plugin="$(cd "$(dirname "$src")/../.." && pwd -P)"
fail() { echo "agent-bridge serve: $*" >&2; audit_end "${2:-2}" "rejected: $*"; exit "${2:-2}"; }
q_sh() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }

peer=""; safe=""
while (( $# )); do case $1 in --peer) peer="${2:-}"; shift; shift || true ;; --safe) safe=1; shift ;; *) shift ;; esac; done
tier=messages; [ -z "$safe" ] || tier=safe
jq="$(command -v jq || true)"
if [ -z "$jq" ] && [ ! -x /usr/bin/jq ]; then   # (sshd gives a forced command a short PATH: the login shell's has the rest)
  lp="$("${SHELL:-/bin/sh}" -lc 'printf %s "$PATH"' < /dev/null 2>/dev/null || true)"; [ -n "$lp" ] && PATH="$lp"
  jq="$(command -v jq || true)"
fi
jq="${jq:-/usr/bin/jq}"
cfg="${AGENT_BRIDGE_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/agent-bridge/peers.json}"
state="${XDG_STATE_HOME:-$HOME/.local/state}/agent-bridge"

# --- The audit log: one JSON line per request, chained by hash ---
sha() { if command -v shasum >/dev/null 2>&1; then shasum -a 256 | cut -d' ' -f1; else sha256sum | cut -d' ' -f1; fi; }
AUDIT_T0=$(date +%s); AUDIT_OP=""; AUDIT_ARGS=""; AUDIT_DONE=""
audit_end() { # <exit code> <decision>
  [ -z "$AUDIT_DONE" ] || return 0; AUDIT_DONE=1
  local d day f prev last line key
  d="$state/audit"; mkdir -p "$d" 2>/dev/null || return 0; chmod 700 "$d" 2>/dev/null || true
  day="$(date +%Y%m%d)"; f="$d/$day.jsonl"
  # (a new day: the last one's final hash is signed with this machine's audit key, and days older than 30 go)
  if [ ! -f "$f" ]; then
    last="$(ls "$d"/*.jsonl 2>/dev/null | tail -1)" || last=""   # (none yet: under pipefail ls's failure would end serve)
    if [ -n "$last" ]; then
      key="${XDG_CONFIG_HOME:-$HOME/.config}/agent-bridge/audit_ed25519"
      [ -f "$key" ] || ssh-keygen -q -t ed25519 -N '' -C agent-bridge-audit -f "$key" < /dev/null > /dev/null 2>&1 || true
      tail -1 "$last" | sha > "$last.end" 2>/dev/null && [ -f "$key" ] && ssh-keygen -Y sign -q -f "$key" -n agent-bridge-audit "$last.end" > /dev/null 2>&1 || true
    fi
    find "$d" -type f -mtime +30 -delete 2>/dev/null || true
  fi
  prev="$( [ -s "$f" ] && tail -1 "$f" | sha || { [ -n "${last:-}" ] && tail -1 "$last" | sha; } || echo genesis)"
  line="$("$jq" -cn --argjson ts "$(date +%s)" --arg from "$peer" --arg tier "$tier" --arg op "${AUDIT_OP:-?}" \
    --arg args "$(printf '%s' "$AUDIT_ARGS" | sha)" --arg decision "$2" --argjson rc "$1" --argjson ms $(( ($(date +%s) - AUDIT_T0) * 1000 )) --arg prev "$prev" \
    '{ts: $ts, from: $from, tier: $tier, op: $op, args_sha256: $args, decision: $decision, rc: $rc, ms: $ms, prev: $prev}' 2>/dev/null)" || return 0
  printf '%s\n' "$line" >> "$f" 2>/dev/null || true
}
# (the audit line is best effort: nothing in it may change the exit code the client reads, 78 above all)
trap 'rc=$?; audit_end "$rc" "$( [ "$rc" = 0 ] && echo ok || echo "exit $rc")" || true; rm -rf "${tmpd:-/nonexistent}"; exit "$rc"' EXIT

[[ $peer =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || fail "sshd runs this, as the command of a key paired with --messages-only (serve --peer <name>)"
[ -n "$jq" ] && [ -x "$jq" ] || fail "jq is needed on this machine"
self="${AGENT_BRIDGE_SELF:-$("$jq" -r '.self // empty' "$cfg" 2>/dev/null || true)}"
[ -n "$self" ] || self="$(hostname -s 2>/dev/null | tr 'A-Z' 'a-z' | tr -c 'a-z0-9-\n' '-' | sed 's/^-*//' | cut -c1-24)"

tmpd="$(mktemp -d "${TMPDIR:-/tmp}/agent-bridge-serve.XXXXXX")"
# The first two lines one by one (a put's file follows its header); the rest of any other request at once
IFS= read -r first || true
if [ "${first%$'\r'}" != "agent-bridge-serve/1" ]; then
  printf 'SERVE_ONLY=1\nTIER=%s\nSELF=%s\n' "$tier" "$self"
  echo "agent-bridge: $self takes only $( [ -n "$safe" ] && echo "messages and sandboxed jobs" || echo messages) from $peer (it is paired $tier): $( [ -n "$safe" ] && echo "messages, tasks, sessions, ping, sync, jobs (in a sandbox), logs, fetch and get work; run, update-checkout and clean don't" || echo "messages, tasks, sessions and ping work; jobs, sync, run and the rest don't"). Run 'agent-bridge <this peer> ping' once on $peer: it notes that." >&2
  AUDIT_OP="(script)"; exit 78
fi
IFS= read -r second || true
if [ "${second%$'\r'}" = "OP put" ]; then
  { printf '%s\n' "$second"; while IFS= read -r l; do printf '%s\n' "$l"; [ "${l%$'\r'}" != END ] || break; done; } > "$tmpd/req"
  put_data=1
else
  { printf '%s\n' "$second"; head -c 67108864; } > "$tmpd/req" || true   # (64 MB: more than a full outbox of the largest messages)
  put_data=""
fi

op=""; project=""; root=""; session=""; incoming=""; ids=""; refused=""; since=0; wait=0; ended=""
declare -a vars=()
while IFS=' ' read -r k v; do
  v="${v%$'\r'}"
  case ${k%$'\r'} in
    OP) op="$v" ;; PROJECT) project="$v" ;; ROOT) root="$v" ;; SESSION) session="$v" ;; INCOMING) incoming="$v" ;;
    IDS) ids="$v" ;; REFUSED) refused="$v" ;; SINCE) since="$v" ;; WAIT) wait="$v" ;; VAR) vars+=("$v") ;; END) ended=1; break ;;
  esac
done < "$tmpd/req"
AUDIT_OP="$op"; AUDIT_ARGS="$(cat "$tmpd/req")"
[ -n "$ended" ] || fail "the request is cut short (no END)"
msg_ops="ping exchange confirm activity"
safe_ops="status ls logs wait stop result sync_prep sync job_start fetch_prep rm_bundles locate put get artifact_prep artifact_take artifact_cut"
case " $msg_ops " in *" $op "*) ;; *)
  if [ -z "$safe" ]; then fail "'$op' isn't offered to a machine paired messages-only (ping, exchange, confirm, activity are)" 78; fi
  case " $safe_ops " in *" $op "*) ;; *) fail "'$op' isn't offered to a machine paired safe (messages, sync, sandboxed jobs, logs, fetch and get are)" 78 ;; esac ;;
esac
[[ $project =~ ^[A-Za-z0-9._-]{0,64}$ ]] || fail "a project's name is letters, digits, . _ -"
[[ $root =~ ^([0-9a-f]{40,64})?$ ]] || fail "ROOT is a commit id"
[[ $session =~ ^[A-Za-z0-9._/-]{0,64}$ ]] || session=""
[[ $since =~ ^[0-9]{1,12}$ ]] || since=0
[[ $wait =~ ^[0-9]{1,2}$ ]] || wait=0
[[ $ids =~ ^[A-Za-z0-9\ -]*$ ]] || fail "IDS holds message ids"
[[ $refused =~ ^[A-Za-z0-9\ -]*$ ]] || fail "REFUSED holds message ids"
[[ $incoming =~ ^[A-Za-z0-9+/=]*$ ]] || fail "INCOMING is base64"

# The safe tier's values: each taken only for an operation that takes it, and only in its shape (the rest is dropped)
allow_var() { # <op> <name> <value>
  case "$1:$2" in
    *:AB_NAME) [[ $3 =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] ;;
    status:AB_QUICK|logs:AB_FOLLOW|job_start:AB_FAIL_FAST|job_start:AB_BG|sync:AB_FORCE) [[ $3 =~ ^[01]?$ ]] ;;
    sync_prep:AB_SHA|sync:AB_SHA) [[ $3 =~ ^[0-9a-f]{40,64}$ ]] ;;
    sync:AB_TMPREF) [[ $3 =~ ^refs/agent-bridge/sync-[a-z0-9-]{1,64}$ ]] ;;
    job_start:AB_USER_B64|job_start:AB_EXPECT_B64) [[ $3 =~ ^[A-Za-z0-9+/=]*$ ]] && (( ${#3} <= 1048576 )) ;;
    job_start:AB_REPLY_TO|job_start:AB_TASK) [[ $3 =~ ^[A-Za-z0-9-]{0,128}$ ]] ;;
    job_start:AB_TASK_FLOOR) [[ $3 =~ ^[0-9]{1,12}$ ]] ;;
    job_start:AB_OPNAME) [[ $3 =~ ^(build|test)?$ ]] ;;
    logs:AB_LINES|wait:AB_LIMIT) [[ $3 =~ ^[0-9]{1,6}$ ]] ;;
    logs:AB_STEP) [[ $3 =~ ^[A-Za-z0-9._-]{0,64}$ ]] ;;
    locate:AB_PATH|get:AB_PATH) [[ $3 =~ ^[A-Za-z0-9._@/+-]+$ ]] && (( ${#3} <= 300 )) && [[ $3 != *..* ]] && [[ $3 != /* ]] ;;
    put:AB_KIND|get:AB_KIND) [[ $3 =~ ^(bundle|back|file)$ ]] ;;
    artifact_take:AB_COMMIT|artifact_cut:AB_COMMIT) [[ $3 =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]] ;;
    artifact_take:AB_ID|artifact_cut:AB_ID|rm_bundles:AB_ID) [[ $3 =~ ^[0-9a-f]{16}$ ]] ;;
    exchange:AB_SIGNKEY) [[ $3 =~ ^ssh-ed25519\ AAAA[A-Za-z0-9+/]{20,100}=*$ ]] ;;   # (the asker's signing key: D2)
    exchange:AB_ESIGS|exchange:AB_SYNC|exchange:AB_WANT|exchange:AB_EVENTS|exchange:AB_FORWARD|exchange:AB_RELAYED) [[ $3 =~ ^[A-Za-z0-9+/=]*$ ]] && (( ${#3} <= 16777216 )) ;;
    *) return 1 ;;
  esac
}
declare -a opvars=()
name=""; kind=""; opname=""; script_b64=""; path=""
for v in ${vars[@]+"${vars[@]}"}; do
  n="${v%% *}"; b="${v#* }"; [ "$b" != "$v" ] || b=""
  [[ $b =~ ^[A-Za-z0-9+/=]*$ ]] || continue
  val="$(printf '%s' "$b" | base64 --decode 2>/dev/null)" || continue
  allow_var "$op" "$n" "$val" || continue
  case $n in AB_NAME) name="$val" ;; AB_KIND) kind="$val" ;; AB_OPNAME) opname="$val" ;; AB_USER_B64) script_b64="$val" ;; AB_PATH) path="$val" ;; esac
  opvars+=("$n" "$val")
done

# One operation of this machine's own peer side, with the variables given here and nothing from the request but data
peer_side() { # <operation> [<VAR> <value>]...
  local o=$1 f="$tmpd/run.sh"; shift
  { printf 'AB_ORIGIN=%s\nAB_PEER=%s\nAB_SESSION=%s\nAB_PROJECT=%s\nAB_SHELL=\nAB_FORCE=\nAB_ENV_B64=\nAB_BUILD_ROOT=\n' \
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

# The deny rules (lib/job/deny.json): a script a peer wrote is checked against them before anything runs
deny_check() { # <script>: prints why, when a rule matches
  "$jq" -r --arg s "$1" '.[] | select(.pattern as $p | $s | test($p; "i")) | .why' "$plugin/lib/job/deny.json" 2>/dev/null | head -1
}

case $op in
  ping) if [ -n "$safe" ]; then peer_side ping AB_REPO "$repo" AB_CAPS safe; else peer_side ping AB_REPO "$repo"; fi
    echo "TIER=$tier" ;;   # (what this link is now: a client that noted another one notes this)   # (what it can build with: a safe peer only, from this tier, never from the request)
  exchange)
    if [ -z "$repo" ]; then echo NOREPO; exit 0; fi   # (no clone of this project here: no mailbox, and none is made)
    peer_side exchange AB_REPO "$repo" AB_INCOMING "$incoming" AB_WAIT "$wait" AB_MSG_DEFS "$(tr -d '\r' < "$plugin/lib/msg/check.jq")" ${opvars[@]+"${opvars[@]}"} ;;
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
  # --- the safe tier ---
  put)   # a git bundle for sync, into this project's bundles folder under the asking machine's name
    [ -n "$repo" ] || fail "no clone of this project here"
    [ -n "$name" ] && [ "$kind" = bundle ] && [ -n "$put_data" ] || fail "put takes a bundle for a job (AB_KIND bundle, AB_NAME)"
    d="$repo/.claude/agent-bridge/bundles"; mkdir -p "$d"
    head -c 4294967296 > "$d/$peer-$name.bundle.part" && mv -f "$d/$peer-$name.bundle.part" "$d/$peer-$name.bundle"   # (4 GB at most)
    ;;
  get)   # a bundle fetch made (back), or a job's file (located by this machine's own code)
    [ -n "$repo" ] && [ -n "$name" ] || fail "get takes a job (AB_NAME)"
    case $kind in
      back) f="$repo/.claude/agent-bridge/bundles/$peer-$name-back.bundle" ;;
      file) [ -n "$path" ] || fail "get file takes AB_PATH"
            f="$(peer_side locate AB_REPO "$repo" AB_NAME "$name" AB_PATH "$path" | sed -n 's/^FOUND=//p' | head -1)" ;;
      *) fail "get takes AB_KIND back or file" ;;
    esac
    [ -n "$f" ] && [ -f "$f" ] || fail "no such file" 4
    cat -- "$f" ;;
  job_start)
    [ -n "$repo" ] || fail "no clone of this project here"
    [ "$(uname -s)" = Darwin ] || command -v unshare > /dev/null 2>&1 || fail "jobs on the safe tier need a sandbox: this machine has no sandbox-exec or unshare"
    net=1
    if [ -z "$opname" ]; then
      # a script the peer wrote: the deny rules first, then no network in the sandbox
      why="$(deny_check "$(printf '%s' "$script_b64" | base64 --decode 2>/dev/null)")"
      [ -z "$why" ] || { echo "REJECTED $why"; fail "the job's script is refused: $why" 77; }
      net=0
    fi
    peer_side job_start AB_REPO "$repo" ${opvars[@]+"${opvars[@]}"} AB_SANDBOX 1 AB_NET "$net" \
      AB_F_RUNNER "$(base64 < "$plugin/lib/job/runner.sh" | tr -d '\n')" AB_F_STEP "$(base64 < "$plugin/lib/job/step.sh" | tr -d '\n')" \
      AB_F_SUMMARY "$(base64 < "$plugin/lib/job/summary.awk" | tr -d '\n')" AB_F_SANDBOX "$(base64 < "$plugin/lib/job/sandbox.sh" | tr -d '\n')" ;;
  status|ls|logs|wait|stop|result|sync_prep|sync|fetch_prep|rm_bundles|locate|artifact_prep|artifact_take|artifact_cut)
    [ -n "$repo" ] || { [ "$op" = status ] || fail "no clone of this project here"; }
    peer_side "$op" AB_REPO "$repo" ${opvars[@]+"${opvars[@]}"} ;;
esac
