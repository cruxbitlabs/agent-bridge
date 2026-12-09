# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge: runs a job's steps on a macOS/Linux peer, detached from the SSH session (bash runner.sh <job dir>).
#
# Each step gets its own log (steps/NN-name.log) and exit code (steps/NN-name.exit), copied live into log.txt, and a
# one-line summary (summary.awk). The job's exit code is the first failing step's. With fail_fast the rest are
# skipped after a failure. The machine stays awake meanwhile (macOS: caffeinate; Linux: systemd-inhibit, where allowed).
# A background job then posts a done message for the machine that started it, into the outbox it takes it from.
jd=$1
. "$jd/job.env"
echo $$ > "$jd/pid"
job_mail="${job_mail:-$job_bridge}"   # the mailbox (a job started by an older client has it beside the job logs)
# This machine's activity journal (the peer's journal functions, saved by job_start): the job's queue, steps and end
[ ! -s "$jd/journal.sh" ] || . "$jd/journal.sh"
# shellcheck disable=SC2034   # read by the journal's functions
ABJ_MACHINE="$job_peer"
jj() { if declare -F abj_job >/dev/null; then abj_job "$job_origin" "${job_project:-}" "$job_name" "$@" session "$job_session"; fi; return 0; }
je() { if declare -F abj_add >/dev/null; then abj_add job "$@" origin "$job_origin" session "$job_session" project "${job_project:-}" job "$job_name"; fi; return 0; }
if command -v caffeinate >/dev/null 2>&1; then caffeinate -i -w $$ >/dev/null 2>&1 &
elif command -v systemd-inhibit >/dev/null 2>&1; then   # Linux: a sleep lock for as long as this runner lives (where the system grants one)
  systemd-inhibit --what=idle:sleep --who=agent-bridge --why="agent-bridge job $job_name" --mode=block sh -c "while kill -0 $$ 2>/dev/null; do sleep 15; done" </dev/null >/dev/null 2>&1 &
fi

tag="[$job_peer job $job_name]"
log() { printf '%s\n' "$*" >> "$jd/log.txt"; }
# The lid (lib/peer/posix.sh, ab_lid_hold): may close while this job runs on AC power. Held by a process of its own,
# outside this one's tree (the subshell exits at once), so a stop can't skip the release.
if [ -s "$jd/lid.sh" ]; then . "$jd/lid.sh"; ( ab_lid_hold $$ "$jd" "$tag" < /dev/null > /dev/null 2>&1 & ); fi
json_str() { # a JSON string literal of $1
  printf '%s' "$1" | tr -d '\000-\010\013\014\016-\037' | awk 'BEGIN { ORS = ""; printf "\"" }
    { n = split($0, p, /\\/); s = p[1]; for (i = 2; i <= n; i++) s = s "\\\\" p[i]; $0 = s; gsub(/"/, "\\\""); gsub(/\t/, "\\t"); gsub(/\r/, "\\r"); if (NR > 1) printf "\\n"; printf "%s", $0 }
    END { printf "\"" }'
}

