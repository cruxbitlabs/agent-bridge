# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge, peer side for macOS and Linux (bash 3.2 or later).
#
# Never run by hand. A client (bin/agent-bridge or bin/agent-bridge.ps1) sends this file over SSH, after a preamble of
# AB_* variables, and ends it with `ab_op <operation>`. Every operation works only inside this machine's copy of the
# project ($AB_REPO): job worktrees in .claude/worktrees/bridge-<origin>-<job> on branch bridge/<origin>/<job>-wt (base
# bridge/<origin>/<job>), each marked with an "agent-bridge-job" file in its own git dir; build folders
# bridge-<origin>-<job>; job logs and messages in .claude/agent-bridge/. The owner's checkout (its branch, index and
# working tree) is never touched, and nothing without the bridge-<origin>- prefix is ever removed. The one exception is
# checkout_update (the client's update-checkout): it moves origin/<branch> forward and fast-forwards <branch> when
# that branch is checked out with no uncommitted changes to tracked files, and otherwise changes nothing.
#
# Variables: AB_REPO AB_ORIGIN (the client machine's name, the job prefix) AB_PEER (this machine's name, as the client
# knows it) AB_NAME (job) AB_SESSION AB_SHELL AB_BUILD_ROOT AB_JOBS AB_CARGO_TARGET AB_ENV_B64
# AB_ROOT_COMMIT, and per operation the ones named there.
set -o pipefail
shopt -s nullglob

ab_fail() { printf 'peer %s: %s\n' "${AB_PEER:-?}" "$1" >&2; exit "${2:-2}"; }
ab_expand() { case $1 in "~") printf '%s' "$HOME" ;; "~/"*) printf '%s/%s' "$HOME" "${1#\~/}" ;; *) printf '%s' "$1" ;; esac; }
ab_b64d() { base64 --decode 2>/dev/null; }
ab_unb64() { printf '%s' "$1" | ab_b64d; }

# ab_box: the mailbox (and the clone) an operation is about, from AB_REPO and AB_MACHINE (also once per mailbox by hold)
ab_box() {
  repo="$(ab_expand "${AB_REPO:-}")"
  bridge="$repo/.claude/agent-bridge"   # job logs, bundles in transit, build folders
  # The mailbox is in the clone's own git folder, where no repository can put a file (without a clone: a folder that
  # isn't there, so nothing is read or made)
  mail="$( [ -z "$repo" ] || git -C "$repo" rev-parse --git-common-dir 2>/dev/null)"
  case $mail in "") mail="$repo/.git/agent-bridge-mail" ;; /*) mail="${mail%/}/agent-bridge-mail" ;; *) mail="$repo/${mail%/}/agent-bridge-mail" ;; esac
  # Mail that isn't about a project (the client's --machine): this machine's own mailbox, in the user's state folder
  [ -z "${AB_MACHINE:-}" ] || mail="${XDG_STATE_HOME:-$HOME/.local/state}/agent-bridge/mail"
}
ab_box
pfx="$AB_ORIGIN"
name="${AB_NAME:-}"
os="$(uname -s)"
# shellcheck disable=SC2034   # read by the journal's functions (lib/activity/journal.sh comes ahead of this file)
ABJ_MACHINE="${AB_PEER:-?}"   # this machine, in its activity journal

# The login shell's PATH (cargo, node and the rest), without running its interactive startup files
ab_login_shell() {
  local s="${AB_SHELL:-}"
  if [ -z "$s" ]; then case "${SHELL:-}" in */zsh|*/bash|*/sh) s=$SHELL ;; *) s=bash ;; esac; fi
  printf '%s' "$s"
}
lp="$("$(ab_login_shell)" -lc 'printf %s "$PATH"' < /dev/null 2>/dev/null)" && [ -n "$lp" ] && PATH="$lp"
export GIT_TERMINAL_PROMPT=0 GCM_INTERACTIVE=never

