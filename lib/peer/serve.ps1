# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge serve --peer <name>: what a machine paired "messages only" may do here (PowerShell 7.4 or later; the
# same as lib/peer/serve.sh).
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
# and answers as the peer side does for that operation. What it never takes from the request: who is asking (that is
# <name>, fixed by the key), where the project is (found here, by its first commit), the message rule, a shell
# command, a path. A request that isn't one (an ordinary client sends a script) is answered with SERVE_ONLY=1 and
# exit 78: that client then knows what this link is for.
#
# activity answers with less than it does for a fully paired machine: this machine's line and the state of the agent
# sessions in that one project. No tool calls, no prompts, no jobs, no other project.
$ErrorActionPreference = 'Stop'
$Plugin = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$OnWindows = $IsWindows -or $env:OS -eq 'Windows_NT'
function Stop-Serve([string]$m, [int]$code = 2) { [Console]::Error.WriteLine("agent-bridge serve: $m"); exit $code }
function QSh([string]$s) { "'" + ($s -replace "'", "'\''") + "'" }
function QPs([string]$s) { "'" + ($s -replace "['‘’‚‛]", '$0$0') + "'" }

$peer = ''
for ($i = 0; $i -lt $args.Count; $i++) { if ([string]$args[$i] -ceq '--peer' -and $i + 1 -lt $args.Count) { $peer = [string]$args[$i + 1]; $i++ } }
# --safe (0.10): the safe tier says so; its jobs need a sandbox, which on Windows is a bridge user of its own, so for now
# a safe key here takes messages, as a messages-only one does, and says why for the rest
$tier = if ($args -ccontains '--safe') { 'safe' } else { 'messages' }
if ($peer -cnotmatch '\A[a-z0-9][a-z0-9-]{0,30}\z') { Stop-Serve 'sshd runs this, as the command of a key paired with --messages-only (serve --peer <name>)' }
$cfgFile = if ($env:AGENT_BRIDGE_CONFIG) { $env:AGENT_BRIDGE_CONFIG } else { Join-Path (Join-Path $(if ($env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } else { Join-Path $HOME '.config' }) 'agent-bridge') 'peers.json' }
$cfg = try { [IO.File]::ReadAllText($cfgFile) | ConvertFrom-Json -AsHashtable } catch { @{} }
if ($cfg -isnot [System.Collections.IDictionary]) { $cfg = @{} }
$self = if ($env:AGENT_BRIDGE_SELF) { $env:AGENT_BRIDGE_SELF } elseif ($cfg['self']) { [string]$cfg['self'] } else { (([Environment]::MachineName.ToLowerInvariant() -replace '[^a-z0-9-]', '-').TrimStart('-')) }
if ($self.Length -gt 24) { $self = $self.Substring(0, 24) }

