# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge: runs a job's steps on a macOS/Linux peer, detached from the SSH session (bash runner.sh <job dir>).
#
# Each step gets its own log (steps/NN-name.log) and exit code (steps/NN-name.exit), copied live into log.txt, and a
# one-line summary (summary.awk). The job's exit code is the first failing step's. With fail_fast the rest are
# skipped after a failure. macOS stays awake meanwhile (caffeinate). A background job then posts a done message to the
# machine that started it: pushed at once when back_ssh works, otherwise it waits in the outbox for the next exchange.
jd=$1
. "$jd/job.env"
echo $$ > "$jd/pid"
if command -v caffeinate >/dev/null 2>&1; then caffeinate -i -w $$ >/dev/null 2>&1 & fi

tag="[$job_peer job $job_name]"
log() { printf '%s\n' "$*" >> "$jd/log.txt"; }
json_str() { # a JSON string literal of $1
  printf '%s' "$1" | tr -d '\000-\010\013\014\016-\037' | awk 'BEGIN { ORS = ""; printf "\"" }
    { gsub(/\\/, "\\\\"); gsub(/"/, "\\\""); gsub(/\t/, "\\t"); gsub(/\r/, "\\r"); if (NR > 1) printf "\\n"; printf "%s", $0 }
    END { printf "\"" }'
}

# Expected outputs (job --expect): deleted before the first step, so a run that fails early can never leave an old
# report behind that looks new; each must exist after the last step, or the job exits 65. "@build/x" is in the build
# folder, anything else in the worktree (the client allows only plain relative paths).
expect_path() { case $1 in @build/*) printf '%s/%s' "$job_build" "${1#@build/}" ;; *) printf '%s/%s' "$job_wt" "$1" ;; esac; }
if [ -s "$jd/expect.txt" ]; then
  while IFS= read -r p; do [ -n "$p" ] && rm -rf "$(expect_path "$p")"; done < "$jd/expect.txt"
fi

start=$(date +%s); first=0; : > "$jd/result.txt"
while IFS= read -r s; do
  [ -n "$s" ] || continue
  if [ "$first" -ne 0 ] && [ "$job_fail_fast" = 1 ]; then
    echo skipped > "$jd/steps/$s.exit"
    line="step $s: skipped (an earlier step failed)"
    echo "$line" >> "$jd/result.txt"; log "$tag $line"; continue
  fi
  "$job_shell" -l "$jd/step.sh" "$jd" "$jd/steps/$s.sh" < /dev/null 2>&1 | tee "$jd/steps/$s.log" >> "$jd/log.txt"
  code=${PIPESTATUS[0]}
  [ -e "$jd/stopped" ] && exit 143
  echo "$code" > "$jd/steps/$s.exit"
  line="step $s: exit $code$(awk -f "$jd/summary.awk" "$jd/steps/$s.log")"
  echo "$line" >> "$jd/result.txt"; log "$tag $line"
  if [ "$code" -ne 0 ] && [ "$first" -eq 0 ]; then first=$code; fi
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
[ "$job_bg" = 1 ] || exit "$first"

# The done message for a background job
id="$(date +%Y%m%dT%H%M%S)-$job_peer-$(printf '%04x' $(( RANDOM * 2 + RANDOM % 2 )))"
body="Job $job_name on $job_peer ended with exit $first after $min min.
$(cat "$jd/result.txt")
Log: $jd/log.txt (agent-bridge $job_peer logs $job_name [--step NN])

Last lines:
$(tail -n 15 "$jd/log.txt")"
reply_to=null; [ -z "$job_reply_to" ] || reply_to="$(json_str "$job_reply_to")"
out="$job_bridge/outbox/$job_origin"
mkdir -p "$out" "$job_bridge/sent"
{
  printf '{\n  "protocol": "agent-bridge/1",\n  "id": %s,\n  "from": %s,\n  "from_host": %s,\n' \
    "$(json_str "$id")" "$(json_str "$job_peer/job-$job_name")" "$(json_str "$(hostname -s 2>/dev/null || hostname)")"
  printf '  "to": %s,\n  "kind": "done",\n  "reply_to": %s,\n  "created_at": %s,\n  "created_epoch": %s,\n' \
    "$(json_str "$job_origin/$job_session")" "$reply_to" "$(json_str "$(date +%Y-%m-%dT%H:%M:%S%z | sed -E 's/([0-9]{2})$/:\1/')")" "$(date +%s)"
  printf '  "subject": %s,\n  "body": %s,\n' "$(json_str "$job_peer job $job_name: exit $first after $min min")" "$(json_str "$body")"
  printf '  "refs": {"job": %s, "branch": %s, "log": %s, "exit": %s, "peer": %s}\n}\n' "$(json_str "$job_name")" \
    "$(json_str "bridge/$job_origin/$job_name-wt")" "$(json_str "$jd/log.txt")" "$first" "$(json_str "$job_peer")"
} > "$out/.tmp-$id" && mv -f "$out/.tmp-$id" "$out/$id.json"

if [ -n "$job_back_ssh" ] && [ -n "$job_back_recv" ]; then
  printf '%s\t%s\n' "$id" "$(base64 < "$out/$id.json" | tr -d '\n')" > "$jd/push.txt"
  ssh -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ServerAliveCountMax=4 \
    "$job_back_ssh" "$job_back_recv" < "$jd/push.txt" > /dev/null 2>&1 &
  sp=$!
  ( sleep 45; kill "$sp" ) > /dev/null 2>&1 &
  wp=$!
  if wait "$sp"; then mv -f "$out/$id.json" "$job_bridge/sent/$id.json"; fi
  kill "$wp" 2> /dev/null
  rm -f "$jd/push.txt"
fi
exit "$first"