# The mailbox and the job folders beside it are made here by agent-bridge, never brought in by the repository: a clone
# that tracks files under .claude/agent-bridge could carry planted messages, counters or job results
ab_tracked() { [ -n "${AB_REPO:-}" ] && [ -n "$(git -C "$repo" ls-files -- .claude/agent-bridge 2>/dev/null | head -1)" ]; }
AB_TRACKED="the repository at $repo tracks files under .claude/agent-bridge/ (git ls-files .claude/agent-bridge lists them). A mailbox is made on each machine, never brought in by a repository, so agent-bridge doesn't use this one. Look at those files; to use a mailbox here, the repository must stop tracking that folder"
# The mailbox was in .claude/agent-bridge/ before 0.5: what is there is brought over, folder by folder (the same as the
# client's mail_move_old; never from a repository: ab_op stops before this when git tracks that folder). Nothing is
# ever removed but the emptied folders themselves (rmdir).
ab_mail_move_old() {
  local d f o
  [ -d "$bridge/"inbox ] || [ -d "$bridge/"outbox ] || [ -d "$bridge/"tasks ] || [ -d "$bridge/"sent ] || [ -d "$bridge/"archive ] || return 0
  ! ab_tracked || return 0
  for d in inbox read archive outbox sent status tasks seq rejected refused acked acks-sent; do
    o="$bridge/$d"; [ -d "$o" ] || continue
    mkdir -p "$mail/$d"
    if [ "$d" = outbox ]; then
      for f in "$o"/*; do [ -d "$f" ] || continue; mkdir -p "$mail/$d/${f##*/}"; mv -n "$f"/* "$mail/$d/${f##*/}/" 2>/dev/null; rmdir "${f:?}" 2>/dev/null; done
    else mv -n "$o"/* "$mail/$d/" 2>/dev/null; fi
    rmdir "${o:?}" 2>/dev/null
  done
  for f in folded.log rejected.log refused.log; do o="$bridge/$f"; [ ! -f "$o" ] || { cat "$o" >> "$mail/$f" && mv -f "$o" "$mail/.old-$f"; }; done
  return 0
}
ab_init() {
  if [ -n "${AB_MACHINE:-}" ]; then
    mkdir -p "$mail/"inbox "$mail/"read "$mail/"archive "$mail/"outbox "$mail/"sent "$mail/"status || ab_fail "can't create $mail"
    return 0
  fi
  mkdir -p "$bridge/jobs" "$bridge/bundles" || ab_fail "can't create $bridge"
  if [ -d "$repo/.git" ] || [ -f "$repo/.git" ]; then
    mkdir -p "$mail/"inbox "$mail/"read "$mail/"archive "$mail/"outbox "$mail/"sent "$mail/"status || ab_fail "can't create $mail"
    ab_mail_move_old
  fi
  [ -f "$bridge/.gitignore" ] || printf '%s\n' '# agent-bridge: job logs, messages and bundles. Never committed.' '*' > "$bridge/.gitignore"
}
wt_of() { printf '%s' "$repo/.claude/worktrees/bridge-$pfx-$1"; }
br_of() { printf 'bridge/%s/%s' "$pfx" "$1"; }   # the base branch: what the client last synced
jd_of() { printf '%s' "$bridge/jobs/$pfx-$1"; }
bd_root() { if [ -n "${AB_BUILD_ROOT:-}" ]; then ab_expand "$AB_BUILD_ROOT"; else printf '%s' "$bridge/build"; fi; }
bd_of() { printf '%s/bridge-%s-%s' "$(bd_root)" "$pfx" "$1"; }
# A job worktree counts only when git agrees it is a worktree of its own: a leftover folder (after `git worktree prune`,
# say) would make `git -C` fall through to the owner's checkout. And it must be this origin's: on its branch.
wt_real() { local wt; wt="$(wt_of "$1")"; [ -d "$wt" ] && [ "$(git -C "$wt" rev-parse --show-toplevel 2>/dev/null)" = "$(cd "$wt" && pwd -P)" ]; }
wt_check() { # 0 = this origin's worktree is there, 1 = no folder; anything else fails
  local wt; wt="$(wt_of "$1")"
  [ -e "$wt" ] || return 1
  wt_real "$1" || ab_fail "$wt is a leftover folder, not a git worktree. Look at it, remove it by hand, and sync again"
  [ "$(git -C "$wt" symbolic-ref -q --short HEAD 2>/dev/null)" = "$(br_of "$1")-wt" ] \
    || ab_fail "$wt isn't on $(br_of "$1")-wt: another machine's job (machine names must not be a dash-prefix of each other), or changed by hand"
  return 0
}
jd_check() { local jd; jd="$(jd_of "$1")"; [ ! -d "$jd" ] || [ "$(cat "$jd/origin" 2>/dev/null)" = "$pfx" ] || ab_fail "$jd belongs to another machine (machine names must not be a dash-prefix of each other)"; }
need_repo() { [ -d "$repo/.git" ] || [ -f "$repo/.git" ] || ab_fail "no git repo at $repo (the peer's \"repo\" in the agent-bridge config)"; }

# run with a wall-clock limit; 124 when it was killed
ab_limit() {
  local t=$1; shift
  "$@" &
  local pid=$! rc=0
  ( sleep "$t"; kill -TERM "$pid" 2>/dev/null ) > /dev/null 2>&1 &
  local dog=$!
  wait "$pid" || rc=$?
  if kill -0 "$dog" 2>/dev/null; then kill "$dog" 2>/dev/null; wait "$dog" 2>/dev/null; else rc=124; fi
  return $rc
}

ab_state() {
  local jd p
  jd="$(jd_of "$1")"
  [ -d "$jd" ] || { echo none; return; }
  [ -e "$jd/stopped" ] && { echo stopped; return; }
  [ -s "$jd/exit" ] && { echo "exit=$(cat "$jd/exit")"; return; }
  if [ -s "$jd/pid" ]; then
    p="$(cat "$jd/pid")"
    grep -q 'runner\.sh' <<< "$(ps -p "$p" -o command= 2>/dev/null)" && { echo running; return; }
  fi
  [ -e "$jd/started" ] && echo died || echo none
}
ab_code_of() { case $1 in exit=*) echo "${1#exit=}" ;; stopped) echo 143 ;; *) echo 125 ;; esac; }

# This origin's jobs: worktrees on branch bridge/<origin>/<job>-wt, and job folders marked with this origin
ab_job_names() {
  local d n
  {
    for d in "$repo/.claude/worktrees/bridge-$pfx-"*; do
      [ -d "$d" ] || continue; n="${d##*/}"; n="${n#bridge-"$pfx"-}"
      [ "$(git -C "$d" symbolic-ref -q --short HEAD 2>/dev/null)" = "$(br_of "$n")-wt" ] && echo "$n"
    done
    for d in "$bridge/jobs/$pfx-"*; do
      [ -d "$d" ] || continue; n="${d##*/}"; n="${n#"$pfx"-}"
      [ "$(cat "$d/origin" 2>/dev/null)" = "$pfx" ] && echo "$n"
    done
  } | sort -u
}
ab_kb() { if [ -e "$1" ]; then du -sk "$1" 2>/dev/null | awk '{ print $1 }'; else echo 0; fi; }
ab_gb() { awk -v k="${1:-0}" 'BEGIN { printf "%.1f", k / 1048576 }'; }
ab_job_line() {
  local n=$1 wt jd line ahead f steps=""
  wt="$(wt_of "$n")"; jd="$(jd_of "$n")"
  line="job=$n state=$(ab_state "$n")"
  [ "$line" != "job=$n state=running" ] || [ ! -e "$jd/queued" ] || line="job=$n state=queued"   # running, waiting for a slot (max_jobs)
  if wt_real "$n"; then
    ahead="$(git -C "$wt" rev-list --count "$(br_of "$n")..HEAD" 2>/dev/null)" || ahead='?'
    line="$line branch=$(git -C "$wt" branch --show-current) head=$(git -C "$wt" rev-parse --short HEAD) ahead=$ahead dirty=$(git -C "$wt" status --porcelain | wc -l | tr -d ' ')"
  else
    line="$line worktree=none"
  fi
  for f in "$jd"/steps/*.exit; do b="${f##*/}"; steps="$steps${steps:+,}${b%.exit}:$(cat "$f")"; done
  [ -z "$steps" ] || line="$line steps=$steps"
  line="$line build_gb=$(ab_gb "$(ab_kb "$(bd_of "$n")")")"
  if [ -n "${2:-}" ]; then
    line="$line wt_gb=$(ab_gb "$(ab_kb "$wt")")"
    [ -s "$jd/started" ] && line="$line started=$(cat "$jd/started")"
    wt_real "$n" && line="$line subject=\"$(git -C "$wt" log -1 --format=%s | tr -d '"\\')\""
  fi
  printf '%s\n' "$line"
}
ab_unread() { local f n=0 b; for f in "$mail"/inbox/*.json; do b="${f##*/}"; [ -e "$mail/read/${b%.json}" ] || n=$((n + 1)); done; echo $n; }
ab_count() { pgrep -x "$1" 2>/dev/null | wc -l | tr -d ' '; }
ab_machine_line() {
  local cpu idle total1 total2 idle1 idle2 cores ram_total ram_free fp swap disk load running=0 out=0 n f hn
  if [ "$os" = Darwin ]; then
    cores="$(sysctl -n hw.ncpu)"
    if [ "${AB_QUICK:-0}" = 1 ]; then   # pick and top: the 1-minute load average stands in for a 1-second CPU sample
      cpu="$(sysctl -n vm.loadavg 2>/dev/null | awk -v c="$cores" '{ v = 100 * $2 / (c ? c : 1); if (v > 100) v = 100; printf "%d", v + 0.5 }')"
    else
      idle="$(top -l 2 -s 1 -n 0 2>/dev/null | awk '/CPU usage/ { v = $7 } END { sub("%", "", v); print v + 0 }')"
      cpu="$(awk -v i="${idle:-0}" 'BEGIN { printf "%d", 100 - i + 0.5 }')"
    fi
    ram_total="$(sysctl -n hw.memsize | awk '{ printf "%.1f", $1 / 1073741824 }')"
    ram_free="$(vm_stat | awk '/page size of/ { ps = $8 } /Pages free/ { f = $3 } /Pages inactive/ { i = $3 } /Pages speculative/ { s = $3 } END { printf "%.1f", (f + i + s) * ps / 1073741824 }')"
    fp="$(memory_pressure -Q 2>/dev/null | awk -F': ' '/free percentage/ { sub("%", "", $2); print $2 + 0 }')"
    swap="$(sysctl -n vm.swapusage | awk '{ gsub("M", "", $6); printf "%.1f", $6 / 1024 }')"
    hn="$(scutil --get LocalHostName 2>/dev/null || hostname -s)"
  else
    cores="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN)"
    if [ "${AB_QUICK:-0}" = 1 ]; then   # pick and top: the 1-minute load average stands in for a 1-second CPU sample
      cpu="$(awk -v c="$cores" '{ v = 100 * $1 / (c ? c : 1); if (v > 100) v = 100; printf "%d", v + 0.5 }' /proc/loadavg 2>/dev/null)"
    else
      read -r _ a b c idle1 e f2 g _ < /proc/stat; total1=$((a + b + c + idle1 + e + f2 + g))
      sleep 1
      read -r _ a b c idle2 e f2 g _ < /proc/stat; total2=$((a + b + c + idle2 + e + f2 + g))
      cpu=$(( total2 > total1 ? 100 - 100 * (idle2 - idle1) / (total2 - total1) : 0 ))
    fi
    eval "$(awk '/^MemTotal:/ { t = $2 } /^MemAvailable:/ { a = $2 } /^SwapTotal:/ { st = $2 } /^SwapFree:/ { sf = $2 }
      END { printf "ram_total=%.1f ram_free=%.1f fp=%d swap=%.1f", t / 1048576, a / 1048576, (t ? 100 * a / t : 0), (st - sf) / 1048576 }' /proc/meminfo)"
    hn="$(hostname -s 2>/dev/null || hostname)"
  fi
  disk="$(df -Pk "${repo:-$HOME}" 2>/dev/null | awk 'NR == 2 { printf "%.0f", $4 / 1048576 }')"
  for n in $(ab_job_names); do [ "$(ab_state "$n")" = running ] && running=$((running + 1)); done
  for f in "$mail"/outbox/*/*.json; do out=$((out + 1)); done
  local rustc; rustc="$(ab_count rustc)"
  # More of the machine, for status and pick: load averages, power, heat, GPU, the build disk, uptime, top processes
  local l1=- l5=- l15=- ac=- bat=- thr=- gu=- gmu=- gmt=- bfree up=0 top bt
  if [ "$os" = Darwin ]; then
    read -r l1 l5 l15 <<< "$(sysctl -n vm.loadavg 2>/dev/null | tr -d '{}')"
    bt="$(pmset -g batt 2>/dev/null)"
    case $bt in *"'AC Power'"*) ac=1 ;; *"'Battery Power'"*) ac=0 ;; esac
    bat="$(printf '%s' "$bt" | grep -oE '[0-9]+%' | head -1 | tr -d %)"; [ -n "$bat" ] || bat=-
    thr="$(pmset -g therm 2>/dev/null | awk -F'= *' '/CPU_Speed_Limit/ { print ($2 + 0 < 100) ? 1 : 0; f = 1 } END { if (!f) print 0 }')"
    up=$(( $(date +%s) - $(sysctl -n kern.boottime 2>/dev/null | sed -E 's/^[^0-9]*([0-9]+).*/\1/') ))
    top="$(ps -Ao pcpu=,comm= -r 2>/dev/null | head -3 | awk '{ n = $2; sub(".*/", "", n); gsub(/[^A-Za-z0-9._-]/, "", n); printf "%s%s:%d", (NR > 1 ? "," : ""), n, $1 + 0.5 }')"
  else
    read -r l1 l5 l15 _ < /proc/loadavg 2>/dev/null
    for bt in /sys/class/power_supply/*; do
      case "$(cat "$bt/type" 2>/dev/null)" in Mains) [ "$(cat "$bt/online" 2>/dev/null)" = 1 ] && ac=1 || { [ "$ac" = 1 ] || ac=0; } ;; Battery) bat="$(cat "$bt/capacity" 2>/dev/null || echo -)" ;; esac
    done
    [ -e /sys/class/power_supply ] && [ "$ac" = - ] && [ "$bat" = - ] && ac=1   # a desktop: no battery, no supply listed
    up="$(awk '{ printf "%d", $1 }' /proc/uptime 2>/dev/null)"
    top="$(ps -eo pcpu=,comm= --sort=-pcpu 2>/dev/null | head -3 | awk '{ n = $2; gsub(/[^A-Za-z0-9._-]/, "", n); printf "%s%s:%d", (NR > 1 ? "," : ""), n, $1 + 0.5 }')"
  fi
  if command -v nvidia-smi > /dev/null 2>&1; then
    read -r gu gmu gmt <<< "$(nvidia-smi --query-gpu=utilization.gpu,memory.used,memory.total --format=csv,noheader,nounits 2>/dev/null | head -1 | awk -F', *' '{ printf "%d %.1f %.1f", $1, $2 / 1024, $3 / 1024 }')"
    [ -n "$gu" ] || { gu=-; gmu=-; gmt=-; }
  fi
  if [ -n "$repo" ] || [ -n "${AB_BUILD_ROOT:-}" ]; then bfree="$(mkdir -p "$(bd_root)" 2>/dev/null; df -Pk "$(bd_root)" 2>/dev/null | awk 'NR == 2 { printf "%.0f", $4 / 1048576 }')"
  else bfree=""; fi   # (no repo: activity, ping; nothing is made under /)
  if [ "${cpu:-0}" -ge 70 ] || [ "${fp:-100}" -lt 15 ]; then load=heavy; elif [ "${cpu:-0}" -ge 20 ] || [ "$rustc" -gt 0 ]; then load=busy; else load=idle; fi
  # The smoke test's fake peers are this machine: its own load and power must not decide what pick does there
  # (only an environment variable of a local run: nothing over SSH sets it)
  if [ -n "${AGENT_BRIDGE_TEST_LOAD:-}" ]; then load=$AGENT_BRIDGE_TEST_LOAD; ac=1; fi
  local sd slots=0 sp; sd="${TMPDIR:-/tmp}/agent-bridge-slots-$(id -u)"
  for sp in "$sd"/*/pid; do kill -0 "$(cat "$sp" 2>/dev/null)" 2>/dev/null && slots=$((slots + 1)); done
  printf 'host=%s os=%s name=%s cpu_pct=%s cores=%s ram_total_gb=%s ram_free_gb=%s mem_free_pct=%s swap_used_gb=%s disk_free_gb=%s cargo=%s rustc=%s node=%s jobs_running=%s load=%s unread=%s outbox=%s load1=%s load5=%s load15=%s ac=%s battery_pct=%s throttled=%s gpu_util=%s gpu_mem_used_gb=%s gpu_mem_total_gb=%s build_free_gb=%s uptime_h=%s max_jobs=%s slots_used=%s top=%s%s\n' \
    "$AB_PEER" "$( [ "$os" = Darwin ] && echo macos || echo linux )" "$hn" "$cpu" "$cores" "$ram_total" "$ram_free" "${fp:-?}" "$swap" \
    "$disk" "$(ab_count cargo)" "$rustc" "$(ab_count node)" "$running" "$load" "$(ab_unread)" "$out" \
    "${l1:--}" "${l5:--}" "${l15:--}" "$ac" "$bat" "${thr:--}" "$gu" "$gmu" "$gmt" "${bfree:--}" "$(( ${up:-0} / 3600 ))" "${AB_MAX_JOBS:--}" "$slots" "${top:--}" "$( [ -z "${AB_CAPS:-}" ] || printf ' caps=%s' "$(ab_caps)")"
}
# What this machine can build with (E1), for the asker's pick --has and pool --needs: only when its client asks
# (AB_CAPS=full from a full link; serve sets AB_CAPS=safe itself on a safe link, and nothing on a messages-only one).
# Presence only, with the PATH jobs get (the login shell's, set above): nothing is run but xcode-select -p, which
# prints a path. python3 on a Mac counts only when it isn't the /usr/bin stub, or the command-line tools are there
# (running the stub would open an install dialog). A safe link leaves docker out: its sandbox has no docker.
ab_caps() {
  local c="" t p
  case ${AB_CAPS:-} in full|safe) ;; *) return 0 ;; esac
  for t in cargo go node dotnet docker; do
    [ "$t" = docker ] && [ "$AB_CAPS" = safe ] && continue
    command -v "$t" >/dev/null 2>&1 && c+="${c:+,}$t"
  done
  if p="$(command -v python3 2>/dev/null)"; then
    if [ "$os" != Darwin ] || [ "$p" != /usr/bin/python3 ] || xcode-select -p >/dev/null 2>&1; then c+="${c:+,}python"; fi
  fi
  if [ "$os" = Darwin ]; then
    case "$(xcode-select -p 2>/dev/null)" in *.app/*) c+="${c:+,}xcode" ;; esac   # (Xcode itself, not only the command-line tools)
    [ "$(uname -m)" = arm64 ] && c+="${c:+,}metal"
  fi
  command -v nvidia-smi >/dev/null 2>&1 && c+="${c:+,}nvidia"
  printf '%s' "${c:--}"
}
ab_who_lines() {
  local f now jq; now="$(date +%s)"
  jq="$(command -v jq || true)"
  for f in "$mail"/status/*.json; do
    if [ -z "$jq" ]; then echo "who=? (this peer has no jq to read $f)"; continue; fi
    "$jq" -r --argjson now "$now" '((($now - .updated_epoch) / 60) | floor) as $a | "who=\(.session) host=\(.host) age_min=\($a)\(if $a > 120 then " stale=1" else "" end) branch=\(.branch) doing=\(.doing | @json)"' "$f" 2>/dev/null
  done
}
# The client checks for commits it hasn't fetched first (done, clean); AB_FORCE=1 also removes uncommitted changes
ab_remove_job() {
  local n=$1 wt
  wt="$(wt_of "$n")"
  [ "$(ab_state "$n")" = running ] && ab_fail "job '$n' is still running; stop it first (agent-bridge $AB_PEER stop $n)"
  jd_check "$n"
  if wt_check "$n"; then
    if [ "${AB_FORCE:-0}" = 1 ]; then git -C "$repo" worktree remove --force "$wt" || ab_fail "git worktree remove $wt failed"
    else
      [ -z "$(git -C "$wt" status --porcelain)" ] || ab_fail "$wt has uncommitted changes; not removing it (--force removes them)"
      git -C "$repo" worktree remove "$wt" || ab_fail "git worktree remove $wt failed"
    fi
  fi
  git -C "$repo" branch -D "$(br_of "$n")-wt" > /dev/null 2>&1
  git -C "$repo" branch -D "$(br_of "$n")" > /dev/null 2>&1
  rm -rf "$(bd_of "$n")" "$(jd_of "$n")" "$bridge/bundles/$pfx-$n.bundle" "$bridge/bundles/$pfx-$n-back.bundle"
  echo "Removed $AB_PEER's worktree, branches, build folder and job log for '$n'."
}

# Splits the job script into steps: '# step: <title>' lines start one; text before the first is a prelude every step
# runs first. Without step lines the whole script is one step, 'main'. Writes steps/NN-name.sh and steps.txt.
ab_split_steps() {
  local jd=$1
  mkdir -p "$jd/steps"
  awk -v d="$jd/steps" '
    function slug(s) { s = tolower(s); gsub(/[^a-z0-9]+/, "-", s); gsub(/^-+|-+$/, "", s); s = substr(s, 1, 30); sub(/-+$/, "", s); return s == "" ? "step" : s }
    { sub(/\r$/, "") }
    /^#[ \t]*step:/ { n++; t = $0; sub(/^#[ \t]*step:[ \t]*/, "", t); f[n] = sprintf("%02d-%s", n, slug(t)); body[n] = ""; next }
    { if (n == 0) pre = pre $0 "\n"; else body[n] = body[n] $0 "\n" }
    END {
      if (n == 0) { n = 1; f[1] = "01-main"; body[1] = pre; pre = "" }
      for (i = 1; i <= n; i++) { printf "%s%s", pre, body[i] > (d "/" f[i] ".sh"); close(d "/" f[i] ".sh"); print f[i] }
    }' "$jd/user.sh" > "$jd/steps.txt"
}
ab_q() { printf '%s=%q\n' "$1" "$2"; }
# An agent on demand (E3, job --agent claude|codex): one step, "agent", that runs this machine's own agent CLI headless
# in the job's worktree, with the prompt on its stdin (never on a command line), in its normal permission mode (never
# a bypass: what needs a person's approval is refused, as no one is there to give it), for at most AB_AGENT_TIMEOUT
# seconds (2 hours). Only over a full link: serve never passes AB_AGENT, and the safe sandbox has no network for it.
ab_agent_script() { # <job dir>: prints the job's script
  local jd=$1 t="${AB_AGENT_TIMEOUT:-7200}" cmd
  [ "${AB_SANDBOX:-}" != 1 ] || ab_fail "an agent runs only over a full link"
  case ${AB_AGENT:-} in claude) cmd='claude -p --output-format text' ;; codex) cmd='codex exec -' ;; *) ab_fail "--agent is claude or codex" ;; esac
  [[ $t =~ ^[0-9]{2,5}$ ]] && (( t >= 60 && t <= 86400 )) || ab_fail "AB_AGENT_TIMEOUT is 60 to 86400 seconds"
  ab_unb64 "${AB_AGENT_PROMPT:-}" > "$jd/prompt.txt"
  [ -s "$jd/prompt.txt" ] || ab_fail "an agent job needs a prompt"
  (( $(wc -c < "$jd/prompt.txt") <= 65536 )) || ab_fail "the prompt is larger than 64 KB"
  printf '# step: agent\n'
  printf 'command -v %s > /dev/null 2>&1 || { echo "%s is not installed on %s" >&2; exit 127; }\n' "$AB_AGENT" "$AB_AGENT" "$AB_PEER"
  # (a watchdog of its own, as macOS has no timeout(1): it looks each second and ends by itself with the agent, so an
  # agent that finishes is sent no signal at all; one past its time gets TERM, then KILL)
  printf '%s < %q &\np=$!\n' "$cmd" "$jd/prompt.txt"
  printf '( n=0; while kill -0 "$p" 2>/dev/null; do sleep 1; n=$((n + 1)); if [ "$n" -ge %s ]; then echo "the agent ran past its %s s" >&2; kill -TERM "$p" 2>/dev/null; sleep 10; kill -KILL "$p" 2>/dev/null; break; fi; done ) &\nw=$!\n' "$t" "$t"
  printf 'wait "$p"; rc=$?\nwait "$w" 2>/dev/null\nexit "$rc"\n'
}