$req = [Console]::In.ReadToEnd()
if ($req.Length -gt 67108864) { Stop-Serve 'the request is larger than 64 MB' }
$lines = $req -split "`n" | ForEach-Object { $_.TrimEnd("`r") }
if ($lines[0] -cne 'agent-bridge-serve/1') {
    [Console]::Out.Write("SERVE_ONLY=1`nTIER=$tier`nSELF=$self`n")
    [Console]::Error.WriteLine("agent-bridge: $self takes only messages from $peer (it is paired messages-only): messages, tasks, sessions and ping work; jobs, sync, run and the rest don't. Run 'agent-bridge <this peer> ping' once on ${peer}: it notes that.")
    exit 78
}
$q = @{ OP = ''; PROJECT = ''; ROOT = ''; SESSION = ''; INCOMING = ''; IDS = ''; REFUSED = ''; SINCE = '0'; WAIT = '0' }; $ended = $false
foreach ($l in ($lines | Select-Object -Skip 1)) {
    $k, $v = $l -split ' ', 2
    if ($k -ceq 'END') { $ended = $true; break }
    if ([string]$k -cin 'OP', 'PROJECT', 'ROOT', 'SESSION', 'INCOMING', 'IDS', 'REFUSED', 'SINCE', 'WAIT') { $q[[string]$k] = [string]$v }
}
if (-not $ended) { Stop-Serve 'the request is cut short (no END)' }
$op = $q.OP
if ($op -cnotin 'ping', 'exchange', 'confirm', 'activity') {
    if ($tier -ceq 'safe') { Stop-Serve "'$op' isn't offered by this Windows machine yet: its safe tier runs jobs as a bridge user of its own, which comes after agent-bridge's first real-machine tests (messages, tasks, sessions and ping work now)" 78 }
    Stop-Serve "'$op' isn't offered to a machine paired messages-only (ping, exchange, confirm, activity are)" 78
}
if ($q.PROJECT -cnotmatch '\A[A-Za-z0-9._-]{0,64}\z') { Stop-Serve "a project's name is letters, digits, . _ -" }
if ($q.ROOT -cnotmatch '\A([0-9a-f]{40,64})?\z') { Stop-Serve 'ROOT is a commit id' }
if ($q.SESSION -cnotmatch '\A[A-Za-z0-9._/-]{0,64}\z') { $q.SESSION = '' }
if ($q.SINCE -cnotmatch '\A[0-9]{1,12}\z') { $q.SINCE = '0' }
if ($q.WAIT -cnotmatch '\A[0-9]{1,2}\z') { $q.WAIT = '0' }
if ($q.IDS -cnotmatch '\A[A-Za-z0-9 -]*\z') { Stop-Serve 'IDS holds message ids' }
if ($q.REFUSED -cnotmatch '\A[A-Za-z0-9 -]*\z') { Stop-Serve 'REFUSED holds message ids' }
if ($q.INCOMING -cnotmatch '\A[A-Za-z0-9+/=]*\z') { Stop-Serve 'INCOMING is base64' }
$root = $q.ROOT

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("agent-bridge-serve-" + [guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Force $tmp)
# One operation of this machine's own peer side, with the variables given here and nothing from the request but data
function Invoke-PeerSide([string]$o, [System.Collections.IDictionary]$Vars) {
    $all = [ordered]@{ AB_ORIGIN = $peer; AB_PEER = $self; AB_SESSION = $q.SESSION; AB_PROJECT = $q.PROJECT; AB_NAME = ''; AB_SHELL = ''; AB_FORCE = '' }
    foreach ($k in $Vars.Keys) { $all[$k] = [string]$Vars[$k] }
    $sb = [Text.StringBuilder]::new()
    if ($OnWindows) {
        foreach ($k in $all.Keys) { [void]$sb.Append("`$$k = $(QPs ([string]$all[$k]))`n") }
        [void]$sb.Append("`n" + [IO.File]::ReadAllText("$Plugin/lib/activity/journal.ps1") + "`n" + [IO.File]::ReadAllText("$Plugin/lib/msg/check.ps1") + "`n" + [IO.File]::ReadAllText("$Plugin/lib/peer/windows.ps1") + "`nInvoke-AbOp $(QPs $o)`n")
        $f = Join-Path $tmp 'run.ps1'; [IO.File]::WriteAllText($f, $sb.ToString())
        $out = @($null | & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $f)
    }
    else {
        foreach ($k in $all.Keys) { [void]$sb.Append("$k=$(QSh ([string]$all[$k]))`n") }
        [void]$sb.Append("`n" + ([IO.File]::ReadAllText("$Plugin/lib/activity/journal.sh") -replace "`r", '') + "`n" + ([IO.File]::ReadAllText("$Plugin/lib/peer/posix.sh") -replace "`r", '') + "`nab_op $(QSh $o)`n")
        $f = Join-Path $tmp 'run.sh'; [IO.File]::WriteAllText($f, $sb.ToString())
        $out = @($null | & bash $f)
    }
    [pscustomobject]@{ Code = $LASTEXITCODE; Lines = @($out | ForEach-Object { ([string]$_).TrimEnd("`r") }) }
}
function Write-Lines($l) { foreach ($x in @($l)) { [Console]::Out.Write("$x`n") } }

$rc = 0
try {
    # This machine's clone of the project, the one that holds its first commit: one of "serve": {"repos": [...]} in this
    # machine's config, else the one found before, else (unless "serve": {"search": false}) one in the usual source folders
    $repo = ''
    if ($root) {
        function Test-Root([string]$p) { if (-not $p -or -not (Test-Path -LiteralPath (Join-Path $p '.git'))) { return $false }; git -C $p cat-file -e "$root^{commit}" 2>$null; $LASTEXITCODE -eq 0 }
        $sv = if ($cfg['serve'] -is [System.Collections.IDictionary]) { $cfg['serve'] } else { @{} }
        foreach ($c in @($sv['repos'])) {
            if ($c -isnot [string]) { continue }
            if ($c -ceq '~') { $c = $HOME } elseif ($c.StartsWith('~/')) { $c = Join-Path $HOME $c.Substring(2) }
            if (Test-Root $c) { $repo = $c; break }
        }
        if (-not $repo -and -not ($sv['search'] -is [bool] -and -not $sv['search'])) {
            $cache = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'agent-bridge' } elseif ($env:XDG_CACHE_HOME) { Join-Path $env:XDG_CACHE_HOME 'agent-bridge' } else { Join-Path (Join-Path $HOME '.cache') 'agent-bridge' }
            $memo = Join-Path (Join-Path $cache 'serve') $root
            if (Test-Path -LiteralPath $memo) { $repo = ([IO.File]::ReadAllLines($memo) | Select-Object -First 1) }
            if (-not (Test-Root $repo)) {
                $repo = ''
                $r = try { Invoke-PeerSide locate_repo @{ AB_REPO = ''; AB_ROOT_COMMIT = $root } } catch { $null }
                $found = if ($r) { @($r.Lines | Where-Object { $_.StartsWith('REPO ') } | ForEach-Object { $_.Substring(5).Trim() }) | Select-Object -First 1 } else { '' }
                if (Test-Root $found) { $repo = [string]$found; [void](New-Item -ItemType Directory -Force (Split-Path $memo)); [IO.File]::WriteAllText($memo, "$repo`n") }
            }
        }
    }
    switch ($op) {
        'ping' { $r = Invoke-PeerSide ping @{ AB_REPO = $repo }; Write-Lines (@($r.Lines) + "TIER=$tier"); $rc = $r.Code }   # (what this link is now: a client that noted another one notes this)
        'exchange' {
            if (-not $repo) { Write-Lines 'NOREPO'; break }   # (no clone of this project here: no mailbox, and none is made)
            $r = Invoke-PeerSide exchange @{ AB_REPO = $repo; AB_INCOMING = $q.INCOMING; AB_WAIT = $q.WAIT; AB_MSG_DEFS = ([IO.File]::ReadAllText("$Plugin/lib/msg/check.jq") -replace "`r", '') }
            Write-Lines $r.Lines; $rc = $r.Code
        }
        'confirm' { if ($repo) { $r = Invoke-PeerSide confirm @{ AB_REPO = $repo; AB_IDS = $q.IDS; AB_REFUSED = $q.REFUSED }; Write-Lines $r.Lines; $rc = $r.Code } }
        'activity' {
            $r = Invoke-PeerSide activity @{ AB_REPO = $repo; AB_SINCE = $q.SINCE }; $rc = $r.Code
            Write-Lines @($r.Lines | Where-Object { $_ -cmatch '\A(MACHINE|NOW) ' })
            if ($repo) {
                $leaf = Split-Path -Leaf $repo.TrimEnd('/', '\')
                foreach ($l in @($r.Lines | Where-Object { $_.StartsWith('SESSION ') })) {
                    $s = try { $l.Substring(8) | ConvertFrom-Json -AsHashtable } catch { $null }
                    if ($s -isnot [System.Collections.IDictionary] -or [string]$s['project'] -cne $leaf) { continue }
                    foreach ($k in 'prompt', 'detail', 'tool') { $s.Remove($k) }
                    Write-Lines ('SESSION ' + ($s | ConvertTo-Json -Compress -Depth 6))
                }
            }
        }
    }
}
finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
exit $rc
