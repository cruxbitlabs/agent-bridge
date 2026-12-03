# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge activity journal, macOS/Linux (bash 3.2+, no jq needed). One journal per machine, for every project:
#
#   ${XDG_STATE_HOME:-~/.local/state}/agent-bridge/activity/
#     events-YYYYMMDD.jsonl    one JSON object per line, appended (kept 7 days, 20 MB a day at most)
#     sessions/<agent>-<id>.json   each agent session's latest state (working, waiting, idle, ended)
#     presence/<origin>.json   the last time each other machine used this one over the link
#
# An event: {"v":1,"ts":<epoch>,"machine":..,"src":"hook|peer|job|client","agent":..,"session":..,"origin":..,
#            "project":..,"branch":..,"kind":..,"name":..,"detail":..,"exit":..,"dur_s":..}
# Sourced by the client (bin/agent-bridge, hook.sh), and sent ahead of lib/peer/posix.sh to peers, whose job runner
# gets these functions too. Writes never fail the caller: a journal that can't be written is skipped.

abj_dir() { printf '%s/agent-bridge/activity' "${XDG_STATE_HOME:-$HOME/.local/state}"; }
# A JSON string literal: control characters dropped, quotes and backslashes escaped
abj_str() {
  printf '%s' "$1" | LC_ALL=C tr -d '\000-\010\013-\037\177' | awk 'BEGIN { ORS = ""; printf "\"" }
    { n = split($0, p, /\\/); s = p[1]; for (i = 2; i <= n; i++) s = s "\\\\" p[i]; $0 = s; gsub(/"/, "\\\""); gsub(/\t/, " "); if (NR > 1) printf " "; printf "%s", $0 } END { printf "\"" }'
}
# What could be a secret is masked before anything is written: key=value and key: value for secret-sounding keys,
# bearer tokens, well-known token shapes, private keys, credentials in URLs, and long opaque strings
abj_redact() {
  LC_ALL=C sed -E \
    -e 's/((pass(word|wd)?|secret|token|api[_-]?key|access[_-]?key|auth|credentials?|private[_-]?key)["'"'"']?[[:space:]]*[:=][[:space:]]*["'"'"']?)[^[:space:]"'"'"'&,;]+/\1***/Ig' \
    -e 's/(--?(pass(word|wd)?|token|secret|api[_-]?key|access[_-]?token|auth[_-]?token))[[:space:]]+[^[:space:]-][^[:space:]]*/\1 ***/Ig' \
    -e 's/(bearer|basic)[[:space:]]+[A-Za-z0-9._~+\/=-]+/\1 ***/Ig' \
    -e 's/(sk-|sk_live_|sk_test_|rk_live_|pk_live_)[A-Za-z0-9_-]{8,}/\1***/g' \
    -e 's/gh[pousr]_[A-Za-z0-9]{16,}/gh*_***/g' \
    -e 's/github_pat_[A-Za-z0-9_]{16,}/github_pat_***/g' \
    -e 's/xox[abprs]-[A-Za-z0-9-]{8,}/xox*-***/g' \
    -e 's/AKIA[0-9A-Z]{16}/AKIA***/g' \
    -e 's/AIza[0-9A-Za-z_-]{30,}/AIza***/g' \
    -e 's/-----BEGIN [A-Z ]*PRIVATE KEY-----.*/-----BEGIN PRIVATE KEY----- ***/g' \
    -e 's#(://[^/:@[:space:]]+):[^@/[:space:]]+@#\1:***@#g' \
    -e 's/[A-Za-z0-9+_-]{40,}={0,2}/***/g'
}
# One line of text, at most N characters (default 160), redacted
abj_short() { printf '%s' "$1" | head -1 | abj_redact | cut -c"1-${2:-160}"; }
abj_today() { date +%Y%m%d; }
# abj_add <src> <kind> <name> <detail> [<key> <value>]...: one event; keys: agent session origin project branch exit
# dur_s (numbers stay numbers). The machine is ABJ_MACHINE (this machine's agent-bridge name).
abj_add() {
  local d f src=$1 kind=$2 nm=$3 detail=$4 extra="" k v line
  shift 4
  while (( $# >= 2 )); do
    k=$1; v=$2; shift 2
    [ -n "$v" ] || continue
    case $k in exit|dur_s) [[ $v =~ ^-?[0-9]+$ ]] && extra+=",\"$k\":$v" ;; *) extra+=",\"$k\":$(abj_str "$v")" ;; esac
  done
  d="$(abj_dir)"
  { mkdir -p "$d" && chmod 700 "${d%/activity}" "$d"; } 2>/dev/null || return 0
  f="$d/events-$(abj_today).jsonl"
  if [ ! -f "$f" ]; then   # a new day: the journal keeps a week
    find "$d" -maxdepth 1 -name 'events-*.jsonl' -mtime +7 -exec rm -f {} + 2>/dev/null
  elif [ "$(wc -c < "$f" 2>/dev/null | tr -d ' ')" -gt 20971520 ]; then return 0; fi
  line="{\"v\":1,\"ts\":$(date +%s),\"machine\":$(abj_str "${ABJ_MACHINE:-?}"),\"src\":$(abj_str "$src"),\"kind\":$(abj_str "$kind"),\"name\":$(abj_str "$nm"),\"detail\":$(abj_str "$detail")$extra}"
  printf '%s\n' "$line" >> "$f" 2>/dev/null || true   # one short write: appends of a line this size don't interleave
  return 0
}
# abj_session <agent> <session id> <state> [<key> <value>]...: the session's latest state, replaced atomically.
# Keys: project branch cwd tool detail prompt started. "ended" sessions are dropped by readers after 10 minutes.
abj_session() {
  local d agent=$1 sid=$2 state=$3 f t k v body
  shift 3
  [[ $sid =~ ^[A-Za-z0-9._-]{1,80}$ && $agent =~ ^[a-z0-9-]{1,20}$ ]] || return 0
  d="$(abj_dir)/sessions"; { mkdir -p "$d"; } 2>/dev/null || return 0
  f="$d/$agent-$sid.json"
  body="\"agent\":$(abj_str "$agent"),\"session\":$(abj_str "$sid"),\"machine\":$(abj_str "${ABJ_MACHINE:-?}"),\"state\":$(abj_str "$state"),\"updated\":$(date +%s)"
  while (( $# >= 2 )); do k=$1; v=$2; shift 2; [ -n "$v" ] || continue; case $k in started) body+=",\"$k\":$v" ;; *) body+=",\"$k\":$(abj_str "$v")" ;; esac; done
  t="$f.tmp-$$"; printf '{%s}\n' "$body" > "$t" 2>/dev/null && mv -f "$t" "$f" 2>/dev/null
  return 0
}
# abj_presence <origin> <session> <op>: another machine used this one just now
abj_presence() {
  local d t
  [[ ${1:-} =~ ^[a-z0-9][a-z0-9-]{0,23}$ ]] || return 0
  d="$(abj_dir)/presence"; { mkdir -p "$d"; } 2>/dev/null || return 0
  t="$d/$1.json.tmp-$$"
  printf '{"origin":%s,"session":%s,"op":%s,"project":%s,"at":%s}\n' "$(abj_str "$1")" "$(abj_str "${2:-}")" "$(abj_str "${3:-}")" "$(abj_str "${4:-}")" "$(date +%s)" > "$t" 2>/dev/null \
    && mv -f "$t" "$d/$1.json" 2>/dev/null
  return 0
}
# abj_job <origin> <project> <job> <state> [<key> <value>]...: a job on this machine (from any machine, any project),
# for the monitor's JOBS. Keys: session step steps started exit (state: queued, running, done, failed, stopped)
abj_job() {
  local d f t o=$1 pr=$2 j=$3 st=$4 k v body
  shift 4
  [[ $o =~ ^[a-z0-9][a-z0-9-]{0,23}$ && $j =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || return 0
  d="$(abj_dir)/jobs"; { mkdir -p "$d"; } 2>/dev/null || return 0
  f="$d/$o-$(printf '%s' "$pr" | tr -c 'A-Za-z0-9._-' '_')-$j.json"
  body="\"origin\":$(abj_str "$o"),\"project\":$(abj_str "$pr"),\"job\":$(abj_str "$j"),\"machine\":$(abj_str "${ABJ_MACHINE:-?}"),\"state\":$(abj_str "$st"),\"updated\":$(date +%s)"
  while (( $# >= 2 )); do k=$1; v=$2; shift 2; [ -n "$v" ] || continue
    case $k in started|exit|steps) [[ $v =~ ^-?[0-9]+$ ]] && body+=",\"$k\":$v" ;; *) body+=",\"$k\":$(abj_str "$v")" ;; esac; done
  t="$f.tmp-$$"; printf '{%s}\n' "$body" > "$t" 2>/dev/null && mv -f "$t" "$f" 2>/dev/null
  return 0
}
# abj_snapshot <since epoch>: what a monitor reads, one tagged line each
#   NOW <epoch>
#   SESSION <json>    sessions updated in the last day (ended ones only for 10 minutes)
#   PRESENCE <json>   machines that used this one in the last day
#   JOB <json>        jobs here: running or queued ones, and those that ended in the last hour
#   EVENT <json>      events after <since> (today's and yesterday's files; the newest 400)
abj_snapshot() {
  local d since="${1:-0}" now f
  d="$(abj_dir)"; now=$(date +%s)
  [[ $since =~ ^[0-9]+$ ]] || since=0
  echo "NOW $now"
  for f in "$d"/sessions/*.json; do
    [ -f "$f" ] || continue
    awk -v now="$now" 'match($0, /"updated":[0-9]+/) { u = substr($0, RSTART + 10, RLENGTH - 10) + 0
        ended = ($0 ~ /"state":"ended"/); if (now - u < (ended ? 600 : 86400)) print "SESSION " $0 }' "$f" 2>/dev/null
    # sessions that ended long ago are removed
    [ -n "$(find "$f" -mmin +1440 2>/dev/null)" ] && rm -f "$f"
  done
  for f in "$d"/presence/*.json; do
    [ -f "$f" ] && awk -v now="$now" 'match($0, /"at":[0-9]+/) { if (now - substr($0, RSTART + 5, RLENGTH - 5) < 86400) print "PRESENCE " $0 }' "$f" 2>/dev/null
  done
  for f in "$d"/jobs/*.json; do
    [ -f "$f" ] || continue
    awk -v now="$now" 'match($0, /"updated":[0-9]+/) { u = substr($0, RSTART + 10, RLENGTH - 10) + 0
        open = ($0 ~ /"state":"(running|queued)"/); if (now - u < (open ? 604800 : 3600)) print "JOB " $0 }' "$f" 2>/dev/null
    [ -n "$(find "$f" -mmin +10080 2>/dev/null)" ] && rm -f "$f"
  done
  # events after <since>: yesterday's and today's files (ts is the first number after "ts":)
  local y; y="$(date -v-1d +%Y%m%d 2>/dev/null || date -d yesterday +%Y%m%d 2>/dev/null)"
  for f in "$d/events-$y.jsonl" "$d/events-$(abj_today).jsonl"; do
    [ -f "$f" ] && awk -v s="$since" 'match($0, /"ts":[0-9]+/) { if (substr($0, RSTART + 5, RLENGTH - 5) + 0 > s) print "EVENT " $0 }' "$f" 2>/dev/null
  done | tail -400
  return 0
}