# The repo's own build or test command (job --op build|test), from its config: package.json's scripts, a Cargo.toml,
# a Makefile's target, go.mod, Package.swift, pyproject.toml (test only). The first one found, in that order.
ab_op_cmd() { # <build|test> <folder>
  local o=$1 d=$2 pm=npm
  if [ -f "$d/package.json" ] && grep -q "\"$o\"[[:space:]]*:" "$d/package.json"; then
    [ ! -f "$d/pnpm-lock.yaml" ] || pm=pnpm; [ ! -f "$d/yarn.lock" ] || pm=yarn; [ ! -f "$d/bun.lockb" ] && [ ! -f "$d/bun.lock" ] || pm=bun
    printf '%s run %s' "$pm" "$o"; return 0
  fi
  if [ -f "$d/Cargo.toml" ]; then printf 'cargo %s' "$o"; return 0; fi
  if [ -f "$d/Makefile" ] && grep -q "^$o:" "$d/Makefile"; then printf 'make %s' "$o"; return 0; fi
  if [ -f "$d/go.mod" ]; then printf 'go %s ./...' "$o"; return 0; fi
  if [ -f "$d/Package.swift" ]; then printf 'swift %s' "$o"; return 0; fi
  if [ "$o" = test ] && [ -f "$d/pyproject.toml" ]; then printf 'python3 -m pytest'; return 0; fi
  return 1
}
# Closing the lid while a job runs. The runner's own lock (caffeinate, systemd-inhibit) stops idle sleep, but a laptop's
# lid sleeps it anyway. While a job runs and the machine is on AC power, the lid is held too:
# - macOS: `pmset -a disablesleep 1`, through the one sudo rule pairing's setup adds (that command and its undo, and
#   nothing else). The setting outlives the process, so it's counted: a hold file per running job, and "ours" while
#   agent-bridge set it. Every holder checks again every 10 s, and status, doctor, stop and the next job undo a hold
#   that no running job keeps (a crash, a stop, a power cut). A setting the owner made is left alone.
# - Linux: a handle-lid-switch lock (systemd-inhibit), which polkit grants through the rule pairing's setup adds. It
#   ends with its process, so nothing outlives the job.
# On battery the lid sleeps the machine as usual: a closed laptop in a bag must not run hot on its battery.
ab_lid_ac() { # 0 on AC power, or on a machine without a battery
  if [ "$(uname -s)" = Darwin ]; then case "$(pmset -g batt 2>/dev/null)" in *"'Battery Power'"*) return 1 ;; esac; return 0; fi
  local s seen=""
  for s in /sys/class/power_supply/*; do
    case "$(cat "$s/type" 2>/dev/null)" in Mains|USB*) seen=1; [ "$(cat "$s/online" 2>/dev/null)" = 1 ] && return 0 ;; esac
  done
  [ -z "$seen" ]
}
ab_lid_has() { # 0 on a machine with a lid (a laptop)
  if [ "$(uname -s)" = Darwin ]; then case "$(pmset -g batt 2>/dev/null)" in *InternalBattery*) return 0 ;; *) return 1 ;; esac; fi
  { ls -d /proc/acpi/button/lid/* || ls -d /sys/class/power_supply/BAT*; } > /dev/null 2>&1
}
ab_lid_dir() { printf '%s/.cache/agent-bridge/lid' "$HOME"; }
ab_lid_mac_off() { pmset -g 2>/dev/null | awk '$1 == "SleepDisabled" { v = $2 } END { print v + 0 }'; }   # 1 while sleep is disabled
ab_lid_mac_may() { sudo -n -l /usr/bin/pmset -a disablesleep 1 > /dev/null 2>&1; }   # the sudo rule is there
ab_lid_linux_may() { command -v systemd-inhibit > /dev/null 2>&1 && systemd-inhibit --what=handle-lid-switch --who=agent-bridge --why=check --mode=block true > /dev/null 2>&1; }
ab_lid_sync() { # macOS: holds or releases `pmset disablesleep` for the jobs running now; prints "held" or "released"
  [ "$(uname -s)" = Darwin ] || return 0
  local d f p want=0 cur; d="$(ab_lid_dir)"
  [ -d "$d" ] || return 0
  for f in "$d"/hold-*; do   # (a hold whose runner is gone, or whose pid now belongs to something else, is dropped)
    [ -e "$f" ] || continue; p="${f##*/hold-}"
    case "$(ps -p "$p" -o command= 2>/dev/null)" in *runner.sh*) want=1 ;; *) rm -f "$f" ;; esac
  done
  ab_lid_ac || want=0
  cur="$(ab_lid_mac_off)"
  if [ "$want" = 1 ]; then
    [ "$cur" = 1 ] && return 0   # (held already: by a job, or by the owner)
    sudo -n /usr/bin/pmset -a disablesleep 1 > /dev/null 2>&1 || return 1
    : > "$d/ours"; echo held
  elif [ -e "$d/ours" ]; then
    [ "$cur" = 0 ] || sudo -n /usr/bin/pmset -a disablesleep 0 > /dev/null 2>&1 || return 1
    rm -f "$d/ours"; echo released
  fi
}
ab_lid_hold() { # <runner pid> <job dir> <log tag>: holds the lid while that runner lives. Started detached (its parent
  # exits at once), so a stop that ends the job's processes doesn't end it: it sees the runner gone and lets go.
  local r=$1 jd=$2 tag=$3 d="" ih="" st="" now mac="" may=""
  lid_log() { printf '%s %s\n' "$tag" "$1" >> "$jd/log.txt"; }
  ab_lid_has || return 0
  if [ "$(uname -s)" = Darwin ]; then mac=1; ab_lid_mac_may && may=1
  elif ! command -v systemd-inhibit > /dev/null 2>&1; then lid_log "closing the lid sleeps this machine, even during a job (no systemd here to hold it)"; return 0
  else ab_lid_linux_may && may=1; fi
  if [ -z "$may" ]; then
    lid_log "closing the lid sleeps this machine, even during a job: pairing it again lets a job keep it running with the lid closed (on AC power)"
    return 0
  fi
  if [ -n "$mac" ]; then d="$(ab_lid_dir)"; mkdir -p "$d" && echo "$jd" > "$d/hold-$r" || return 0; fi
  while kill -0 "$r" 2>/dev/null; do
    if ab_lid_ac; then now=ac; else now=battery; fi
    if [ -n "$mac" ]; then ab_lid_sync > /dev/null
    elif [ "$now" = ac ]; then
      if [ -z "$ih" ] || ! kill -0 "$ih" 2>/dev/null; then
        systemd-inhibit --what=handle-lid-switch --who=agent-bridge --why="agent-bridge job: the lid may close" --mode=block \
          sh -c "while kill -0 $r 2>/dev/null; do sleep 5; done" < /dev/null > /dev/null 2>&1 &
        ih=$!
      fi
    elif [ -n "$ih" ]; then kill "$ih" 2>/dev/null; ih=""; fi
    if [ "$now" != "$st" ]; then
      if [ "$now" = ac ]; then lid_log "the lid may close: this machine keeps running the job while it's on AC power"
      else lid_log "on battery: closing the lid sleeps this machine (the job pauses until it wakes)"; fi
      st=$now
    fi
    sleep 10
  done
  if [ -n "$mac" ]; then rm -f "$d/hold-$r"; ab_lid_sync > /dev/null; fi
  [ -z "$ih" ] || kill "$ih" 2>/dev/null
  return 0
}
op_job_start() {
  local wt jd s tp
  need_repo
  wt="$(wt_of "$name")"; jd="$(jd_of "$name")"
  wt_check "$name" || ab_fail "no worktree for job '$name' on $AB_PEER: run agent-bridge $AB_PEER sync $name first"
  jd_check "$name"
  [ "$(ab_state "$name")" = running ] && ab_fail "job '$name' is still running on $AB_PEER: agent-bridge $AB_PEER wait $name (or stop $name)"
  ab_init
  rm -rf "$jd"; mkdir -p "$jd/steps"
  echo "$pfx" > "$jd/origin"
  if [ -n "${AB_AGENT:-}" ]; then ab_agent_script "$jd" > "$jd/user.sh" || exit $?   # (job --agent: this machine's own agent CLI, headless)
  elif [ -n "${AB_OPNAME:-}" ]; then   # (job --op build|test: the repo's own command, found here)
    case $AB_OPNAME in build|test) ;; *) ab_fail "--op is build or test" ;; esac
    ab_op_cmd "$AB_OPNAME" "$wt" > "$jd/user.sh" || ab_fail "found no $AB_OPNAME command in the repo (package.json, Cargo.toml, Makefile, go.mod, Package.swift, pyproject.toml)"
    echo >> "$jd/user.sh"
  else ab_unb64 "$AB_USER_B64" > "$jd/user.sh"; fi
  # The safe tier: every step in this machine's sandbox (only this machine's serve sets AB_SANDBOX, with its own file)
  if [ "${AB_SANDBOX:-}" = 1 ]; then ab_unb64 "${AB_F_SANDBOX:-}" > "$jd/sandbox.sh"; [ -s "$jd/sandbox.sh" ] || ab_fail "the sandbox is missing"; fi
  ab_unb64 "$AB_F_RUNNER" > "$jd/runner.sh"
  ab_unb64 "$AB_F_STEP" > "$jd/step.sh"
  ab_unb64 "$AB_F_SUMMARY" > "$jd/summary.awk"
  ab_unb64 "${AB_EXPECT_B64:-}" > "$jd/expect.txt"
  ab_split_steps "$jd"
  mkdir -p "$(bd_of "$name")"
  echo "$pfx" > "$(bd_of "$name")/.agent-bridge-origin"   # the sweep removes only build folders marked with its origin
  {
    ab_q job_name "$name"; ab_q job_origin "$pfx"; ab_q job_peer "$AB_PEER"; ab_q job_wt "$wt"; ab_q job_build "$(bd_of "$name")"
    ab_q job_bridge "$bridge"; ab_q job_mail "$mail"; ab_q job_bg "$AB_BG"; ab_q job_session "$AB_SESSION"; ab_q job_reply_to "${AB_REPLY_TO:-}"
    ab_q job_fail_fast "$AB_FAIL_FAST"; ab_q job_shell "$(ab_login_shell)"
    ab_q job_task "${AB_TASK:-}"; ab_q job_task_floor "${AB_TASK_FLOOR:-0}"; ab_q job_max "${AB_MAX_JOBS:-}"
    ab_q job_project "${repo##*/}"; ab_q job_sandbox "$( [ "${AB_SANDBOX:-}" = 1 ] && echo 1)"; ab_q job_net "${AB_NET:-1}"
  } > "$jd/job.env"
  # The runner writes the job's progress into this machine's activity journal with the same functions
  declare -f abj_dir abj_str abj_redact abj_short abj_today abj_add abj_job > "$jd/journal.sh" 2>/dev/null || : > "$jd/journal.sh"
  # ...and holds the lid with these (a hold some earlier job left behind is undone first)
  declare -f ab_lid_ac ab_lid_has ab_lid_dir ab_lid_mac_off ab_lid_mac_may ab_lid_linux_may ab_lid_sync ab_lid_hold > "$jd/lid.sh" 2>/dev/null || : > "$jd/lid.sh"
  ab_lid_sync > /dev/null 2>&1 || true
  {
    printf 'export AGENT_BRIDGE_JOB=%q AGENT_BRIDGE_BUILD_DIR=%q\n' "bridge-$pfx-$name" "$(bd_of "$name")"
    [ "${AB_CARGO_TARGET:-1}" = 1 ] && printf 'export CARGO_TARGET_DIR=%q\n' "$(bd_of "$name")"
    [ -z "${AB_JOBS:-}" ] || printf 'export AGENT_BRIDGE_JOBS=%q CARGO_BUILD_JOBS=%q\n' "$AB_JOBS" "$AB_JOBS"
    ab_unb64 "${AB_ENV_B64:-}" | while IFS= read -r kv || [ -n "$kv" ]; do
      k="${kv%%=*}"
      case $k in ''|[0-9]*|*[!A-Za-z0-9_]*) continue ;; esac
      printf 'export %s=%q\n' "$k" "${kv#*=}"
    done
  } > "$jd/env.sh"
  : > "$jd/log.txt"
  date +%Y-%m-%dT%H:%M:%S%z > "$jd/started"
  # Detached from this SSH session (nohup, its own stdin and stdout), so a dropped link never kills the job
  nohup bash "$jd/runner.sh" "$jd" < /dev/null > /dev/null 2>&1 &
  echo $! > "$jd/pid"
  disown 2>/dev/null || true
  if [ "$AB_BG" = 1 ]; then
    echo "[$AB_PEER job $name] started in the background: pid=$(cat "$jd/pid") steps=$(paste -sd, - < "$jd/steps.txt") log=$jd/log.txt"
    echo "[$AB_PEER job $name] agent-bridge $AB_PEER logs $name --follow | wait $name | stop $name. A done message comes to your inbox."
    return 0
  fi
  sleep 0.3
  tail -n +1 -f "$jd/log.txt" &
  tp=$!
  while [ "$(ab_state "$name")" = running ]; do sleep 0.5; done
  sleep 0.5; kill "$tp" 2>/dev/null; wait "$tp" 2>/dev/null
  s="$(ab_state "$name")"
  exit "$(ab_code_of "$s")"
}

