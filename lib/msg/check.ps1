# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge: what a message must look like before anything reads it; the PowerShell twin of lib/msg/check.jq (the
# rule, its order and its reasons are the same: tests/fixtures/messages holds the two to it). Dot-sourced by the
# client, and sent ahead of lib/peer/windows.ps1 to Windows peers.
#
#   Get-AbMsgReason <text> [<id>] [<from machine>] [<to machine>]   'ok', or why not
# The text is read with System.Text.Json, never ConvertFrom-Json: that one turns a date-looking string into a DateTime
# and can't say what type a value had.
function Get-AbMsgReason([string]$Text, [string]$Id = '', [string]$From = '', [string]$To = '') {
    function G($o, [string]$n) { $v = [Text.Json.JsonElement]::new(); if ($null -ne $o -and $o.ValueKind -eq 'Object' -and $o.TryGetProperty($n, [ref]$v) -and $v.ValueKind -ne 'Null') { , $v } }
    function S($e) { if ($null -ne $e -and $e.ValueKind -eq 'String') { $e.GetString() } }
    function IsStr($e) { $null -ne $e -and $e.ValueKind -eq 'String' }
    function IsId($e) { $s = S $e; $null -ne $s -and $s -cmatch '\A[A-Za-z0-9-]{1,128}\z' }
    function Whole($e, [double]$lo, [double]$hi) { $d = 0.0; $null -ne $e -and $e.ValueKind -eq 'Number' -and $e.TryGetDouble([ref]$d) -and $d -eq [Math]::Floor($d) -and $d -ge $lo -and $d -le $hi }
    function Mach($e) { $s = S $e; if ($null -ne $s -and $s.Length) { ($s -split '/', 2)[0] } }
    function Claimed($e) { $m = Mach $e; if ($null -ne $m -and $m -cmatch '\A[A-Za-z0-9][A-Za-z0-9._-]{0,40}\z') { $m } else { 'something else' } }
    function Addr($e) { $s = S $e; $null -ne $s -and $s -cmatch '\A[A-Za-z0-9][A-Za-z0-9._-]{0,40}/(@[A-Za-z0-9._-]{1,40}|[A-Za-z0-9._/-]{1,200})\z' }
    function Word($e, [int]$n) { $s = S $e; $null -ne $s -and $s -cmatch "\A[^\x00-\x20\x7f]{1,$n}\z" }
    function Line($e, [int]$n) { $s = S $e; $null -ne $s -and $s -cmatch "\A[^\x00-\x1f\x7f]{0,$n}\z" }
    function KeysOk($e) {
        if ($e.ValueKind -eq 'Object') {
            $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal); $lower = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            foreach ($p in $e.EnumerateObject()) {
                if (-not $p.Name.Length) { return $false }
                [void]$names.Add($p.Name); [void]$lower.Add([regex]::Replace($p.Name, '[A-Z]', { param($m) $m.Value.ToLowerInvariant() }))
                if (-not (KeysOk $p.Value)) { return $false }
            }
            return ($names.Count -eq $lower.Count)
        }
        if ($e.ValueKind -eq 'Array') { foreach ($x in $e.EnumerateArray()) { if (-not (KeysOk $x)) { return $false } } }
        $true
    }
    $doc = $null
    try {
        $opts = [Text.Json.JsonDocumentOptions]::new(); $opts.MaxDepth = 256
        $doc = [Text.Json.JsonDocument]::Parse($Text, $opts); $r = $doc.RootElement
        if ($r.ValueKind -ne 'Object') { return 'not a JSON object' }
        $idE = G $r 'id'; $fromE = G $r 'from'; $toE = G $r 'to'; $kind = S (G $r 'kind'); $data = G $r 'data'
        if ($Id -ne '' -and (S $idE) -cne $Id) { return "its id is not $Id" }
        if (-not (IsId $idE)) { return 'its id is not an id' }
        if ($From -ne '' -and (Mach $fromE) -cne $From) { return "it says it is from $(Claimed $fromE), but $From delivered it" }
        if ($To -ne '' -and (Mach $toE) -cne $To) { return "it is for $(Claimed $toE), not $To" }
        if (-not (Addr $fromE)) { return 'from is not <machine>/<session>' }
        if (-not (Addr $toE)) { return 'to is not <machine>/<session>' }
        if ($null -eq $kind -or $kind -cnotmatch '\A[a-z]{1,16}\z') { return 'kind is not a word' }
        if (-not (IsStr (G $r 'subject'))) { return 'subject is not text' }
        if (-not (IsStr (G $r 'body'))) { return 'body is not text' }
        if (-not (Whole (G $r 'created_epoch') 0 9999999999)) { return 'created_epoch is not a whole number of seconds' }
        $e = G $r 'created_at'; if ($null -ne $e -and -not (Line $e 64)) { return 'created_at is not a short line' }
        $e = G $r 'from_host'; if ($null -ne $e -and -not (IsStr $e)) { return 'from_host is not text' }
        $e = G $r 'reply_to'; if ($null -ne $e -and -not (IsId $e)) { return 'reply_to is not an id' }
        $e = G $r 'task'; if ($null -ne $e -and -not (IsId $e)) { return 'task is not an id' }
        $e = G $r 'thread'; if ($null -ne $e -and -not (Word $e 128)) { return 'thread is not one word' }
        $e = G $r 'seq'; if ($null -ne $e -and -not (Whole $e 0 9999999999)) { return 'seq is not a whole number' }
        $e = G $r 'priority'; if ($null -ne $e -and -not ((IsStr $e) -and $e.GetString() -cin 'low', 'normal', 'high', 'urgent')) { return 'priority is not low, normal, high or urgent' }
        $e = G $r 'due_at'; if ($null -ne $e -and -not (Line $e 64)) { return 'due_at is not a short line' }
        $e = G $r 'expires_epoch'; if ($null -ne $e -and -not (Whole $e 0 9999999999)) { return 'expires_epoch is not a whole number of seconds' }
        if ($null -ne $data -and $data.ValueKind -ne 'Object') { return 'data is not an object' }
        $e = G $r 'refs'; if ($null -ne $e -and $e.ValueKind -ne 'Object') { return 'refs is not an object' }
        $e = G $r 'attachments'
        if ($null -ne $e) {
            if ($e.ValueKind -ne 'Array') { return 'attachments is not a list of files' }
            foreach ($a in $e.EnumerateArray()) {
                $num = G $a 'size'
                if ($a.ValueKind -ne 'Object' -or -not (IsStr (G $a 'name')) -or -not (IsStr (G $a 'b64')) -or -not (IsStr (G $a 'sha256')) -or $null -eq $num -or $num.ValueKind -ne 'Number') { return 'attachments is not a list of files' }
            }
        }
        $e = G $r 'sender'
        if ($null -ne $e) {
            if ($e.ValueKind -ne 'Object') { return 'sender is not {agent, mode}' }
            $x = G $e 'agent'; if ($null -ne $x -and -not (Word $x 20)) { return 'sender is not {agent, mode}' }
            $x = G $e 'mode'; if ($null -ne $x -and -not (Word $x 32)) { return 'sender is not {agent, mode}' }
        }
        $e = G $r 'route'   # (D3: the machines a relayed message came through, in order)
        if ($null -ne $e) {
            if ($e.ValueKind -ne 'Array' -or $e.GetArrayLength() -lt 1 -or $e.GetArrayLength() -gt 2) { return 'route is not a list of one or two machines' }
            foreach ($h in $e.EnumerateArray()) { if ((S $h) -cnotmatch '\A[a-z0-9][a-z0-9-]{0,30}\z') { return 'route is not a list of one or two machines' } }
        }
        if ($kind -ceq 'task') {
            $ev = S (G $data 'event')
            if (-not (IsId (G $r 'task')) -or $null -eq $data -or $null -eq $ev -or $ev -cnotmatch '\A[a-z_]{1,32}\z') { return 'a task event needs task and data.event' }
            $e = G $data 'pct'; $d = 0.0
            if ($null -ne $e -and -not ($e.ValueKind -eq 'Number' -and $e.TryGetDouble([ref]$d) -and $d -ge 0 -and $d -le 100)) { return 'data.pct is not 0 to 100' }
            $e = G $data 'exit'; if ($null -ne $e -and -not (Whole $e -2147483648 4294967295)) { return 'data.exit is not a whole number' }
            $e = G $data 'assignee'; if ($null -ne $e -and -not (Addr $e)) { return 'data.assignee is not <machine>/<session>' }
            $e = G $data 'title'; if ($null -ne $e -and -not (IsStr $e)) { return 'data.title is not text' }
            $e = G $data 'parent'; if ($null -ne $e -and -not (IsId $e)) { return 'data.parent is not an id' }
            $e = G $data 'after'
            if ($null -ne $e) {
                if ($e.ValueKind -ne 'Array') { return 'data.after is not a list of ids' }
                foreach ($a in $e.EnumerateArray()) { if (-not (IsId $a)) { return 'data.after is not a list of ids' } }
            }
            $e = G $data 'pool'; if ($null -ne $e -and $e.ValueKind -ne 'True' -and $e.ValueKind -ne 'False') { return 'data.pool is not true or false' }
            $e = G $data 'pool_peers'
            if ($null -ne $e) {
                if ($e.ValueKind -ne 'Array' -or $e.GetArrayLength() -gt 50) { return 'data.pool_peers is not a list of machine names' }
                foreach ($a in $e.EnumerateArray()) { $s = S $a; if ($null -eq $s -or $s -cnotmatch '\A[a-z0-9][a-z0-9-]{0,23}\z') { return 'data.pool_peers is not a list of machine names' } }
            }
            $e = G $data 'lease_s'; if ($null -ne $e -and -not (Whole $e 60 86400)) { return 'data.lease_s is not 60 to 86400 seconds' }
            $e = G $data 'job'; if ($null -ne $e -and -not (Word $e 64)) { return 'data.job is not one word' }
            $e = G $data 'branch'; if ($null -ne $e -and -not (Word $e 200)) { return 'data.branch is not one word' }
        }
        if ($kind -ceq 'ack' -and -not (IsId (G $r 'reply_to'))) { return 'an ack needs reply_to' }
        $e = G $r 'artifacts'
        if ($null -ne $e) {
            $bad = 'artifacts is not a list of {name, size, sha256, commit}'
            if ($e.ValueKind -ne 'Array' -or $e.GetArrayLength() -gt 20) { return $bad }
            foreach ($a in $e.EnumerateArray()) {
                if ($a.ValueKind -ne 'Object') { return $bad }
                $x = S (G $a 'name'); if ($null -eq $x -or $x -cnotmatch '\A[A-Za-z0-9._][A-Za-z0-9._-]{0,199}\z' -or $x -cmatch '\A\.+\z') { return $bad }
                if (-not (Whole (G $a 'size') 0 2147483648)) { return $bad }
                $x = S (G $a 'sha256'); if ($null -eq $x -or $x -cnotmatch '\A[0-9a-f]{64}\z') { return $bad }
                $x = S (G $a 'commit'); if ($null -eq $x -or $x -cnotmatch '\A([0-9a-f]{40}|[0-9a-f]{64})\z') { return $bad }
            }
        }
        if ($kind -ceq 'log') { $x = S (G $data 'type'); if ($null -eq $data -or $null -eq $x -or $x -cnotin 'decision', 'finding', 'warning', 'note') { return 'a log entry needs data.type: decision, finding, warning or note' } }
        if ($kind -ceq 'subscribe') { $x = S (G $data 'session'); if ($null -eq $data -or $null -eq $x -or $x -cnotmatch '\A[A-Za-z0-9._/-]{1,200}\z') { return 'a subscribe needs data.session' } }
        if (-not (KeysOk $r)) { return 'a key is empty, or two keys differ only by case' }
        'ok'
    } catch { 'not JSON' } finally { if ($doc) { $doc.Dispose() } }
}