# Expected outputs (job --expect): deleted before the first step, so a run that fails early can never leave an old
# report behind that looks new; each must exist after the last step, or the job exits 65. "@build/x" is in the build
# folder, anything else in the worktree (the client allows only plain relative paths).
expect_path() { case $1 in @build/*) printf '%s/%s' "$job_build" "${1#@build/}" ;; *) printf '%s/%s' "$job_wt" "$1" ;; esac; }
if [ -s "$jd/expect.txt" ]; then
  while IFS= read -r p; do [ -n "$p" ] && rm -rf "$(expect_path "$p")"; done < "$jd/expect.txt"
fi

new_id() { printf '%s-%s-%s' "$(date +%Y%m%dT%H%M%S)" "$job_peer" "$(od -An -N4 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n' | grep -E '^[0-9a-f]{8}$' || printf '%04x%04x' $RANDOM $RANDOM)"; }
# A task event for the job's task (job --task): into the outbox for the machine that started the job, and into this
# machine's own log of the task, so both boards show what the job did. One line of JSON.
# Its stamp comes after the newest event the starting machine held for the task (job_task_floor) and after this job's
# own earlier ones, whatever this machine's clock says: the fold orders by the stamp. Call stamp before each post.
ts_last="${job_task_floor:-0}"; [[ $ts_last =~ ^[0-9]{1,10}$ ]] || ts_last=0
stamp() { local n; n=$(date +%s); if (( n <= ts_last )); then n=$(( ts_last + 1 )); fi; ts_last=$n; echo "$n" > "$jd/task-epoch"; }
post() { # <id> task <subject> <body> <data json> <seq>
  local out="$job_mail/outbox/$job_origin" line
  mkdir -p "$out" "$job_mail/sent" "$job_mail/tasks"
  line="$(printf '{"protocol":"agent-bridge/2","id":%s,"from":%s,"from_host":%s,"to":%s,"kind":"task","task":%s,"thread":%s,"reply_to":%s,"seq":%s,"created_at":%s,"created_epoch":%s,"subject":%s,"body":%s,"data":%s,"refs":{"job":%s,"branch":%s,"log":%s,"peer":%s}}' \
    "$(json_str "$1")" "$(json_str "$job_peer/job-$job_name")" "$(json_str "$(hostname -s 2>/dev/null || hostname)")" \
    "$(json_str "$job_origin/$job_session")" "$(json_str "$job_task")" "$(json_str "$job_task")" "$(json_str "$job_task")" "$6" \
    "$(json_str "$(date +%Y-%m-%dT%H:%M:%S%z | sed -E 's/([0-9]{2})$/:\1/')")" "$ts_last" "$(json_str "$3")" "$(json_str "$4")" "$5" \
    "$(json_str "$job_name")" "$(json_str "bridge/$job_origin/$job_name-wt")" "$(json_str "$jd/log.txt")" "$(json_str "$job_peer")")"
  printf '%s\n' "$line" > "$out/.tmp-$1" && mv -f "$out/.tmp-$1" "$out/$1.json"
  grep -qF "\"id\":$(json_str "$1")" "$job_mail/tasks/$job_task.events" 2>/dev/null || printf '%s\n' "$line" >> "$job_mail/tasks/$job_task.events"
}
# The machine that started the job takes its messages from this outbox (its watch holds a long poll here, so they arrive
# in about a second): nothing goes back from this machine by itself, and this machine needs no key into that one.
push() { :; }
nsteps="$(grep -c . "$jd/steps.txt")"; si=0
# The machine while the job runs: every 5 s, "<epoch> <cpu %> <free RAM GB>" in metrics.tsv (per-step peaks come from it)
ncpu="$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 1)"
sample() {
  local cpu ram
  cpu="$(ps -A -o %cpu= 2>/dev/null | awk -v n="$ncpu" '{ s += $1 } END { v = s / n; if (v > 100) v = 100; printf "%d", v + 0.5 }')"
  if [ -r /proc/meminfo ]; then ram="$(awk '/^MemAvailable:/ { printf "%.1f", $2 / 1048576 }' /proc/meminfo)"
  else ram="$(vm_stat 2>/dev/null | awk '/page size of/ { ps = $8 } /Pages free/ { f = $3 } /Pages inactive/ { i = $3 } /Pages speculative/ { p = $3 } END { printf "%.1f", (f + i + p) * ps / 1073741824 }')"; fi
  printf '%s %s %s\n' "$(date +%s)" "${cpu:-0}" "${ram:-0}" >> "$jd/metrics.tsv"
}
: > "$jd/metrics.tsv"
# A gap of more than a minute between two samples is the machine asleep (a closed lid, or put to sleep): said in the
# log as it wakes, and each step's slept_s (step_metrics) counts it
( last=$(date +%s)
  while :; do
    sample; sleep 5; now=$(date +%s)
    (( now - last > 65 )) && log "$tag this machine slept for about $(( (now - last + 30) / 60 )) min (its lid closed, or it was put to sleep); the job went on when it woke"
    last=$now
  done ) </dev/null >/dev/null 2>&1 &
sampler=$!
slot=""; sdir="${TMPDIR:-/tmp}/agent-bridge-slots-$(id -u)"
trap 'kill $sampler 2>/dev/null; [ -z "$slot" ] || rm -rf "${sdir:?}/$slot"' EXIT
# The peer's cap on parallel jobs (max_jobs), shared by every project and every machine that sends jobs here: take a
# slot (an atomic mkdir) before the first step, or wait as "queued". A slot whose runner died is taken over.
if [[ ${job_max:-} =~ ^[1-9][0-9]*$ ]]; then
  mkdir -p "$sdir"; chmod 700 "$sdir" 2>/dev/null
  while [ -z "$slot" ]; do
    for (( i = 1; i <= job_max; i++ )); do
      if mkdir "$sdir/$i" 2>/dev/null; then echo $$ > "$sdir/$i/pid"; slot=$i; break; fi
      op="$(cat "$sdir/$i/pid" 2>/dev/null)"
      if [ -n "$op" ] && ! kill -0 "$op" 2>/dev/null; then rm -rf "${sdir:?}/$i"; fi
    done
    [ -n "$slot" ] && break
    [ -e "$jd/queued" ] || { touch "$jd/queued"; log "$tag queued: $job_max job(s) already run on $job_peer (max_jobs)"; jj queued steps "$nsteps"; je queued "$job_name" "waits for one of $job_max slots"; }
    [ -e "$jd/stopped" ] && exit 143
    sleep 5
  done
  [ ! -e "$jd/queued" ] || { rm -f "$jd/queued"; log "$tag got a slot ($slot of $job_max)"; }
fi
step_metrics() { # <step> <start epoch>: one "metrics" line for result.txt (slept_s: time asleep, gaps in the samples)
  local now; now=$(date +%s); sample
  awk -v a="$2" -v b="$now" -v s="$1" '$1 >= a && $1 <= b { if ($2 > p) p = $2; if (m == "" || $3 < m) m = $3; if (t != "" && $1 - t > 65) z += $1 - t - 5; t = $1 }
    END { printf "metrics %s: duration_s=%d peak_cpu=%d min_ram_free_gb=%s%s\n", s, b - a, p, (m == "" ? "-" : m), (z > 0 ? " slept_s=" z : "") }' "$jd/metrics.tsv"
}
slept_note() { # <metrics line>: " (this machine slept N min during it)", or nothing
  printf '%s\n' "$1" | awk '{ for (i = 3; i <= NF; i++) if ($i ~ /^slept_s=/) { sub("slept_s=", "", $i); printf " (this machine slept %d min during it)", ($i + 30) / 60 } }'
}
# "started" once it holds a slot (a queued job is not running yet)
[ -z "${job_task:-}" ] || { tid="$(new_id)"; stamp; post "$tid" task "$job_peer job $job_name: started" "Job $job_name started on $job_peer ($nsteps step(s))." '{"event": "started", "pct": 0}' 0; push "$tid" & }
start=$(date +%s); first=0; : > "$jd/result.txt"
jj running steps "$nsteps" started "$start"; je started "$job_name" "$(paste -sd, - < "$jd/steps.txt")"
while IFS= read -r s; do
  [ -n "$s" ] || continue
  if [ "$first" -ne 0 ] && [ "$job_fail_fast" = 1 ]; then
    echo skipped > "$jd/steps/$s.exit"
    line="step $s: skipped (an earlier step failed)"
    echo "$line" >> "$jd/result.txt"; log "$tag $line"; continue
  fi
  sstart=$(date +%s); sample
  jj running step "$s" steps "$nsteps" started "$start"
  # (the safe tier: each step inside this machine's sandbox, lib/job/sandbox.sh)
  if [ "${job_sandbox:-}" = 1 ]; then set -- bash "$jd/sandbox.sh" "$jd" "$job_shell" -l "$jd/step.sh" "$jd" "$jd/steps/$s.sh"
  else set -- "$job_shell" -l "$jd/step.sh" "$jd" "$jd/steps/$s.sh"; fi
  "$@" < /dev/null 2>&1 | tee "$jd/steps/$s.log" >> "$jd/log.txt"
  code=${PIPESTATUS[0]}
  [ -e "$jd/stopped" ] && exit 143
  echo "$code" > "$jd/steps/$s.exit"
  mline="$(step_metrics "$s" "$sstart")"
  line="step $s: exit $code$(awk -f "$jd/summary.awk" "$jd/steps/$s.log")$(slept_note "$mline")"
  echo "$line" >> "$jd/result.txt"; log "$tag $line"
  je step "$s" "${line#step "$s": }" exit "$code" dur_s "$(( $(date +%s) - sstart ))"
  echo "$mline" >> "$jd/result.txt"
  if [ "$code" -ne 0 ] && [ "$first" -eq 0 ]; then first=$code; fi
  si=$(( si + 1 ))
  if [ -n "${job_task:-}" ] && (( si < nsteps )); then
    tid="$(new_id)"; stamp
    post "$tid" task "$job_peer job $job_name: step $si/$nsteps" "$line" "{\"event\": \"progress\", \"pct\": $(( 100 * si / nsteps )), \"step\": $(json_str "$s"), \"exit\": $code}" "$si"
    push "$tid" &
  fi
done < "$jd/steps.txt"
if [ -s "$jd/expect.txt" ]; then
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    if [ -e "$(expect_path "$p")" ]; then line="expected output: $p"
    else line="expected output missing: $p (the job didn't produce it)"; [ "$first" -eq 0 ] && first=65; fi
    echo "$line" >> "$jd/result.txt"; log "$tag $line"
  done < "$jd/expect.txt"
fi
min=$(awk -v s=$(( $(date +%s) - start )) 'BEGIN { printf "%.1f", s / 60 }')
log "$tag exit $first after $min min"
echo "$first" > "$jd/exit"
jj "$( [ "$first" -eq 0 ] && echo "done" || echo "failed" )" exit "$first" started "$start"
je end "$job_name" "exit $first after $min min" exit "$first" dur_s "$(( $(date +%s) - start ))"
[ "$job_bg" = 1 ] || [ -n "${job_task:-}" ] || exit "$first"

# The done message for a background job (or, with a task, the task's last event)
id="$(new_id)"
body="Job $job_name on $job_peer ended with exit $first after $min min.
$(cat "$jd/result.txt")
Log: $jd/log.txt (agent-bridge $job_peer logs $job_name [--step NN])

Last lines:
$(tail -n 15 "$jd/log.txt")"
if [ -n "${job_task:-}" ]; then
  ev="done"; [ "$first" -eq 0 ] || ev=failed
  stamp; post "$id" task "$job_peer job $job_name: $ev, exit $first after $min min" "$body" "{\"event\": \"$ev\", \"exit\": $first, \"pct\": 100, \"job\": $(json_str "$job_name")}" $(( nsteps + 1 ))
  push "$id"
  exit "$first"
fi
reply_to=null; [ -z "$job_reply_to" ] || reply_to="$(json_str "$job_reply_to")"
out="$job_mail/outbox/$job_origin"
mkdir -p "$out" "$job_mail/sent"
{
  printf '{\n  "protocol": "agent-bridge/1",\n  "id": %s,\n  "from": %s,\n  "from_host": %s,\n' \
    "$(json_str "$id")" "$(json_str "$job_peer/job-$job_name")" "$(json_str "$(hostname -s 2>/dev/null || hostname)")"
  printf '  "to": %s,\n  "kind": "done",\n  "reply_to": %s,\n  "created_at": %s,\n  "created_epoch": %s,\n' \
    "$(json_str "$job_origin/$job_session")" "$reply_to" "$(json_str "$(date +%Y-%m-%dT%H:%M:%S%z | sed -E 's/([0-9]{2})$/:\1/')")" "$(date +%s)"
  printf '  "subject": %s,\n  "body": %s,\n' "$(json_str "$job_peer job $job_name: exit $first after $min min")" "$(json_str "$body")"
  printf '  "refs": {"job": %s, "branch": %s, "log": %s, "exit": %s, "peer": %s}\n}\n' "$(json_str "$job_name")" \
    "$(json_str "bridge/$job_origin/$job_name-wt")" "$(json_str "$jd/log.txt")" "$first" "$(json_str "$job_peer")"
} > "$out/.tmp-$id" && mv -f "$out/.tmp-$id" "$out/$id.json"
push "$id"
exit "$first"