op_check() {
  need_repo
  local hw
  if [ "$os" = Darwin ]; then
    hw="$(scutil --get ComputerName 2>/dev/null) | $(sysctl -n machdep.cpu.brand_string 2>/dev/null) | $(sysctl -n hw.ncpu) cores | $(( $(sysctl -n hw.memsize) / 1073741824 )) GB RAM | macOS $(sw_vers -productVersion)"
  else
    hw="$(hostname) | $(awk -F': ' '/model name/ { print $2; exit }' /proc/cpuinfo) | $(nproc) cores | $(awk '/MemTotal/ { printf "%d", $2 / 1048576 }' /proc/meminfo) GB RAM | $(uname -sr)"
  fi
  echo "$AB_PEER: $hw"
  echo "Free on the repo's disk: $(df -Ph "$repo" | awk 'NR == 2 { print $4 }')"
  local c
  cd "$repo" || exit 2   # in the repo, so pinned toolchains (rust-toolchain.toml, .nvmrc, ...) answer
  for c in 'git --version' 'cargo --version' 'node --version' 'python3 --version' 'jq --version'; do
    printf '  %s => %s\n' "$c" "$(eval "$c" 2>&1 | head -1)"
  done
  echo "Repo $repo: $(git -C "$repo" status -sb | head -1) $(git -C "$repo" log --oneline -1)"
  echo "Jobs from $pfx on $AB_PEER: $(ab_job_names | paste -sd, - | sed 's/,/, /g')"
  [ -d "$mail" ] && echo "$AB_PEER inbox: $(ab_unread) unread"
  return 0
}

op_doctor() {
  say() { printf '%-5s %s\n' "$1" "$2"; }
  say ok "login as $USER on $(hostname -s 2>/dev/null || hostname), bash $BASH_VERSION, $(uname -sr)"
  # No repo for this project here yet (the client says why): nothing below may be made at a path built from an empty one
  if [ -z "${AB_REPO:-}" ]; then say warn "no repo for this project on $AB_PEER yet: its repo, bridge folder, build folder and outbox aren't checked"
  else
  if [ -d "$repo/.git" ] || [ -f "$repo/.git" ]; then
    say ok "repo $repo: $(git -C "$repo" log --oneline -1)"
    if [ -n "${AB_ROOT_COMMIT:-}" ] && ! git -C "$repo" cat-file -e "$AB_ROOT_COMMIT^{commit}" 2>/dev/null; then
      say FAIL "the repo at $repo doesn't have this project's first commit: it's another project, or a shallow clone"
    fi
    git -C "$repo" check-ignore -q ".claude/worktrees/bridge-$pfx-x" 2>/dev/null \
      || say warn "$repo doesn't ignore .claude/worktrees/: the owner's 'git status' there lists job worktrees as untracked (add it to .gitignore or .git/info/exclude)"
    ! ab_tracked || say FAIL "$AB_TRACKED"
  else
    say FAIL "no git repo at $repo (the peer's \"repo\" in the agent-bridge config)"
  fi
  if ab_init 2>/dev/null && touch "$bridge/.doctor-$$" && rm -f "$bridge/.doctor-$$"; then say ok "bridge folder writable: $bridge"; else say FAIL "can't write $bridge"; fi
  local free root
  root="$(bd_root)"; mkdir -p "$root" 2>/dev/null
  free="$(df -Pk "$root" 2>/dev/null | awk 'NR == 2 { printf "%.0f", $4 / 1048576 }')"
  if [ -z "$free" ]; then say FAIL "build folder $root isn't usable"
  elif [ "$free" -lt 20 ]; then say warn "only $free GB free for builds ($root)"; else say ok "build folder $root: $free GB free"; fi
  fi
  local t
  for t in git ssh base64 awk; do command -v "$t" > /dev/null && say ok "has $t" || say FAIL "missing $t"; done
  command -v jq > /dev/null || say warn "no jq: the status of agents on $AB_PEER can't be shown (and a client here needs it)"
  say ok "job shell: $(ab_login_shell) (steps run as login shells with this PATH: $(printf '%s' "$PATH" | cut -c1-120))"
  if [ "$os" = Darwin ]; then
    local sl; sl="$(pmset -g 2>/dev/null | awk '$1 == "sleep" { print $2 }')"
    [ -n "$sl" ] && [ "$sl" != 0 ] && say warn "$AB_PEER sleeps after $sl min idle; jobs keep it awake (caffeinate), but between jobs it may be unreachable"
  elif command -v loginctl > /dev/null 2>&1; then
    [ "$(loginctl show-user "$USER" -p Linger 2>/dev/null)" = Linger=yes ] \
      || say warn "systemd may stop background jobs when the SSH session ends; 'loginctl enable-linger $USER' keeps them (owner's OK first)"
  fi
  [ ! -e "$(ab_lid_dir)/ours" ] || ab_lid_sync > /dev/null 2>&1 || true   # (a lid hold no running job keeps is undone)
  if ab_lid_has; then
    if { [ "$os" = Darwin ] && ab_lid_mac_may; } || { [ "$os" != Darwin ] && ab_lid_linux_may; }; then
      say ok "the lid may close during a job: $AB_PEER keeps running it on AC power (on battery, closing the lid sleeps it)"
    elif [ "$os" != Darwin ] && ! command -v systemd-inhibit > /dev/null 2>&1; then
      say warn "closing $AB_PEER's lid sleeps it, even during a job (no systemd there to hold it)"
    else
      say warn "closing $AB_PEER's lid sleeps it, even during a job: pairing it again lets a job keep it running with the lid closed (on AC power)"
    fi
  fi
  local n=0 f d names=""
  if [ -n "${AB_REPO:-}" ]; then
    for f in "$mail"/outbox/*/*.json; do n=$((n + 1)); done
    [ "$n" -gt 0 ] && say warn "$n message(s) wait in $AB_PEER's outbox (agent-bridge $AB_PEER exchange)" || say ok "outbox empty"
    for d in "$mail"/outbox/*/; do d="${d%/}"; names="$names ${d##*/}"; done
  fi
  echo "OUTBOXES=$names"
  # (nothing goes back from here by itself: the asking machine's watch takes done messages from this outbox)
  say ok "done messages for $pfx wait in this outbox until its watch (a long poll), exchange or wait-reply takes them"
  echo "EPOCH=$(date +%s)"; echo "AB_VER=$(ab_installed_version)"
}

op_status() {
  need_repo; ab_machine_line; local n; for n in $(ab_job_names); do ab_job_line "$n"; done; ab_who_lines
  [ ! -e "$(ab_lid_dir)/ours" ] || ab_lid_sync > /dev/null 2>&1 || true   # (a lid hold no running job keeps is undone)
}

# The job worktree as it is now, so the client can refuse to overwrite commits it hasn't fetched
ab_wt_report() {
  local wt; wt="$(wt_of "$name")"
  jd_check "$name"
  if wt_check "$name"; then
    echo "WT_HEAD=$(git -C "$wt" rev-parse HEAD)"
    echo "WT_AHEAD=$(git -C "$wt" rev-list --count "$(br_of "$name")..HEAD" 2>/dev/null || echo '?')"
    echo "WT_DIRTY=$(git -C "$wt" status --porcelain | wc -l | tr -d ' ')"
  else
    echo "WT_HEAD=none"; echo "WT_AHEAD=0"; echo "WT_DIRTY=0"
  fi
}
op_sync_prep() {
  need_repo
  [ "$(ab_state "$name")" = running ] && ab_fail "job '$name' is running on $AB_PEER; wait for it or stop it before syncing"
  ab_init
  rm -f "$bridge/bundles/$pfx-$name.bundle"
  [ "${AB_FETCH:-1}" = 1 ] && git -C "$repo" remote get-url origin > /dev/null 2>&1 && ab_limit 120 git -C "$repo" fetch -q origin > /dev/null 2>&1
  git -C "$repo" cat-file -e "$AB_SHA^{commit}" 2>/dev/null && echo HAVE_SHA=1 || echo HAVE_SHA=0
  ab_have HEAD refs/remotes/origin/HEAD refs/remotes/origin/main refs/remotes/origin/master refs/heads/main refs/heads/master \
    "refs/heads/$(br_of "$name")" "refs/heads/$(br_of "$name")-wt"
  ab_wt_report
}
# HAVE <commit> for each of these refs that exists here, once each: what the client cuts its bundles against
ab_have() {
  local r h seen=" "
  for r in "$@"; do
    h="$(git -C "$repo" rev-parse -q --verify "$r^{commit}" 2>/dev/null)" || continue
    case $seen in *" $h "*) continue ;; esac
    seen+="$h "; echo "HAVE $h"
  done
  return 0
}

# update-checkout: the owner's checkout as it is, then (with the client's bundle) origin/<branch> forward and a
# fast-forward of <branch> to the commit the client sent, only when it's checked out and clean
ab_check_branch() { case $AB_BRANCH in ""|-*|*..*|*[!A-Za-z0-9._/-]*) ab_fail "not a branch name: '$AB_BRANCH'" ;; esac; }
op_checkout_prep() {
  need_repo; ab_check_branch; ab_init
  rm -f "$bridge/bundles/$pfx-checkout.bundle"
  ab_have "refs/remotes/origin/$AB_BRANCH" "refs/heads/$AB_BRANCH" HEAD
  echo "ORIGIN=$(git -C "$repo" rev-parse -q --verify "refs/remotes/origin/$AB_BRANCH^{commit}" 2>/dev/null || echo none)"
  echo "BRANCH=$(git -C "$repo" symbolic-ref -q --short HEAD 2>/dev/null)"
  echo "HEADSHA=$(git -C "$repo" rev-parse -q --verify HEAD 2>/dev/null || echo none)"
  echo "DIRTY=$(git -C "$repo" status --porcelain --untracked-files=no 2>/dev/null | wc -l | tr -d ' ')"
}
op_checkout_update() {
  need_repo; ab_check_branch
  local b="$bridge/bundles/$pfx-checkout.bundle" c cur br dirty o="refs/remotes/origin/$AB_BRANCH"
  if [ -f "$b" ]; then
    git -C "$repo" fetch -q "$b" "$AB_TMPREF"; c=$?; rm -f "$b"
    [ $c -eq 0 ] || ab_fail "git fetch from the bundle failed"
  fi
  git -C "$repo" cat-file -e "$AB_SHA^{commit}" 2>/dev/null || ab_fail "$AB_PEER doesn't have $AB_SHA"
  cur="$(git -C "$repo" rev-parse -q --verify "$o^{commit}" 2>/dev/null)"
  if [ "$cur" = "$AB_SHA" ]; then :
  elif [ -z "$cur" ] || git -C "$repo" merge-base --is-ancestor "$cur" "$AB_SHA"; then
    git -C "$repo" update-ref -m "agent-bridge update-checkout from $pfx" "$o" "$AB_SHA" "$cur" || ab_fail "couldn't update origin/$AB_BRANCH"
  else
    echo "origin/$AB_BRANCH on $AB_PEER stays at ${cur:0:9}: it has commits that the client's origin/$AB_BRANCH doesn't."
  fi
  echo "origin/$AB_BRANCH on $AB_PEER: $(git -C "$repo" log --oneline -1 "$o")"
  br="$(git -C "$repo" symbolic-ref -q --short HEAD 2>/dev/null)"
  dirty="$(git -C "$repo" status --porcelain --untracked-files=no | wc -l | tr -d ' ')"
  if [ "$br" != "$AB_BRANCH" ]; then echo "Left as it is: the checkout is on '${br:-a detached HEAD}', not $AB_BRANCH (merge origin/$AB_BRANCH there when ready)."
  elif [ "$dirty" != 0 ]; then echo "Left as it is: $dirty uncommitted change(s) in the checkout (update once they're committed or set aside)."
  elif [ "$(git -C "$repo" rev-parse HEAD)" = "$AB_SHA" ]; then echo "The checkout's $AB_BRANCH is already at $(git -C "$repo" log --oneline -1)"
  elif ! git -C "$repo" merge-base --is-ancestor HEAD "$AB_SHA"; then echo "Left as it is: the checkout's $AB_BRANCH has commits that aren't on the client's origin/$AB_BRANCH (merge by hand)."
  else
    git -C "$repo" merge -q --ff-only "$AB_SHA" || ab_fail "git merge --ff-only failed (an untracked file in the way?)"
    echo "The checkout's $AB_BRANCH is now $(git -C "$repo" log --oneline -1)"
  fi
}

