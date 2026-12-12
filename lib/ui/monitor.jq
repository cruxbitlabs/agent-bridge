# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge monitor in a terminal: the model (MON_MODEL_JQ) as a screen. ui.ps1's Write-UiMonitor is the twin.
# Arguments: $now, $w and $h (the terminal), $color, $uni (UTF-8) and $hint. Every text of the model is cleaned here
# first, since some of it comes from other machines: no control character reaches the terminal but this file's own.
def clean: walk(if type == "string" then gsub("[\\x{00}-\\x{1f}\\x{7f}-\\x{9f}]+"; " ") else . end);
def s: if . == null then "" else tostring end;
def c($sgr): if $color == "1" then "\u001b[\($sgr)m\(.)\u001b[0m" else . end;
def g($u; $a): if $uni == "1" then $u else $a end;
def cut($n): s | if length > $n then .[:([$n - 1, 0] | max)] + g("…"; "~") else . end;
def pad($n): cut($n) | . + " " * ([$n - length, 0] | max);
def age: if . == null then "?" elif . < 10 then "now" elif . < 60 then "\(.)s ago" elif . < 3600 then "\(. / 60 | floor)m ago" elif . < 86400 then "\(. / 3600 | floor)h ago" else "\(. / 86400 | floor)d ago" end;
def os: {"macos": "macOS", "linux": "Linux", "windows": "Windows"}[s] // "?";
def dot: g(" · "; ", ");
def n1: . * 10 | round / 10;
def title: "  \(c("1"))";
# What an event says, in words. key: events in a row with the same one become one line, with a count
def edits: IN("Edit", "Write", "MultiEdit", "NotebookEdit", "apply_patch");
def key: if .src == "hook" and .kind == "tool" then [.machine, .agent, .session, (if .name == "Bash" then "run" elif (.name | edits) then "edit" else .name end)] else [.ts, .src, .kind, .name, .detail] end;
def who: if .src == "hook" then (.agent // "agent") elif .src == "peer" then (.origin // "?") else "job" end;
def what($n):
  if .src == "hook" then
    (if .kind == "tool" then
       (if .name == "Bash" then (if $n > 1 then "ran \($n) commands" else "ran \(.detail | s)" end)
        elif (.name | edits) then (if $n > 1 then "made \($n) edits" else "edited \(.detail | s)" end)
        else "used \(.name | s | sub("^mcp__"; "") | gsub("__"; " "))\(if $n > 1 then " \($n) times" else "" end)" end)
     elif .kind == "prompt" then "was asked: \(.detail | s)"
     elif .name == "idle" then "finished, and is idle"
     elif .name == "started" then "session started" elif .name == "ended" then "session ended"
     elif .name == "waiting" then "needs its owner: \(.detail | s)"
     else "\(.name | s) \(.detail | s)" end)
  elif .src == "peer" then "\({"job_start": "started a job:", "sync": "sent code:", "run": "ran a command:"}[.name | s] // "used this machine: \(.name | s)") \(.detail | s)\(if (.exit // 0) != 0 then " (failed, exit \(.exit))" else "" end)"
  elif .src == "job" then "\(.job // .name | s): \(if .kind == "end" then (if (.exit // 1) == 0 then "passed" else "failed, exit \(.exit | s)" end) else (if .kind == "step" then "step \(.name | s) " else "\(.kind | s) " end) + (.detail | s) end)"
  else "\(.kind | s) \(.name | s) \(.detail | s)" end;
clean
| ([.machines[].name | length] | max // 8 | [., 24] | min) as $nw
| ([.sessions[] | select(.state != "ended")] | sort_by({"waiting": 0, "working": 1}[.state] // 2, -(.updated // 0))) as $ss
| [.jobs[] | select(.state == "running" or $now - (.updated // 0) < 3600)] as $js
| [.connected[] | select(.op | IN("activity", "hold") | not)] as $cs
| [ "", "  \(g("⇄"; "<->") | c("1;94")) \("Monitor" | c("1"))  \("\($now | strflocaltime("%H:%M:%S"))\(if $hint != "" then dot + $hint else "" end)" | c("2"))", "",
    ("Machines" | title),
    (.machines[] | if .up then
        "  \(g("✓"; "[ok]") | c("32")) \(.name | pad($nw) | c("1"))  \(.os | os | pad(7))  \(.load | s | if . == "busy" or . == "heavy" then pad(5) | c("33") else pad(5) end)  \("CPU \(.cpu // "?")%" | pad(8))  \(if .ram_total and .ram_free then "memory \(.ram_total - .ram_free | n1) of \(.ram_total | n1) GB" else "" end)\(if (.jobs // 0) > 0 then "\(dot)\(.jobs) job\(if .jobs > 1 then "s" else "" end) running" else "" end)\(if .ac == 0 then "\(dot)battery \(.battery)%" else "" end)\(if .local then "  (this one)" | c("2") else "" end)"
      else "  \(g("✗"; "[!!]") | c("31")) \(.name | pad($nw) | c("1"))  \("not reachable" | c("31"))", (.name as $n | "      \(.reason | s | ltrimstr($n + " ") | cut($w - 8) | c("2"))") end),
    "", ("Agents" | title),
    (if ($ss | length) == 0 then "    \("No agents are running" | c("2"))" else
      ($ss[] | (if .state == "working" then [g("●"; "[..]"), "36", "working"] elif .state == "waiting" then [g("!"; "[!]"), "1;33", "needs you"] else [g("○"; "[  ]"), "2", (.state | s)] end) as [$m, $k, $t]
        | "  \($m | c($k)) \($t | pad(9) | c($k))  \(.agent // "agent" | pad(8) | c("1"))  \("\(.project // "-")\(if (.branch // "") != "" then " (\(.branch))" else "" end)" | pad(30))  \("on \(.machine)\(dot)\($now - (.updated // $now) | age)" | c("2"))",
          (if .state == "waiting" and (.detail // "") != "" then "      \("Waiting for" | pad(11) | c("2")) \(.detail | cut($w - 20))" else empty end),
          (if (.prompt // "") != "" then "      \("Task" | pad(11) | c("2")) \(.prompt | cut($w - 20))" else empty end),
          (if .state == "working" and (.tool // "") != "" then "      \("Right now" | pad(11) | c("2")) \(if .tool == "Bash" then "running \(.detail | s)" elif (.tool | edits) then "editing \(.detail | s)" else "\(.tool) \(.detail | s)" end | cut($w - 20) | c("2"))" else empty end)) end),
    "", ("Jobs" | title),
    (if ($js | length) == 0 then "    \("No jobs in the last hour" | c("2"))" else
      ($js[:6][] | (if .state == "running" then [g("●"; "[..]"), "36", "running"] elif (.exit // 1) == 0 then [g("✓"; "[ok]"), "32", "passed"] elif .exit != null then [g("✗"; "[!!]"), "31", "failed"] else [g("○"; "[  ]"), "2", (.state | s)] end) as [$m, $k, $t]
        | "  \($m | c($k)) \($t | pad(9) | c($k))  \(.job | pad(20) | c("1"))  \("\(.origin) \(g("→"; "->")) \(.machine)")\(if .state == "running" and .step then "\(dot)step \(.step)\(if .steps then " of \(.steps)" else "" end)" else "" end)\(if (.exit // 0) != 0 then "\(dot)exit \(.exit)" else "" end)\("\(dot)\($now - (.started // .updated // $now) | age)" | c("2"))") end),
    (if ($cs | length) == 0 then empty else "", ("In use by another machine" | title), ($cs[] | "    \(.origin) \(g("→"; "->")) \(.machine)  \(.op | s)\("\(dot)\($now - .at | age)" | c("2"))") end),
    "", ("Recent activity" | title) ] as $head
| ([.events[] | select(.kind != "prompt" or ((.detail | s) | startswith("<task") | not))]
   | reduce .[] as $e ([]; if length > 0 and (.[-1].e | key) == ($e | key) then .[-1] = {e: $e, n: (.[-1].n + 1)} else . + [{e: $e, n: 1}] end)) as $ev
| $head[], (if ($ev | length) == 0 then "    \("Nothing in the last hour" | c("2"))" else
    ($ev[-([$h - ($head | length) - 2, 5] | max):][] | .n as $n | .e
      | "    \(.ts | strflocaltime("%H:%M") | c("2"))  \(.machine | pad($nw))  \(who | pad(8))  \(what($n) | cut($w - $nw - 24))") end)
