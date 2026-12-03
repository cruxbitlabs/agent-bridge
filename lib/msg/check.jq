# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge: what a message must look like before anything reads it. One rule for every place a message is taken
# in: a client that pulls, a peer side that is pushed to, a done notice pushed back, and a client reading its own
# inbox or a task's log (the only check a sender can't skip). lib/msg/check.ps1 is the same rule in PowerShell: the
# two give the same answer for the same file, and tests/fixtures/messages holds them to it.
#
#   msg_reason($id; $from; $to)   "ok", or why not. $id (the id it was sent under), $from (the machine that delivered
#                                 it) and $to (this machine) are compared when they aren't empty.
# A reason never quotes the message's own text: it goes into rejected.log and onto a terminal. Kinds and task events
# are checked by shape, not against a list, so a newer sender's new kind is still a message here.
# \A and \z: the whole string ($ also matches before a last newline).
def opt(f): . == null or f;
def isid: type == "string" and test("\\A[A-Za-z0-9-]{1,128}\\z");
def whole($lo; $hi): type == "number" and . == floor and . >= $lo and . <= $hi;
def mach: if type == "string" and length > 0 then split("/")[0] else null end;
def claimed: mach | if type == "string" and test("\\A[A-Za-z0-9][A-Za-z0-9._-]{0,40}\\z") then . else "something else" end;
def addr: type == "string" and test("\\A[A-Za-z0-9][A-Za-z0-9._-]{0,40}/(@[A-Za-z0-9._-]{1,40}|[A-Za-z0-9._/-]{1,200})\\z");
def word($n): type == "string" and test("\\A[^\\x00-\\x20\\x7f]{1,\($n)}\\z");
def line($n): type == "string" and test("\\A[^\\x00-\\x1f\\x7f]{0,\($n)}\\z");
def keys_ok: [.. | objects | keys_unsorted | (all(.[]; length > 0) and ((map(ascii_downcase) | unique | length) == length))] | all;
def msg_reason($id; $from; $to):
  if type != "object" then "not a JSON object"
  elif $id != "" and .id != $id then "its id is not \($id)"
  elif (.id | isid | not) then "its id is not an id"
  elif $from != "" and (.from | mach) != $from then "it says it is from \(.from | claimed), but \($from) delivered it"
  elif $to != "" and (.to | mach) != $to then "it is for \(.to | claimed), not \($to)"
  elif (.from | addr | not) then "from is not <machine>/<session>"
  elif (.to | addr | not) then "to is not <machine>/<session>"
  elif (.kind | (type == "string" and test("\\A[a-z]{1,16}\\z")) | not) then "kind is not a word"
  elif (.subject | type) != "string" then "subject is not text"
  elif (.body | type) != "string" then "body is not text"
  elif (.created_epoch | whole(0; 9999999999) | not) then "created_epoch is not a whole number of seconds"
  elif (.created_at | opt(line(64)) | not) then "created_at is not a short line"
  elif (.from_host | opt(type == "string") | not) then "from_host is not text"
  elif (.reply_to | opt(isid) | not) then "reply_to is not an id"
  elif (.task | opt(isid) | not) then "task is not an id"
  elif (.thread | opt(word(128)) | not) then "thread is not one word"
  elif (.seq | opt(whole(0; 9999999999)) | not) then "seq is not a whole number"
  elif (.priority | opt(type == "string" and IN("low", "normal", "high", "urgent")) | not) then "priority is not low, normal, high or urgent"
  elif (.due_at | opt(line(64)) | not) then "due_at is not a short line"
  elif (.expires_epoch | opt(whole(0; 9999999999)) | not) then "expires_epoch is not a whole number of seconds"
  elif (.data | opt(type == "object") | not) then "data is not an object"
  elif (.refs | opt(type == "object") | not) then "refs is not an object"
  elif (.attachments | opt(type == "array" and all(.[]; type == "object" and (.name | type) == "string" and (.b64 | type) == "string" and (.sha256 | type) == "string" and (.size | type) == "number")) | not) then "attachments is not a list of files"
  elif (.sender | opt(type == "object" and (.agent | opt(word(20))) and (.mode | opt(word(32)))) | not) then "sender is not {agent, mode}"
  elif (.route | opt(type == "array" and length >= 1 and length <= 2 and all(.[]; type == "string" and test("\\A[a-z0-9][a-z0-9-]{0,30}\\z"))) | not) then "route is not a list of one or two machines"
  elif .kind == "task" and ((.task | isid | not) or (.data | type) != "object" or (.data.event | (type == "string" and test("\\A[a-z_]{1,32}\\z")) | not)) then "a task event needs task and data.event"
  elif .kind == "task" and (.data.pct | opt(type == "number" and . >= 0 and . <= 100) | not) then "data.pct is not 0 to 100"
  elif .kind == "task" and (.data.exit | opt(whole(-2147483648; 4294967295)) | not) then "data.exit is not a whole number"
  elif .kind == "task" and (.data.assignee | opt(addr) | not) then "data.assignee is not <machine>/<session>"
  elif .kind == "task" and (.data.title | opt(type == "string") | not) then "data.title is not text"
  elif .kind == "task" and (.data.parent | opt(isid) | not) then "data.parent is not an id"
  elif .kind == "task" and (.data.after | opt(type == "array" and all(.[]; isid)) | not) then "data.after is not a list of ids"
  elif .kind == "task" and (.data.pool | opt(type == "boolean") | not) then "data.pool is not true or false"
  elif .kind == "task" and (.data.pool_peers | opt(type == "array" and length <= 50 and all(.[]; type == "string" and test("\\A[a-z0-9][a-z0-9-]{0,23}\\z"))) | not) then "data.pool_peers is not a list of machine names"
  elif .kind == "task" and (.data.lease_s | opt(whole(60; 86400)) | not) then "data.lease_s is not 60 to 86400 seconds"
  elif .kind == "task" and (.data.job | opt(word(64)) | not) then "data.job is not one word"
  elif .kind == "task" and (.data.branch | opt(word(200)) | not) then "data.branch is not one word"
  elif .kind == "ack" and (.reply_to | isid | not) then "an ack needs reply_to"
  elif (.artifacts | opt(type == "array" and length <= 20 and all(.[]; type == "object"
        and (.name | type == "string" and test("\\A[A-Za-z0-9._][A-Za-z0-9._-]{0,199}\\z") and (test("\\A\\.+\\z") | not))
        and (.size | whole(0; 2147483648)) and (.sha256 | type == "string" and test("\\A[0-9a-f]{64}\\z"))
        and (.commit | type == "string" and test("\\A([0-9a-f]{40}|[0-9a-f]{64})\\z")))) | not) then "artifacts is not a list of {name, size, sha256, commit}"
  elif .kind == "log" and ((.data | type) != "object" or (.data.type | IN("decision", "finding", "warning", "note") | not)) then "a log entry needs data.type: decision, finding, warning or note"
  elif .kind == "subscribe" and ((.data | type) != "object" or (.data.session | (type == "string" and test("\\A[A-Za-z0-9._/-]{1,200}\\z")) | not)) then "a subscribe needs data.session"
  elif (keys_ok | not) then "a key is empty, or two keys differ only by case"
  else "ok" end;