op_sync() {
  need_repo
  local b wt c ahead gd
  wt="$(wt_of "$name")"
  b="$bridge/bundles/$pfx-$name.bundle"
  # Never move a job worktree that holds work the client hasn't fetched (the client checked; this is the backstop)
  local exists=0
  wt_check "$name" && exists=1
  if [ $exists = 1 ]; then
    [ -z "$(git -C "$wt" status --porcelain)" ] || { rm -f "$b"; ab_fail "the worktree $wt has uncommitted changes; commit and fetch them, or done --force"; }
    ahead="$(git -C "$wt" rev-list --count "$(br_of "$name")..HEAD" 2>/dev/null || echo '?')"
    if [ "$ahead" != 0 ] && [ "${AB_FORCE:-0}" != 1 ]; then
      rm -f "$b"; ab_fail "the worktree $wt has $ahead commit(s) beyond what was synced: agent-bridge $AB_PEER fetch $name first (or sync --force to drop them)"
    fi
  fi
  if [ -f "$b" ]; then
    git -C "$repo" fetch -q --force "$b" "$AB_TMPREF:refs/heads/$(br_of "$name")"; c=$?; rm -f "$b"
    [ $c -eq 0 ] || ab_fail "git fetch from the bundle failed ($AB_PEER lacks a commit it was cut against; sync again)"
  else
    git -C "$repo" branch -f "$(br_of "$name")" "$AB_SHA" > /dev/null 2>&1 || ab_fail "$AB_PEER doesn't have $AB_SHA"
  fi
  if [ $exists = 1 ]; then
    { git -C "$wt" checkout -q --detach && git -C "$wt" checkout -q -B "$(br_of "$name")-wt" "$(br_of "$name")"; } || ab_fail "couldn't move $wt to $(br_of "$name")"
  else
    mkdir -p "$repo/.claude/worktrees"
    git -C "$repo" worktree add -q -B "$(br_of "$name")-wt" "$wt" "$(br_of "$name")" || ab_fail "couldn't add the worktree $wt"
  fi
  # The marker other cleanup tools check before removing a worktree (in the worktree's own git dir: never committed)
  gd="$(git -C "$wt" rev-parse --absolute-git-dir)"
  printf 'agent-bridge job\norigin=%s\njob=%s\npeer=%s\nsynced=%s\n' "$pfx" "$name" "$AB_PEER" "$(date +%Y-%m-%dT%H:%M:%S%z)" > "$gd/agent-bridge-job"
  echo "$AB_PEER worktree $wt at $(git -C "$wt" log --oneline -1)"
}

op_logs() {
  local jd log f b
  jd="$(jd_of "$name")"; log="$jd/log.txt"
  if [ -n "${AB_STEP:-}" ]; then
    log=""
    for f in "$jd"/steps/*.log; do
      b="${f##*/}"; b="${b%.log}"
      case $b in "$AB_STEP"|"$AB_STEP"-*|[0-9][0-9]-"$AB_STEP"*|0"$AB_STEP"-*) log=$f; break ;; esac
    done
    [ -n "$log" ] || ab_fail "no step '$AB_STEP' in job '$name' (steps: $(paste -sd, - < "$jd/steps.txt" 2>/dev/null))"
  fi
  [ -f "$log" ] || ab_fail "no log for job '$name' on $AB_PEER (state: $(ab_state "$name"))"
  if [ "${AB_FOLLOW:-0}" = 1 ] && [ "$(ab_state "$name")" = running ]; then
    tail -n "$AB_LINES" -f "$log" &
    local tp=$!
    while [ "$(ab_state "$name")" = running ]; do sleep 1; done
    sleep 0.5; kill "$tp" 2>/dev/null; wait "$tp" 2>/dev/null
  else
    tail -n "$AB_LINES" "$log"
  fi
  local s; s="$(ab_state "$name")"
  echo "[logs] job=$name state=$s${AB_STEP:+ log=$log}"
  [ "${AB_FOLLOW:-0}" = 1 ] && exit "$(ab_code_of "$s")"
  return 0
}

op_wait() {
  local s jd start
  [ "$(ab_state "$name")" = none ] && ab_fail "no job '$name' on $AB_PEER"
  start="$(date +%s)"
  while [ "$(ab_state "$name")" = running ]; do
    if [ "${AB_LIMIT:-0}" -gt 0 ] && [ $(( $(date +%s) - start )) -ge "$AB_LIMIT" ]; then echo "[wait] job=$name still running after ${AB_LIMIT}s"; exit 124; fi
    sleep 2
  done
  s="$(ab_state "$name")"; jd="$(jd_of "$name")"
  tail -n 20 "$jd/log.txt" 2>/dev/null
  if [ -s "$jd/result.txt" ]; then echo '[wait] result:'; sed 's/^/  /' "$jd/result.txt"; fi
  echo "[wait] job=$name state=$s"
  exit "$(ab_code_of "$s")"
}

op_stop() {
  local jd s pids
  jd_check "$name"
  jd="$(jd_of "$name")"; s="$(ab_state "$name")"
  [ "$s" = running ] || { echo "Job '$name' isn't running (state: $s)."; return 0; }
  date +%Y-%m-%dT%H:%M:%S%z > "$jd/stopped"
  tree() { local c; for c in $(pgrep -P "$1"); do tree "$c"; done; echo "$1"; }
  pids="$(tree "$(cat "$jd/pid")")"
  # shellcheck disable=SC2086
  kill -TERM $pids 2>/dev/null; sleep 2; kill -KILL $pids 2>/dev/null
  ab_lid_sync > /dev/null 2>&1 || true   # (the job's lid hold goes with it)
  echo 143 > "$jd/exit"
  echo "[$AB_PEER job $name] stopped by agent-bridge stop at $(date '+%Y-%m-%d %H:%M:%S')" >> "$jd/log.txt"
  if declare -F abj_job >/dev/null; then abj_job "$pfx" "${repo##*/}" "$name" stopped exit 143; fi
  ab_stop_event "$jd"
  echo "Stopped job '$name' and its processes."
}
# A stopped job that works for a task: its task fails (exit 143), so the creator's task wait ends; into the outbox
ab_stop_event() {
  local task origin session id out e now line
  task="$(sed -n "s/^job_task=//p" "$1/job.env" | tr -d "'")"; [[ $task =~ ^[A-Za-z0-9-]+$ ]] || return 0
  origin="$(sed -n "s/^job_origin=//p" "$1/job.env" | tr -d "'")"; session="$(sed -n "s/^job_session=//p" "$1/job.env" | tr -d "'")"
  js() { printf '%s' "$1" | awk 'BEGIN { ORS = ""; printf "\"" } { n = split($0, p, /\\/); s = p[1]; for (i = 2; i <= n; i++) s = s "\\\\" p[i]; $0 = s; gsub(/"/, "\\\""); gsub(/\t/, "\\t"); gsub(/\r/, "\\r"); if (NR > 1) printf "\\n"; printf "%s", $0 } END { printf "\"" }'; }
  id="$(date +%Y%m%dT%H%M%S)-$AB_PEER-$(od -An -N4 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n' | grep -E '^[0-9a-f]{8}$' || printf '%04x%04x' $RANDOM $RANDOM)"
  out="$mail/outbox/$origin"; mkdir -p "$out" "$mail/tasks"
  # Stamped after the job's own last event (task-epoch, the runner's), whatever this machine's clock says
  e="$(cat "$1/task-epoch" 2>/dev/null)"; now="$(date +%s)"
  case $e in ''|*[!0-9]*) ;; *) [ "$e" -lt "$now" ] || now=$((e + 1)) ;; esac
  line="$(printf '{"protocol":"agent-bridge/2","id":%s,"from":%s,"from_host":%s,"to":%s,"kind":"task","task":%s,"thread":%s,"reply_to":%s,"seq":99999,"created_at":%s,"created_epoch":%s,"subject":%s,"body":%s,"data":{"event":"failed","exit":143,"pct":100,"job":%s}}' \
    "$(js "$id")" "$(js "$AB_PEER/job-$name")" "$(js "$(hostname -s 2>/dev/null || hostname)")" "$(js "$origin/$session")" "$(js "$task")" "$(js "$task")" "$(js "$task")" \
    "$(js "$(date +%Y-%m-%dT%H:%M:%S%z | sed -E 's/([0-9]{2})$/:\1/')")" "$now" "$(js "$AB_PEER job $name: stopped")" "$(js "Job $name on $AB_PEER was stopped (agent-bridge stop): exit 143.")" "$(js "$name")")"
  printf '%s\n' "$line" > "$out/.tmp-$id" && mv -f "$out/.tmp-$id" "$out/$id.json"
  printf '%s\n' "$line" >> "$mail/tasks/$task.events"   # this machine's own copy: its board shows the job stopped
}

op_ls() {
  local names n
  names="$(ab_job_names)"
  [ -n "$names" ] || echo "No jobs from $pfx on $AB_PEER."
  for n in $names; do ab_job_line "$n" full; done
}

op_fetch_prep() {
  local wt n b base
  wt="$(wt_of "$name")"; base="$(br_of "$name")"
  wt_check "$name" || ab_fail "no worktree for job '$name' on $AB_PEER"
  git -C "$repo" rev-parse -q --verify "refs/heads/$base" > /dev/null \
    || ab_fail "the job's base branch $base is missing on $AB_PEER (removed by another cleanup tool?): its commits can't be told apart. Look with: agent-bridge $AB_PEER run -c 'git -C .claude/worktrees/bridge-$pfx-$name log --oneline -20'"
  ab_init
  [ -z "$(git -C "$wt" status --porcelain)" ] || echo "Note: uncommitted changes on $AB_PEER are not fetched (commit them there first)."
  n="$(git -C "$wt" rev-list --count "$base..HEAD")" || ab_fail "git rev-list $base..HEAD failed in $wt"
  echo "$n new commit(s) on $AB_PEER"
  echo "HEAD=$(git -C "$wt" rev-parse HEAD)"
  b="$bridge/bundles/$pfx-$name-back.bundle"; rm -f "$b"
  if [ "$n" -gt 0 ]; then git -C "$wt" bundle create -q "$b" "$base..HEAD" || ab_fail 'git bundle create failed'; echo BUNDLE=yes; else echo BUNDLE=none; fi
}
op_rm_bundles() {
  rm -f "$bridge/bundles/$pfx-$name.bundle" "$bridge/bundles/$pfx-$name-back.bundle"
  case ${AB_ID:-} in ''|*[!0-9a-f]*) ;; *) [ "${#AB_ID}" = 16 ] && rm -f "$bridge/bundles/$pfx-art-$AB_ID.bundle" "$bridge/bundles/$pfx-art-$AB_ID-back.bundle" ;; esac
}
# --- Artifacts (D5): a file too large for a message travels as a git commit of its own, in a bundle ---
# refs/agent-bridge/artifacts/<commit>: a commit with no parent whose tree is one file. AB_COMMIT names it, AB_ID is
# its first 16 hex digits (the bundle's name: <machine>-art-<AB_ID>.bundle, in the bundles folder)
art_ids() {
  [[ ${AB_COMMIT:-} =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]] || ab_fail "AB_COMMIT is a commit id"
  [[ ${AB_ID:-} =~ ^[0-9a-f]{16}$ ]] && [ "${AB_COMMIT:0:16}" = "$AB_ID" ] || ab_fail "AB_ID is the first 16 hex digits of AB_COMMIT"
}
op_artifact_prep() { need_repo; mkdir -p "$bridge/bundles"; echo OK; }
# Taken only when it is what it says: at most 2 GB, a bundle git verifies, with no prerequisites, holding exactly
# refs/agent-bridge/artifacts/<AB_COMMIT> at AB_COMMIT; fetched into a ref of its own first, and kept only when that
# commit has no parent and its tree is one plain file
op_artifact_take() {
  need_repo; art_ids
  local b="$bridge/bundles/$pfx-art-$AB_ID.bundle" ref="refs/agent-bridge/artifacts/$AB_COMMIT" q="refs/agent-bridge/incoming/$pfx-$AB_ID" sz pre t
  [ -f "$b" ] || ab_fail "no artifact bundle from $pfx for $AB_ID"
  art_no() { git -C "$repo" update-ref -d "$q" 2>/dev/null || true; rm -f "$b"; ab_fail "artifact $AB_ID refused: $1"; exit 2; }
  if [ "$(git -C "$repo" rev-parse -q --verify "$ref^{commit}" 2>/dev/null)" = "$AB_COMMIT" ]; then rm -f "$b"; echo "ARTIFACT $AB_COMMIT"; return 0; fi
  sz="$(wc -c < "$b" | tr -d ' ')"; [[ $sz =~ ^[0-9]+$ ]] && (( sz <= 2147483648 )) || art_no "larger than 2 GB"
  # (the header, up to its blank line: a line that begins with "-" is a prerequisite)
  pre="$(LC_ALL=C sed -n '2,/^$/p' "$b" 2>/dev/null | LC_ALL=C grep -c '^-' || true)"
  [ "${pre:-1}" = 0 ] || art_no "it needs other history"
  [ "$(git -C "$repo" bundle list-heads "$b" 2>/dev/null)" = "$AB_COMMIT $ref" ] || art_no "it doesn't hold exactly $ref"
  git -C "$repo" bundle verify -q "$b" > /dev/null 2>&1 || art_no "git doesn't verify it"
  git -C "$repo" fetch -q --no-tags --no-write-fetch-head "$b" "$ref:$q" > /dev/null 2>&1 || art_no "git couldn't fetch it"
  [ "$(git -C "$repo" rev-parse -q --verify "$q^{commit}" 2>/dev/null)" = "$AB_COMMIT" ] || art_no "it isn't $AB_COMMIT"
  [ "$(git -C "$repo" rev-list --parents -n 1 "$q" 2>/dev/null | wc -w | tr -d ' ')" = 1 ] || art_no "its commit has a parent"
  t="$(git -C "$repo" ls-tree "$q" 2>/dev/null)"
  [[ $t =~ ^100644\ blob\ [0-9a-f]{40,64}$'\t'[^/]+$ ]] && [ "$(printf '%s\n' "$t" | wc -l | tr -d ' ')" = 1 ] || art_no "its tree isn't one plain file"
  git -C "$repo" update-ref "$ref" "$AB_COMMIT" && git -C "$repo" update-ref -d "$q" || art_no "git couldn't keep it"
  rm -f "$b"; echo "ARTIFACT $AB_COMMIT"
}
op_artifact_cut() {
  need_repo; art_ids
  local ref="refs/agent-bridge/artifacts/$AB_COMMIT" b="$bridge/bundles/$pfx-art-$AB_ID-back.bundle"
  if [ "$(git -C "$repo" rev-parse -q --verify "$ref^{commit}" 2>/dev/null)" != "$AB_COMMIT" ]; then echo NOARTIFACT; return 0; fi
  mkdir -p "$bridge/bundles"; rm -f "$b"
  git -C "$repo" bundle create -q "$b" "$ref" > /dev/null 2>&1 || ab_fail "git bundle create failed for artifact $AB_ID"
  echo BUNDLE
}
op_remove() { need_repo; local n; for n in $AB_NAMES; do ab_remove_job "$n" || return $?; done; }
# Where a job's file is, for the client's `get` (it never copies a file that isn't there: scp can hang on one)
op_locate() {
  local f
  case $AB_PATH in @build/*) f="$(bd_of "$name")/${AB_PATH#@build/}" ;; *) f="$(wt_of "$name")/$AB_PATH" ;; esac
  if [ -f "$f" ]; then echo "FOUND=$f"; echo "SIZE=$(wc -c < "$f" | tr -d ' ')"; else echo "MISSING=$f"; fi
}
op_result() { # the job's state and per-step results, for the client's guard
  local jd; jd="$(jd_of "$name")"
  echo "STATE=$(ab_state "$name")"
  [ -f "$jd/result.txt" ] && cat "$jd/result.txt"
  return 0
}

ab_mtime() { if [ "$os" = Darwin ]; then stat -f %m "$1"; else stat -c %Y "$1"; fi; }
# JOB <name> <head> <dirty> <state> <idle minutes> <ahead>. Idle counts from the newest of: the worktree's last commit,
# its git admin files (HEAD and index move on sync and checkout), the job folder (started, exit, log) and builds in its
# build folder. ahead = commits beyond the base branch ('?' when the base is missing).
op_clean_scan() {
  need_repo
  local n wt last idle d m head dirty ahead gd
  for n in $(ab_job_names); do
    wt="$(wt_of "$n")"; gd=""
    last=0
    if wt_real "$n"; then
      last="$(git -C "$wt" log -1 --format=%ct)"
      gd="$(git -C "$wt" rev-parse --absolute-git-dir 2>/dev/null)"
    fi
    for d in ${gd:+"$gd/HEAD" "$gd/index"} "$(jd_of "$n")" "$(jd_of "$n")/started" "$(jd_of "$n")/exit" "$(jd_of "$n")/log.txt" \
             "$(bd_of "$n")" "$(bd_of "$n")"/* "$(bd_of "$n")"/*/deps "$(bd_of "$n")"/*/*/deps; do
      [ -e "$d" ] || continue
      m="$(ab_mtime "$d")"; [ "$m" -gt "$last" ] && last=$m
    done
    idle=99999; [ "$last" -gt 0 ] && idle=$(( ($(date +%s) - last) / 60 ))
    if wt_real "$n"; then
      head="$(git -C "$wt" rev-parse HEAD)"; dirty="$(git -C "$wt" status --porcelain | wc -l | tr -d ' ')"
      ahead="$(git -C "$wt" rev-list --count "$(br_of "$n")..HEAD" 2>/dev/null)" || ahead='?'
    else head=none; dirty=0; ahead=0; fi
    echo "JOB $n $head $dirty $(ab_state "$n") $idle $ahead"
  done
}
# Build folders this origin made (bridge-<origin>-* marked with its .agent-bridge-origin, never anything else in a shared
# folder): ORPHAN when its job is gone, STALE when nothing was built in it for AB_STALE_DAYS days. With AB_APPLY=1 they
# are removed. Lines are tab-separated, so paths with spaces survive.
op_sweep() {
  local d n root days=${AB_STALE_DAYS:-7} age a x line tab
  tab="$(printf '\t')"
  root="$(bd_root)"
  for d in "$root/bridge-$pfx-"*; do
    [ -d "$d" ] || continue
    [ "$(cat "$d/.agent-bridge-origin" 2>/dev/null)" = "$pfx" ] || continue   # another origin's, or not ours at all
    n="${d##*/}"; n="${n#bridge-"$pfx"-}"
    line=""
    if [ ! -e "$(wt_of "$n")" ] && [ ! -d "$(jd_of "$n")" ]; then line="ORPHAN$tab$d"
    elif [ "$(ab_state "$n")" != running ]; then
      age=$(( ($(date +%s) - $(ab_mtime "$d")) / 86400 ))
      for x in "$d"/* "$d"/*/deps "$d"/*/*/deps; do [ -e "$x" ] || continue; a=$(( ($(date +%s) - $(ab_mtime "$x")) / 86400 )); [ "$a" -lt "$age" ] && age=$a; done
      [ "$age" -ge "$days" ] && line="STALE$tab$d$tab$age"
    fi
    [ -n "$line" ] || continue
    echo "$line"
    if [ "${AB_APPLY:-0}" = 1 ]; then rm -rf "$d" && echo "removed$tab$d"; fi
  done
}

op_run() {
  need_repo
  cd "$repo" || exit 2
  local code; code="$(ab_unb64 "$AB_USER_B64")"
  "$(ab_login_shell)" -lc "$code" < /dev/null
}

# A message from the client must be from the client's machine, for this one, and look like a message: the client sends
# the rule (AB_MSG_DEFS, lib/msg/check.jq) with the exchange. This is a first look for the sender's sake (it is told
# at once what was refused): the code is the sender's, so this machine's own client checks its inbox again before it
# uses anything in it. Without jq here only the size is checked.
AB_MSG_ONE=' if length != 1 then "not JSON" else .[0] | msg_reason($id; $from; $to) end'
ab_accept() { # <decoded file> <id>
  local t=$1 id=$2 why=ok jq dst="$mail/inbox/$2.json"; jq="$(command -v jq || true)"
  if [ "$(wc -c < "$t" | tr -d ' ')" -gt 1048576 ]; then why="larger than 1 MB"
  elif [ -n "$jq" ] && [ -n "${AB_MSG_DEFS:-}" ]; then why="$("$jq" -r -s --arg id "$id" --arg from "$pfx" --arg to "$AB_PEER" "$AB_MSG_DEFS$AB_MSG_ONE" "$t" 2>/dev/null)" || why="not JSON"; fi
  # The first one wins: a hard link never replaces a file that is there
  if [ "$why" = ok ]; then ln "$t" "$dst" 2>/dev/null || { [ -e "$dst" ] || mv -f "$t" "$dst"; }; return 0; fi
  mkdir -p "$mail/rejected"; mv -f "$t" "$mail/rejected/$id.json"
  printf '%s\t%s\t%s\t%s\n' "$(date +%s)" "$id" "$pfx" "$why" >> "$mail/rejected.log"
  ab_note_bad "$pfx"
  echo "REJECTED $id $why"
}
# LIVELIST, then "LIVE <name> <id>" for each agent session that is live here in this project (the activity journal's:
# not ended, seen in the last day), so a sender learns at once when nobody by the name it wrote to is there
ab_live() {
  declare -F abj_dir >/dev/null || return 0
  local f now; now=$(date +%s); echo LIVELIST
  for f in "$(abj_dir)"/sessions/*.json; do
    awk -v now="$now" -v p="$( [ -n "${AB_MACHINE:-}" ] || printf '%s' "${repo##*/}")" -v all="${AB_MACHINE:-}" '
      function val(k,   r) { if (match($0, "\"" k "\":\"[^\"]*\"")) return substr($0, RSTART + length(k) + 4, RLENGTH - length(k) - 5); return "" }
      { if ($0 ~ /"state":"ended"/) next
        u = 0; if (match($0, /"updated":[0-9]+/)) u = substr($0, RSTART + 10, RLENGTH - 10) + 0
        if (now - u >= 86400 || (all == "" && val("project") != p)) next   # (for the machine mailbox: the sessions of every project)
        n = val("name"); if (n == "") n = val("branch"); i = val("session")
        if (n !~ /^[A-Za-z0-9._\/-]+$/) n = "-"
        if (i !~ /^[A-Za-z0-9._-]+$/) next
        print "LIVE " n " " i
        if ($0 ~ /"state":"waiting"/ && now - u >= 180) print "WAITS " n " " i " " u " " (now - u) }' "$f" 2>/dev/null
  done
  # The files this project's sessions edited in the last 30 minutes, for the asker's overlap warnings: only when its
  # client asks (AB_EDITS=1, which only a full link can pass: serve builds its own variables and drops it), never for
  # the machine mailbox, and only what the journal holds (file tool calls are there at the level "tools" or more).
  # Cheap: the end of today's and yesterday's journal, one awk, 200 lines at most. Paths relative to the session's
  # folder only: nothing absolute, nothing with a ".." part.
  [ "${AB_EDITS:-}" = 1 ] && [ -z "${AB_MACHINE:-}" ] || return 0
  local d y; d="$(abj_dir)"; y="$(date -v-1d +%Y%m%d 2>/dev/null || date -d yesterday +%Y%m%d 2>/dev/null)"
  for f in "$d/events-$y.jsonl" "$d/events-$(date +%Y%m%d).jsonl"; do [ ! -f "$f" ] || tail -n 3000 "$f"; done 2>/dev/null \
    | awk -v now="$now" -v p="${repo##*/}" '
      function val(k,   r) { if (match($0, "\"" k "\":\"[^\"]*\"")) return substr($0, RSTART + length(k) + 4, RLENGTH - length(k) - 5); return "" }
      /"kind":"tool"/ && /"name":"(Edit|Write|MultiEdit|NotebookEdit|edit_file|write_file|replace|str_replace_based_edit_tool)"/ {
        if (!match($0, /"ts":[0-9]+/)) next; ts = substr($0, RSTART + 5, RLENGTH - 5) + 0
        if (now - ts > 1800 || val("project") != p) next
        f = val("detail"); gsub(/\\\\/, "/", f)
        if (f !~ /^[A-Za-z0-9._\/-]+$/ || length(f) > 200 || f ~ /^\// || f ~ /(^|\/)\.\.(\/|$)/) next
        b = val("branch"); if (b !~ /^[A-Za-z0-9._\/-]+$/ || length(b) > 200) b = "-"
        last[b " " f] = ts }
      END { for (k in last) { split(k, a, " "); print "EDITS " a[1] " " last[k] " " a[2] } }' | head -200
}
# The circuit breaker (the same as the clients'): a machine that delivered 5 messages this one rejected within 10
# minutes is paused for 10 (paused/<machine> in this machine's state folder); while it is, what it brings isn't taken
# (no ACK: it stays in its outbox, and comes again by itself once it resumes)
ab_paused_dir() { printf '%s/agent-bridge/paused' "${XDG_STATE_HOME:-$HOME/.local/state}"; }
ab_paused() { local u; [ -f "$(ab_paused_dir)/$1" ] && u="$(head -1 "$(ab_paused_dir)/$1")" && case $u in ''|*[!0-9]*) false ;; *) (( $(date +%s) < u )) ;; esac; }
ab_note_bad() {
  local n now; now=$(date +%s)
  ab_paused "$1" && return 0
  n="$(awk -F'\t' -v p="$1" -v t=$(( now - 600 )) '$3 == p && $1 + 0 >= t' "$mail/rejected.log" 2>/dev/null | wc -l | tr -d ' ')"
  [ "${n:-0}" -ge 5 ] || return 0
  mkdir -p "$(ab_paused_dir)" && echo $(( now + 600 )) > "$(ab_paused_dir)/$1"
  printf '%s\t%s\t%s\t%s\n' "$now" "-" "$1" "$n rejected messages from $1 in 10 minutes: nothing is taken from it for 10 minutes (it resumes by itself)" >> "$mail/rejected.log"
}
op_exchange() {
  # The agent-bridge installed here first, before anything else (also with no clone): the client keeps it, and knows
  # from it what this machine can take (a notify-idle subscription needs 0.12)
  echo "AB_VER=$(ab_installed_version)"
  # No clone of this project here: there is no mailbox, and none is made at a path that only a config names
  ab_signkey   # (this machine's signing key, and the asker's, kept: D2)
  ab_links     # (the machines this one reached lately: D3)
  if [ -z "${AB_MACHINE:-}" ] && ! { [ -d "$repo/.git" ] || [ -f "$repo/.git" ]; }; then echo NOREPO; return 0; fi
  ab_init
  ab_live
  local id b64 sig out="$mail/outbox/$pfx" f b n=0 paused="" key e
  ab_paused "$pfx" && paused=1
  while IFS="$(printf '\t')" read -r id b64 sig; do
    case $id in ''|*[!A-Za-z0-9-]*) continue ;; esac
    n=$((n + 1))
    [ -z "$paused" ] || continue   # (not taken, not acknowledged: it comes again once the pause is over)
    if [ -e "$mail/rejected/$id.json" ]; then echo "REJECTED $id it was rejected before (see rejected.log there)"
    elif [ ! -e "$mail/inbox/$id.json" ] && [ ! -e "$mail/archive/$id.json" ]; then
      ab_unb64 "$b64" > "$mail/inbox/.tmp-$id-$$" || : > "$mail/inbox/.tmp-$id-$$"   # (not base64: an empty file, rejected)
      # (its signature, kept next to it: this machine's own client checks it before it uses the message)
      case $sig in ''|*[!A-Za-z0-9+/=]*) ;; *) mkdir -p "$mail/sigs" && ab_unb64 "$sig" > "$mail/sigs/$id.sig" ;; esac
      ab_accept "$mail/inbox/.tmp-$id-$$" "$id"
      rm -f "$mail/inbox/.tmp-$id-$$"
    fi
    echo "ACK $id"
  done <<EOF
$(ab_unb64 "${AB_INCOMING:-}")
EOF
  # (the event signatures of what it brought, its author's: kept for relaying it further, D2)
  while IFS="$(printf '\t')" read -r id e; do
    case $id in ''|*[!A-Za-z0-9-]*) continue ;; esac
    case $e in ''|*[!A-Za-z0-9+/=]*) continue ;; esac
    { [ -e "$mail/inbox/$id.json" ] || [ -e "$mail/archive/$id.json" ]; } && mkdir -p "$mail/esigs" && ab_unb64 "$e" > "$mail/esigs/$id.sig"
  done <<EOF
$(ab_unb64 "${AB_ESIGS:-}")
EOF
  ab_relay_in; n=$((n + RELAY_N))   # (messages to keep for another machine, or relayed to this one: D3)
  (( n > 0 )) || ab_hold "$out"
  # Each message with this machine's signature (made with the key it uses for the asking machine), when it has one
  key="$HOME/.ssh/agent_bridge_${pfx}_ed25519"; [ -f "$key" ] || key=""
  for f in "$out"/*.json; do
    b="${f##*/}"
    echo "MSG ${b%.json} $(base64 < "$f" | tr -d '\n')$( [ -z "$key" ] || printf ' %s' "$(ssh-keygen -Y sign -q -f "$key" -n agent-bridge < "$f" 2>/dev/null | base64 | tr -d '\n')")"
    # (a task event or log entry: its author's event signature too, made here when this machine wrote it: D2)
    e="$mail/esigs/${b%.json}.sig"; [ -s "$e" ] || ab_esig "$f" "$e"
    [ ! -s "$e" ] || echo "ESIG ${b%.json} $(base64 < "$e" | tr -d '\n')"
  done
  # (what another machine left here for the asker to relay: each with its author's machine signature, D3)
  for f in "$mail/forward/$pfx"/*.json; do
    b="${f##*/}"; [ -s "${f%.json}.sig" ] || continue
    echo "FWD ${b%.json} $(base64 < "$f" | tr -d '\n') $(base64 < "${f%.json}.sig" | tr -d '\n')"
  done
  ab_sync   # (replicated logs: what each side lacks, D2)
}
# --- Relaying through a paired machine (D3) ---
# LINKS: the machines this one exchanged with in the last 10 minutes (reach/<machine>, stamped by its client), so an
# asker that can't reach one of them knows it can hand its messages for it to this one. AB_FORWARD ("<to>\t<id>\t<bytes>
# \t<its author's machine signature>" lines) is kept in forward/<to>/, apart from this machine's own mail and shown to
# no session; FWD lines offer it to <to> when it asks, and its confirm takes it away. AB_RELAYED (the same, without the
# <to>: messages relayed to this machine) goes into relay-in/ with the machine that delivered it, where this machine's
# own client checks the route and the author's signature before it takes one into the inbox.
ab_links() {
  local d="${XDG_STATE_HOME:-$HOME/.local/state}/agent-bridge/reach" l
  l="$(find "$d" -type f -mmin -10 2>/dev/null | sed 's|.*/||' | grep -E '^[a-z0-9][a-z0-9-]{0,30}$' | grep -vx "$pfx" | sort | tr '\n' ' ')"
  [ -z "$l" ] || echo "LINKS ${l% }"
}
RELAY_N=0
ab_relay_in() {
  local to id b e n=0 d
  RELAY_N=0
  while IFS="$(printf '\t')" read -r to id b e; do
    [[ $to =~ ^[a-z0-9][a-z0-9-]{0,30}$ && $id =~ ^[A-Za-z0-9-]{8,128}$ && $b =~ ^[A-Za-z0-9+/=]+$ && $e =~ ^[A-Za-z0-9+/=]+$ ]] || continue
    n=$((n + 1)); (( n <= 200 )) || break
    d="$mail/forward/$to"; mkdir -p "$d"
    if [ ! -e "$d/$id.json" ]; then ab_unb64 "$e" > "$d/$id.sig" && ab_unb64 "$b" | head -c 1048576 > "$d/.tmp-$id" && mv -f "$d/.tmp-$id" "$d/$id.json"; fi
    echo "FWDACK $id"
  done <<EOF
$(ab_unb64 "${AB_FORWARD:-}")
EOF
  while IFS="$(printf '\t')" read -r id b e; do
    [[ $id =~ ^[A-Za-z0-9-]{8,128}$ && $b =~ ^[A-Za-z0-9+/=]+$ && $e =~ ^[A-Za-z0-9+/=]+$ ]] || continue
    n=$((n + 1)); (( n <= 200 )) || break
    d="$mail/relay-in"; mkdir -p "$d"
    if [ ! -e "$mail/inbox/$id.json" ] && [ ! -e "$mail/archive/$id.json" ] && [ ! -e "$d/$id.json" ]; then
      ab_unb64 "$e" > "$d/$id.sig" && printf '%s\n' "$pfx" > "$d/$id.via" && ab_unb64 "$b" | head -c 1048576 > "$d/.tmp-$id" && mv -f "$d/.tmp-$id" "$d/$id.json"
    fi
    echo "FWDACK $id"
  done <<EOF
$(ab_unb64 "${AB_RELAYED:-}")
EOF
  RELAY_N=$n
}
# --- Replicated logs (D2): the task event logs and the project log, compared by digest, the missing events sent ---
# A key is "task:<id>" for a task this machine shares with the asker (an event from or to it, or it is in the task's
# pool) or "log:<yyyymm>" for a month of the project log; its digest is "<count> <the first 16 hex digits of the SHA-256
# of its sorted ids>". AB_SYNC brings the asker's ("<key> <count> <hash>" lines); for each key that differs, and each
# shared one it didn't name, the answer is "HAVE <key> <ids>". AB_WANT ("<key> <ids>") is answered with
# "EVENT <id> <its exact bytes> <its author's event signature>" (only what has one). AB_EVENTS ("<id>\t<bytes>\t<event
# signature>") goes into relay/, where this machine's own client checks the author's signature before it folds one.
ab_sha16() { if command -v sha256sum > /dev/null 2>&1; then sha256sum; else shasum -a 256; fi | cut -c1-16; }
ab_ev_ids() { awk '{ if (match($0, /"id": *"[A-Za-z0-9-]+"/)) { s = substr($0, RSTART, RLENGTH); sub(/^"id": *"/, "", s); sub(/"$/, "", s); print s } }' "$@" 2>/dev/null; }
ab_sync_keys() { # <machine>: "<key> <ids...>" for each log shared with it here
  local f k ids m
  for f in "$mail"/tasks/*.events; do
    grep -qE "\"(from|to)\": *\"$1/|\"pool_peers\": *\[[^]]*\"$1\"" "$f" 2>/dev/null || continue
    k="${f##*/}"; ids="$(ab_ev_ids "$f" | LC_ALL=C sort -u | tr '\n' ' ')"; echo "task:${k%.events} ${ids% }"
  done
  for f in "$mail"/log/*.json; do k="${f##*/}"; echo "${k:0:6} ${k%.json}"; done \
    | awk '$1 ~ /^[0-9][0-9][0-9][0-9][0-9][0-9]$/ { a[$1] = a[$1] " " $2 } END { for (m in a) print "log:" m a[m] }'
}
ab_sync_find() { # <id>: the file of that message here, as it came or was written
  local d f
  for d in inbox archive sent log; do [ -f "$mail/$d/$1.json" ] && { echo "$mail/$d/$1.json"; return 0; }; done
  for f in "$mail"/outbox/*/"$1.json"; do echo "$f"; return 0; done
  return 1
}
ab_sync() {
  [ -n "${AB_SYNC:-}${AB_WANT:-}${AB_EVENTS:-}" ] || return 0
  local k c h ids mine key n=0 id b e f
  if [ -n "${AB_SYNC:-}" ]; then
    mine="$(ab_sync_keys "$pfx")"
    # (every key it named, and every shared one here it didn't)
    while read -r k c h; do
      [[ $k =~ ^(task:[A-Za-z0-9-]{1,128}|log:[0-9]{6})$ ]] || continue
      ids="$(printf '%s\n' "$mine" | awk -v k="$k" '$1 == k { $1 = ""; print; exit }')"; ids="${ids# }"
      if [ -n "$ids" ]; then [ "$(printf '%s\n' $ids | grep -c .) $(printf '%s\n' $ids | LC_ALL=C sort | ab_sha16)" != "$c $h" ] || continue; fi
      echo "HAVE $k $ids"
    done <<EOF
$(ab_unb64 "$AB_SYNC")
EOF
    printf '%s\n' "$mine" | while read -r k ids; do
      [ -n "$k" ] || continue
      grep -q "^$k " < <(ab_unb64 "$AB_SYNC") || echo "HAVE $k $ids"
    done
  fi
  # (what the asker lacks: each with its author's event signature, or not at all)
  ab_unb64 "${AB_WANT:-}" | tr ' ' '\n' | grep -E '^[A-Za-z0-9-]{8,128}$' | head -500 | while read -r id; do
    f="$(ab_sync_find "$id")" && [ -s "$mail/esigs/$id.sig" ] || continue
    echo "EVENT $id $(base64 < "$f" | tr -d '\n') $(base64 < "$mail/esigs/$id.sig" | tr -d '\n')"
  done
  # (what this machine lacks: kept apart until its own client has checked each one's author)
  while IFS="$(printf '\t')" read -r id b e; do
    case $id in ''|*[!A-Za-z0-9-]*) continue ;; esac
    case $b$e in *[!A-Za-z0-9+/=]*) continue ;; esac
    n=$((n + 1)); (( n <= 500 )) || break
    if ! ab_sync_find "$id" > /dev/null && [ ! -e "$mail/relay/$id.json" ]; then
      mkdir -p "$mail/relay" && ab_unb64 "$b" | head -c 1048576 > "$mail/relay/.tmp-$id" && ab_unb64 "$e" > "$mail/relay/$id.sig" \
        && mv -f "$mail/relay/.tmp-$id" "$mail/relay/$id.json"
    fi
    echo "RELAYED $id"
  done <<EOF
$(ab_unb64 "${AB_EVENTS:-}")
EOF
}
# --- One signing key per machine, for events that travel on (D2, D3) ---
# ~/.ssh/agent_bridge_sign_ed25519: every exchange's answer names it (SIGNKEY), and the asker's (AB_SIGNKEY) is kept
# in allowed_signers.events beside this user's config, for the asking machine's name only, the first one it showed
# (a different one later is kept out, and noted). A task event or log entry this machine wrote is signed with it
# (namespace agent-bridge-event), over its exact bytes, so any machine that has this key on record can check it,
# however many machines it came through.
AB_SIGN_KEY="${AGENT_BRIDGE_SIGN_KEY:-$HOME/.ssh/agent_bridge_sign_ed25519}"   # (AGENT_BRIDGE_SIGN_KEY: the tests give each machine its own)
ab_esigners() { local c="${AGENT_BRIDGE_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/agent-bridge/peers.json}"; printf '%s/allowed_signers.events' "${c%/*}"; }
ab_signkey() {
  local f t b cur
  if [ ! -f "$AB_SIGN_KEY.pub" ]; then mkdir -p "$HOME/.ssh" && ssh-keygen -q -t ed25519 -N '' -C "agent-bridge-sign ${AB_PEER:-}" -f "$AB_SIGN_KEY" < /dev/null > /dev/null 2>&1 || true; fi
  [ ! -f "$AB_SIGN_KEY.pub" ] || echo "SIGNKEY ${AB_PEER:-} $(cut -d' ' -f1,2 "$AB_SIGN_KEY.pub")"
  read -r t b <<< "${AB_SIGNKEY:-}"
  [[ $pfx =~ ^[a-z0-9][a-z0-9-]{0,30}$ && $t == ssh-ed25519 && $b =~ ^AAAA[A-Za-z0-9+/]{20,100}=*$ ]] || return 0
  f="$(ab_esigners)"; cur="$(awk -v m="$pfx" '$1 == m { print $NF; exit }' "$f" 2>/dev/null)"
  if [ -z "$cur" ]; then mkdir -p "${f%/*}" && printf '%s namespaces="agent-bridge-event" ssh-ed25519 %s\n' "$pfx" "$b" >> "$f"
  elif [ "$cur" != "$b" ]; then mkdir -p "${XDG_STATE_HOME:-$HOME/.local/state}/agent-bridge" && echo "$b" > "${XDG_STATE_HOME:-$HOME/.local/state}/agent-bridge/signkey-conflict-$pfx"; fi
}
ab_esig() { # <message file> <signature file>: when it is a task event or log entry this machine wrote
  grep -qE '"kind": *"(task|log)"' "$1" 2>/dev/null && grep -qE "\"from\": *\"${AB_PEER:-?}/" "$1" 2>/dev/null || return 0
  [ -f "$AB_SIGN_KEY" ] || return 0
  mkdir -p "${2%/*}" && ssh-keygen -Y sign -q -f "$AB_SIGN_KEY" -n agent-bridge-event < "$1" > "$2" 2>/dev/null || rm -f "$2"
}
# A long poll: when the asking machine brought nothing (the caller checks that) and nothing waits for it here, hold
# the answer up to AB_WAIT seconds (45 at most) until a message for it lands in <outbox> (every writer renames a whole
# file into place), so it arrives in about a second instead of at the asker's next poll. Bounded: it ends at the
# deadline whatever happens. It also ends itself as soon as the asker is gone, without relying on sshd to stop it: every
# 5 s it writes an empty line (which every client skips), and once the connection is gone that write fails (SIGPIPE).
ab_hold() { # <outbox>
  local w="${AB_WAIT:-0}" end a beat
  case $w in ''|*[!0-9]*) return 0 ;; esac
  [ "${#w}" -le 3 ] && (( w > 0 )) || return 0; (( w <= 45 )) || w=45
  end=$((SECONDS + w)); beat=$((SECONDS + 5))
  while :; do
    a=( "$1"/*.json "$mail/forward/$pfx"/*.json ); (( ${#a[@]} == 0 )) || return 0   # (and what is left here to relay to it: D3)
    (( SECONDS < end )) || return 0
    if (( SECONDS >= beat )); then printf '\n' 2>/dev/null || exit 0; beat=$((SECONDS + 5)); fi
    sleep 1
  done
}
# One long poll for every mailbox the asking machine shares with this one (D1): AB_BOXES lists them, one a line,
# "<index> <clone here, or - for the machine's own mailbox> <1 when it asks for the files edited lately>" (tab-separated,
# 64 at most). Each one's exchange is answered at once, every line of it after its index; when none has a message for
# the asker, the answer is held up to AB_WAIT seconds (45 at most) until one does, and that mailbox's exchange follows.
# It brings nothing in (a client hands its messages over with an ordinary exchange), so it is a pull and nothing more.
hold_box() { # <index> <clone|-> <edits>: that mailbox's exchange, in a process of its own
  ( if [ "$2" = - ]; then AB_MACHINE=1 AB_REPO=""; else AB_MACHINE="" AB_REPO="$2"; fi
    AB_EDITS="$( [ "$3" = 1 ] && echo 1)" AB_INCOMING="" AB_WAIT=0 AB_ESIGS="" AB_SYNC="" AB_WANT="" AB_EVENTS="" AB_FORWARD="" AB_RELAYED=""   # (a pull, nothing more)
    ab_box
    if [ -z "$AB_MACHINE" ] && ab_tracked; then echo "FAILED $AB_TRACKED"; exit 0; fi
    op_exchange ) 2>/dev/null | sed "s/^/$1 /"
}
hold_mail() { ( if [ "$1" = - ]; then AB_MACHINE=1 AB_REPO=""; else AB_MACHINE="" AB_REPO="$1"; fi; ab_box; printf '%s' "$mail" ); }
op_hold() {
  local i r e n=0 out w="${AB_WAIT:-0}" end beat k a
  local -a idx=() rep=() edt=() box=()
  while IFS="$(printf '\t')" read -r i r e; do
    case $i in ''|*[!0-9]*) continue ;; esac
    [ "${#i}" -le 2 ] && [ -n "$r" ] || continue
    (( n < 64 )) || break
    idx+=("$i"); rep+=("$r"); edt+=("${e:-0}"); box+=("$(hold_mail "$r")"); n=$((n + 1))
  done <<EOF
$(ab_unb64 "${AB_BOXES:-}")
EOF
  out=""
  for (( k = 0; k < n; k++ )); do out+="$(hold_box "${idx[k]}" "${rep[k]}" "${edt[k]}")"$'\n'; done
  printf '%s' "$out"
  case $out in *" MSG "*) return 0 ;; esac
  case $w in ''|*[!0-9]*) return 0 ;; esac
  [ "${#w}" -le 3 ] && (( w > 0 )) || return 0; (( w <= 45 )) || w=45
  end=$((SECONDS + w)); beat=$((SECONDS + 5))
  while (( SECONDS < end )); do
    for (( k = 0; k < n; k++ )); do
      a=( "${box[k]}/outbox/$pfx"/*.json "${box[k]}/forward/$pfx"/*.json )   # (its mail, and what was left here to relay to it)
      if (( ${#a[@]} )); then hold_box "${idx[k]}" "${rep[k]}" "${edt[k]}"; return 0; fi
    done
    if (( SECONDS >= beat )); then printf '\n' 2>/dev/null || exit 0; beat=$((SECONDS + 5)); fi
    sleep 1
  done
}
# What the client took goes to sent/; what it wouldn't take (AB_REFUSED) goes to refused/, with a line in refused.log
# for this machine's watch
op_confirm() {
  local id
  for id in ${AB_REFUSED:-}; do
    case $id in *[!A-Za-z0-9-]*) continue ;; esac
    [ -f "$mail/outbox/$pfx/$id.json" ] || continue
    mkdir -p "$mail/refused"; mv -f "$mail/outbox/$pfx/$id.json" "$mail/refused/$id.json"
    printf '%s\t%s\t%s\t%s\n' "$(date +%s)" "$id" "$pfx" "it isn't a message $pfx reads (its rejected.log says why)" >> "$mail/refused.log"
  done
  for id in $AB_IDS; do
    case $id in *[!A-Za-z0-9-]*) continue ;; esac
    [ -f "$mail/outbox/$pfx/$id.json" ] && mv -f "$mail/outbox/$pfx/$id.json" "$mail/sent/$id.json"
    rm -f "$mail/forward/$pfx/$id.json" "$mail/forward/$pfx/$id.sig"   # (a relayed one, taken: D3)
  done
  return 0
}

# What this machine's monitor shows, for another machine's `agent-bridge monitor` (no repo needed): the machine (a
# quick look, no CPU sampling), then journal.sh's snapshot: its agent sessions, the machines using it, its jobs, and
# the events after AB_SINCE
op_activity() {
  printf 'MACHINE '; AB_QUICK=1 ab_machine_line
  if declare -F abj_snapshot >/dev/null; then abj_snapshot "${AB_SINCE:-0}"; else echo "NOW $(date +%s)"; fi
}

# The link answers: who and what this machine is, and how busy, cheaply (no repo needed)
op_ping() {
  local up=0 load cores
  if [ "$os" = Darwin ]; then
    up=$(( $(date +%s) - $(sysctl -n kern.boottime 2>/dev/null | sed -E 's/^[^0-9]*([0-9]+).*/\1/') ))
    load="$(sysctl -n vm.loadavg 2>/dev/null | awk '{ print $2 }')"; cores="$(sysctl -n hw.ncpu)"
  else
    up="$(awk '{ printf "%d", $1 }' /proc/uptime 2>/dev/null)"; load="$(awk '{ print $1 }' /proc/loadavg 2>/dev/null)"
    cores="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN)"
  fi
  printf 'PONG=1\nEPOCH=%s\nOS=%s\nHOST=%s\nUSER=%s\nUPTIME_S=%s\nLOAD1=%s\nCORES=%s\nREPO_OK=%s\nAB_VER=%s\n' "$(date +%s)" \
    "$( [ "$os" = Darwin ] && echo macos || echo linux )" "$(hostname -s 2>/dev/null || hostname)" "$USER" "${up:-0}" "${load:-?}" "${cores:-?}" \
    "$( [ -n "${AB_REPO:-}" ] && { [ -d "$repo/.git" ] || [ -f "$repo/.git" ]; } && echo 1 || echo 0)" "$(ab_installed_version)"
  [ -z "${AB_CAPS:-}" ] || printf 'CAPS=%s\n' "$(ab_caps)"
}

# The agent-bridge installed on this machine (what its pairing, mail and terminal command run; this script comes from
# the client): the plugin install-cli points at, else the newest one in Claude Code's plugin cache; "-" when none
ab_installed_version() {
  local f v best=""
  f="${XDG_DATA_HOME:-$HOME/.local/share}/agent-bridge/current/.claude-plugin/plugin.json"
  if [ -f "$f" ]; then best="$(sed -n 's/^[[:space:]]*"version":[[:space:]]*"\([0-9][0-9.]*\)".*/\1/p' "$f" | head -1)"
  else
    for f in "$HOME"/.claude/plugins/cache/*/agent-bridge/*/.claude-plugin/plugin.json; do
      [ -f "$f" ] || continue
      v="$(sed -n 's/^[[:space:]]*"version":[[:space:]]*"\([0-9][0-9.]*\)".*/\1/p' "$f" | head -1)"
      [ -n "$v" ] || continue
      if [ -z "$best" ] || [ "$(printf '%s\n%s\n' "$best" "$v" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)" = "$v" ]; then best="$v"; fi
    done
  fi
  echo "${best:--}"
}

# Folders this machine's own setup says hold projects, whatever their name or volume, searched before the usual ones:
# the folders of the repos the client already found here (AB_HINTS, "|"-separated), and of the projects Claude Code
# has opened here (~/.claude.json, read with jq when it's there). Too-wide roots (/, the home folder, system folders)
# are left to the list.
ab_learned_bases() {
  local p parent
  {
    [ -n "${AB_HINTS:-}" ] && tr '|' '\n' <<< "$AB_HINTS"
    [ -f "$HOME/.claude.json" ] && command -v jq > /dev/null 2>&1 && jq -r '(.projects // {}) | keys[]' "$HOME/.claude.json" 2>/dev/null
  } | while IFS= read -r p; do
    [ -n "$p" ] || continue
    p="$(ab_expand "$p")"; parent="${p%/*}"
    case $parent in "" | / | "$HOME" | /System* | /Library* | /usr* | /bin* | /sbin* | /etc* | /private* | /tmp* | /var* | /opt/homebrew*) continue ;; esac
    [ -d "$parent" ] && printf '%s\n' "$parent"
  done
}

# Where this project's clone is on this machine: repos that hold its first commit, the configured one first, then
# the folders learned from this machine's setup, then the usual source folders (three levels down; worktrees,
# dependency and system folders skipped). AB_CHECK=<path> checks just that one.
op_locate_repo() {
  local root="${AB_ROOT_COMMIT:-}" d g seen=" " n=0 base
  [[ $root =~ ^[0-9a-f]{40,64}$ ]] || ab_fail "locate_repo needs the project's first commit"
  ab_has_root() { { [ -d "$1/.git" ] || [ -f "$1/.git" ]; } && git -C "$1" cat-file -e "$root^{commit}" 2>/dev/null; }
  # One folder is one clone however it's spelled: by device and inode (macOS ignores case, so ~/GitHub/x and
  # ~/github/x are the same folder, and pwd -P keeps the case it was given), by path where stat can't say
  ab_found() {
    local r; r="$(stat -c '%d:%i' "$1" 2>/dev/null || stat -f '%d:%i' "$1" 2>/dev/null)" || r=""
    [ -n "$r" ] || r="$(cd "$1" 2>/dev/null && pwd -P)" || return 0
    case $seen in *" $r "*) return 0 ;; esac; seen+="$r "; echo "REPO $1"
  }
  if [ -n "${AB_CHECK:-}" ]; then d="$(ab_expand "$AB_CHECK")"; ab_has_root "$d" && ab_found "$d"; return 0; fi
  { [ -n "${AB_REPO:-}" ] && ab_has_root "$repo" && ab_found "$repo"
  local -a learned=(); local scanned=$'
' nl=$'
'
  while IFS= read -r base; do learned+=("$base"); done < <(ab_learned_bases)
  for base in ${learned[@]+"${learned[@]}"} "$HOME/src" "$HOME/code" "$HOME/GitHub" "$HOME/github" "$HOME/Projects" "$HOME/projects" "$HOME/dev" "$HOME/Developer" \
      "$HOME/work" "$HOME/repos" "$HOME/git" "$HOME/source" "$HOME/workspace" "$HOME"; do
    [ -d "$base" ] || continue
    case $scanned in *"$nl$base$nl"*) continue ;; esac; scanned+="$base$nl"
    while IFS= read -r g; do
      d="${g%/.git}"
      case $d in */.claude/worktrees/*) continue ;; esac
      n=$((n + 1)); (( n > 400 )) && break
      ab_has_root "$d" && ab_found "$d"
    done < <(find "$base" -maxdepth 3 \( -name node_modules -o -name target -o -name .cache -o -name Library -o -name .Trash \
               -o -name Documents -o -name Desktop -o -name Downloads -o -name Pictures -o -name Movies -o -name Music -o -name worktrees \) -prune \
               -o -name .git -print 2>/dev/null)
  done; } | awk -v p="$AB_PROJECT" '{ n = split($2, x, "/"); if (x[n] == p) print; else rest[++m] = $0 } END { for (i = 1; i <= m; i++) print rest[i] }'
  return 0
}

# What another machine does here goes into this machine's activity journal, for the owner's monitor here: who, which
# project, which operation, a short detail and how it ended (one event when it ends). Looking around (ping, status,
# logs, the mailbox...) only marks that machine as connected.
ab_op_detail() {
  case $1 in
    run) abj_short "$(ab_unb64 "${AB_USER_B64:-}")" 120 ;;
    job_start) printf '%s%s' "$(paste -sd, - < "$(jd_of "$name")/steps.txt" 2>/dev/null)" "$( [ "${AB_BG:-0}" = 1 ] && echo ' (background)')" ;;
    sync) printf '%s' "${AB_SHA:0:12}" ;;
    checkout_update) printf '%s at %s' "${AB_BRANCH:-}" "${AB_SHA:0:12}" ;;
    remove) printf '%s' "${AB_NAMES:-}" ;;
    sweep) if [ "${AB_APPLY:-0}" = 1 ]; then echo applied; else echo "dry run"; fi ;;
  esac
}
ab_op_end() {
  local rc=$1
  abj_add peer op "$AB_OP" "$(ab_op_detail "$AB_OP" 2>/dev/null)" origin "$pfx" session "${AB_SESSION:-}" project "${repo##*/}" \
    job "$name" exit "$rc" dur_s "$(( $(date +%s) - AB_OP_T0 ))"
}
ab_op() {
  case $1 in
    check|doctor|status|sync_prep|sync|checkout_prep|checkout_update|job_start|logs|wait|stop|ls|fetch_prep|rm_bundles|remove|locate|result|clean_scan|sweep|run|exchange|confirm|ping|locate_repo|activity|artifact_prep|artifact_take|artifact_cut|hold) ;;
    *) ab_fail "unknown operation '$1' (client and peer versions differ?)" ;;
  esac
  case $1 in ping|locate_repo|activity|doctor) ;; *) [ -n "${AB_MACHINE:-}" ] || ! ab_tracked || ab_fail "$AB_TRACKED" ;; esac   # (doctor says it as a FAIL line)
  if declare -F abj_add >/dev/null && [ "$pfx" != "${AB_PEER:-}" ]; then   # (a machine's own monitor reading itself: nothing)
    abj_presence "$pfx" "${AB_SESSION:-}" "$1" "${repo##*/}"
    case $1 in
      ping|exchange|hold|confirm|status|activity|logs|wait|ls|result|locate|clean_scan|rm_bundles|sync_prep|checkout_prep|fetch_prep|check|doctor|locate_repo) ;;
      *) AB_OP=$1; AB_OP_T0=$(date +%s); trap 'ab_op_end $?' EXIT ;;
    esac
  fi
  # The machines that start work here (used-by/<machine>): with what this machine starts elsewhere (started-on/), it
  # tells which way trust goes, so that a key kept only as a way back can go by itself (lib/pair/trust.sh)
  case $1 in job_start|sync|run|checkout_update) [ "$pfx" = "${AB_PEER:-}" ] || { local u="${XDG_STATE_HOME:-$HOME/.local/state}/agent-bridge/used-by"; mkdir -p "$u" 2>/dev/null && date +%s > "$u/$pfx" 2>/dev/null; } ;; esac
  "op_$1"
}
