# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge: how it looks in a console: the twin of ui.sh's ui_* helpers (read them). Dot-sourced. Look only: off a console (pair --bg, its
# log, a pipe, an agent) every line is the plain one it always was. NO_COLOR turns the colors off; a console that isn't
# UTF-8 gets ASCII marks and frame.
$script:UiErrOut = $false   # (Write-UiErr's lines go to stderr)
function Out-Line([string]$m) { if ($script:UiErrOut) { [Console]::Error.WriteLine($m) } else { [Console]::Out.WriteLine($m); [Console]::Out.Flush() } }
$script:UI = -not [Console]::IsOutputRedirected -and -not $env:PAIR_BG -and $env:TERM -ne 'dumb'
$script:UC = $script:UI -and -not $env:NO_COLOR
$script:UU = $script:UI -and [Console]::OutputEncoding.CodePage -eq 65001
$script:UiOpen = $false; $script:UiTick = ''; $script:UiT0 = [DateTime]::UtcNow; $script:UiF = 0
$script:Esc = [char]27
function Get-UiC([string]$Sgr, [string]$T) { if ($script:UC) { "$($script:Esc)[${Sgr}m$T$($script:Esc)[0m" } else { $T } }
function Get-UiG([string]$S) {   # a step's mark
    $m = switch ($S) { 'done' { [char]0x2713, '[ok]', '32' } 'now' { [char]0x25CF, '[..]', '36' } 'todo' { [char]0x25CB, '[  ]', '2' } 'fail' { [char]0x2717, '[!!]', '31' } default { '!', '[!]', '33' } }
    Get-UiC $m[2] $(if ($script:UU) { [string]$m[0] } else { $m[1] })
}
function Close-UiStep { if ($script:UiOpen) { [Console]::Out.WriteLine(); $script:UiOpen = $false; $script:UiTick = '' } }
function Write-UiStep([int]$N, [string]$State, [string]$Text, [string]$Plain = '') {
    if (-not $script:UI) { if ($Plain) { Out-Line $Plain }; return }
    Clear-UiStep   # (the step that was going on: its line, now done)
    $t = if ($State -eq 'now') { Get-UiC 1 $Text } else { $Text }
    [Console]::Out.Write("  $(Get-UiG $State) $(Get-UiC 2 "$N/4")  $t")
    if ($State -eq 'now') { $script:UiOpen = $true; $script:UiT0 = [DateTime]::UtcNow; $script:UiTick = "$(Get-UiC 2 "$N/4")  $t" } else { [Console]::Out.WriteLine() }
    [Console]::Out.Flush()
}
function Write-UiLine([string]$Kind, [string]$Text) {   # a result or a detail (off a console: the text as it always was)
    if (-not $script:UI) { Out-Line $Text; return }
    Close-UiStep
    if ($Kind -notin 'ok', 'warn', 'err') { Write-UiWrap 9 $Text; return }
    Out-Line $(switch ($Kind) { 'ok' { "  $(Get-UiG done) $(Get-UiC 32 $Text)" } 'warn' { "  $(Get-UiG warn) $(Get-UiC 33 $Text)" } 'err' { "  $(Get-UiG fail) $(Get-UiC 31 $Text)" } })
}
function Write-UiBox([string[]]$Lines) {   # a frame around them (a line with CODE in it in bold), on a console only
    Close-UiStep
    $w = (@($Lines | ForEach-Object { $_.Length }) | Measure-Object -Maximum).Maximum + 4
    $c = if ($script:UU) { [char]0x256D, [char]0x256E, [char]0x2570, [char]0x256F, [char]0x2500, [char]0x2502 } else { '+', '+', '+', '+', '-', '|' }
    $h = ([string]$c[4]) * $w
    Out-Line ''; Out-Line "  $(Get-UiC 2 "$($c[0])$h$($c[1])")"
    foreach ($l in $Lines) { $s = if ($l.Contains('CODE')) { Get-UiC '1;36' $l } else { $l }; Out-Line "  $(Get-UiC 2 ([string]$c[5]))  $s$(' ' * ($w - 4 - $l.Length))  $(Get-UiC 2 ([string]$c[5]))" }
    Out-Line "  $(Get-UiC 2 "$($c[2])$h$($c[3])")"; Out-Line ''
}
function Get-UiArrow { if ($script:UU) { [string][char]0x21C4 } else { '<->' } }
function Get-UiDot { if ($script:UU) { " $([char]0x00B7) " } else { ', ' } }
function Get-UiInd { if ($script:UI) { '  ' } else { '' } }   # (a prompt's indent, on a console)
function Clear-UiStep { if ($script:UiOpen) { [Console]::Out.Write("`r$($script:Esc)[K"); $script:UiOpen = $false; $script:UiTick = '' } }   # an open line, taken back
function Write-UiWait([string]$Text) {   # a line that stays open while something is waited for; Update-UiWait keeps it moving
    if (-not $script:UI) { return }
    Close-UiStep; $script:UiTick = Get-UiC 1 $Text; $script:UiT0 = [DateTime]::UtcNow; $script:UiOpen = $true; Update-UiWait
}
function Update-UiWait($Until = $null) {   # the next frame, and the time gone or left
    if (-not $script:UI -or -not $script:UiOpen -or -not $script:UiTick) { return }
    $f = if ($script:UU) { [string][char](0x25D0, 0x25D3, 0x25D1, 0x25D2)[$script:UiF % 4] } else { ('[|]', '[/]', '[-]', '[\]')[$script:UiF % 4] }
    $script:UiF++
    $n = [int][Math]::Floor([Math]::Max(0, $(if ($Until) { ($Until - [DateTime]::UtcNow).TotalSeconds } else { ([DateTime]::UtcNow - $script:UiT0).TotalSeconds })))
    $t = '{0}:{1:00}{2}' -f [int][Math]::Floor($n / 60), ($n % 60), $(if ($Until) { ' left' } else { '' })
    [Console]::Out.Write("`r$($script:Esc)[K  $(Get-UiC 36 $f) $($script:UiTick)  $(Get-UiC 2 $t)"); [Console]::Out.Flush()
}
function Get-UiCols { $c = try { [Console]::WindowWidth } catch { 0 }; if ($c -le 0) { 80 } else { $c } }
function Write-UiWrap([int]$Indent, [string]$Text, [string]$Sgr = '2') {
    $w = [Math]::Max(20, [Math]::Min(96, (Get-UiCols) - $Indent - 2)); $l = ''
    foreach ($word in ($Text -split ' ')) {
        if ($l -and $l.Length + 1 + $word.Length -gt $w) { Out-Line "$(' ' * $Indent)$(Get-UiC $Sgr $l)"; $l = $word } else { $l = if ($l) { "$l $word" } else { $word } }
    }
    if ($l) { Out-Line "$(' ' * $Indent)$(Get-UiC $Sgr $l)" }
}
function Get-UiOs([string]$O) { switch ($O) { 'macos' { 'macOS' } 'linux' { 'Linux' } 'windows' { 'Windows' } default { '?' } } }
function Write-UiHead([string]$T, [string]$D = '') { Out-Line ''; Out-Line "  $(Get-UiC '1;94' (Get-UiArrow)) $(Get-UiC 1 $T)  $(Get-UiC 2 $D)"; Out-Line '' }
function Write-UiTitle([string]$T) { Out-Line "  $(Get-UiC 1 $T)" }
function Write-UiCmd([string]$C, [string]$T, [int]$W = 26) { Out-Line "    $(Get-UiC 36 $C.PadRight($W))  $T" }
function Write-UiQ([string]$T) { Out-Line "  $(Get-UiC '1;36' '?') $(Get-UiC 1 $T)" }
function Write-UiOpt([string]$K, [string]$T) { Out-Line "      $(Get-UiC '1;36' $K)  $T" }
function Read-UiCode([string]$Peer) {   # does the other screen show this code?
    Write-UiQ "Does $Peer show the same code?"
    Write-UiOpt y 'yes, the codes match'; Write-UiOpt n "no, or I'm not sure (nothing is changed)"; Out-Line ''
    Read-Host '    Type y or n'
}
function Read-UiNet([string]$Peer, [string]$From, [string]$Net) {   # 'w' (its whole network) for a yes
    Out-Line ''; Write-UiQ "If ${Peer}'s address changes later, should it still be able to connect?"
    Write-UiOpt y "yes, from any address on its network ($Net)"; Write-UiOpt n "no, only from its address now ($From): the safer choice"; Out-Line ''
    if ((Read-Host '    Type y or n').Trim() -in 'y', 'yes') { 'w' } else { '' }
}
function Write-UiCheck([string]$Kind, [string]$Text) {   # a line of a checklist; "<what>: <detail>" is split there
    $i = $Text.IndexOf(': '); $a = if ($i -ge 0) { $Text.Substring(0, $i) } else { $Text }; $b = if ($i -ge 0) { $Text.Substring($i + 2) } else { '' }
    if ($a -and $a -cnotmatch "^(jq$|sshd|agent-bridge|')" -and -not ($script:UiPeer -and $a.StartsWith($script:UiPeer))) { $a = $a.Substring(0, 1).ToUpperInvariant() + $a.Substring(1) }
    switch ($Kind) {
        'ok' { if ($a.Length + $b.Length + 7 -le (Get-UiCols)) { Out-Line "  $(Get-UiG done) $a  $(Get-UiC 2 $b)" } else { Out-Line "  $(Get-UiG done) $a"; if ($b) { Write-UiWrap 4 $b } } }
        'warn' { Out-Line "  $(Get-UiG warn) $(Get-UiC 33 $a)"; if ($b) { Write-UiWrap 4 $b } }
        default { Out-Line "  $(Get-UiG fail) $(Get-UiC '1;31' $a)"; if ($b) { Write-UiWrap 4 $b '0' } }
    }
}
function Write-UiStopped([string]$Why) {   # pairing ended without pairing; what that means, and what to do
    $t = 'Pairing stopped'; $d = "$Why."; $c = '31'; $m = 'fail'
    if ($Why -ceq 'not confirmed. Nothing was written') {
        $t = 'Not paired'; $c = '33'; $m = 'warn'
        $d = "You didn't confirm the code, so nothing was changed here. If the two codes were different, run agent-bridge pair again on both machines and compare them once more."
    } elseif ($Why -cmatch '^(\S+ (?:answered no|stopped the pairing))\. (.*)$') {
        $t = "Not paired: $($Matches[1])"; $c = '33'; $m = 'warn'; $d = "$($Matches[2])."
        if ($d -ceq 'Nothing was written.') { $d = 'Nothing was changed here. If the two codes were different, run agent-bridge pair again on both machines and compare them once more.' }
    } elseif ($Why -ceq 'cancelled') { $t = 'Pairing cancelled'; $c = '33'; $m = 'warn'; $d = 'To start over, run agent-bridge pair on both machines.' }
    elseif ($Why.StartsWith('no other machine started pairing within')) {
        $t = 'No other machine found'
        $d = "N$($Why.Substring(1)). Run agent-bridge pair on the other machine too, on the same network, then try again. agent-bridge pair --check finds what may be in the way."
    }
    Close-UiStep; Out-Line ''; Out-Line "  $(Get-UiG $m) $(Get-UiC "1;$c" $t)"; Write-UiWrap 4 $d '0'; Out-Line ''
}
function Write-UiPaired([string]$Peer) {
    Out-Line ''; Out-Line "  $(Get-UiG done) $(Get-UiC '1;32' "Paired with $Peer, and the link works")"
    Out-Line ''; Write-UiTitle 'What next'
    $w = $Peer.Length + 20; Write-UiCmd 'agent-bridge peers' 'see your machines' $w; Write-UiCmd "agent-bridge $Peer doctor" "inside a project: check it's ready for jobs" $w; Out-Line ''
}
function Write-UiHelp([string]$File) {   # the short help: help.txt (both clients print that one file)
    Write-UiHead 'agent-bridge' 'agent-bridge [<peer>] <command>'
    foreach ($l in [IO.File]::ReadAllLines($File)) {
        if ($l.StartsWith('# ')) { if ($l -cne '# Connect machines') { Out-Line '' }; Write-UiTitle $l.Substring(2) } else { $a, $b = $l -split '\|', 2; Write-UiCmd $a $b 23 }
    }
    Out-Line ''; Write-UiWrap 2 'With more than one machine, name it first: agent-bridge buildbox doctor'
    Out-Line "  $(Get-UiC 2 'Every command and option:') $(Get-UiC 36 'agent-bridge help --all')"; Out-Line ''
}
function Write-UiPeer([string]$Line) {   # one machine, from its ping line
    $n = ($Line -split ' ')[0]; $name = Get-UiC 1 $n.PadRight(20)
    if ($Line -cmatch '^\S+ up ') {
        $v = @{}; foreach ($x in ($Line -split ' ')) { $k, $w = $x -split '=', 2; if ($w) { $v[$k] = $w } }
        $s = Get-UiDot; $d = Get-UiOs $v['os']
        if ($v['load1']) { $d += "${s}load $($v['load1'])$(if ($v['cores']) { " of $($v['cores']) cores" })" }
        if ($v['uptime_h'] -match '^[0-9]{1,9}$') { $h = [int]$v['uptime_h']; $d += if ($h -ge 48) { "${s}on for $([Math]::Floor($h / 24)) days" } else { "${s}on for ${h}h" } }
        Out-Line "  $(Get-UiG done) $name  $d"
    } else {
        $d = $Line -creplace '^\S+ down ?', ''; if ($d.StartsWith("$n ")) { $d = $d.Substring($n.Length + 1) }
        Out-Line "  $(Get-UiG fail) $name  $(Get-UiC 31 'not reachable')"; if ($d) { Write-UiWrap 4 $d }
    }
}

# --- Commands whose plain output is restyled line by line as it comes (read ui.sh: the client runs itself with its
# output piped, so what scripts and agents read never changes)
$script:UiPeer = ''; $script:UiRes = $false; $script:UiAny = $false
function Get-UiNow { Get-UiC 36 $(if ($script:UU) { [string][char]0x25CF } else { '[..]' }) }
function Write-UiBusy([string]$T) { [Console]::Out.Write("  $(Get-UiC 36 $(if ($script:UU) { [string][char]0x25D0 } else { '[..]' })) $(Get-UiC 2 $T)"); [Console]::Out.Flush(); $script:UiOpen = $true; $script:UiTick = '' }
function Write-UiDoctor([string]$L) {   # one of doctor's lines
    Clear-UiStep
    if ($L -cmatch '^(ok    |warn  |FAIL  )(.*)$') { Write-UiCheck $(switch ($Matches[1].Trim()) { 'ok' { 'ok' } 'warn' { 'warn' } default { 'need' } }) $Matches[2] }
    elseif ($L -ceq 'All checks passed.') { Out-Line ''; Out-Line "  $(Get-UiC '1;32' 'Everything works')"; Out-Line ''; return }
    elseif ($L -cmatch '^(\d+) problem\(s\) found\.$') { $n = $Matches[1]; Out-Line ''; Out-Line "  $(Get-UiC '1;31' "$n thing$(if ($n -ne '1') { 's' }) to fix (marked $(if ($script:UU) { [char]0x2717 } else { '[!!]' }) above)")"; Out-Line ''; return }
    elseif ($L) { Write-UiWrap 4 $L }
    Write-UiBusy 'Checking...'
}
function Write-UiStepLine([string]$T) {   # "step <name>: exit <code><summary>" or "step <name>: skipped (...)"
    $t2 = $T -creplace '^step ', ''; $i = $t2.IndexOf(': '); $n = if ($i -ge 0) { $t2.Substring(0, $i) } else { $t2 }; $r = if ($i -ge 0) { $t2.Substring($i + 2) } else { '' }
    if ($r -cmatch '^exit 0(?!\d)(.*)$') { Out-Line "  $(Get-UiG done) $(Get-UiC 1 $n)  $(Get-UiC 32 'passed')$(Get-UiC 2 $Matches[1])" }
    elseif ($r.StartsWith('exit ')) { Out-Line "  $(Get-UiG fail) $(Get-UiC 1 $n)  $(Get-UiC 31 "failed, $r")" }
    else { Out-Line "  $(Get-UiG todo) $n  $(Get-UiC 2 $r)" }
}
function Write-UiJob([string]$Cmd, [string]$L) {   # a line of the job's log, or of its result
    Clear-UiStep; $bar = Get-UiC 2 $(if ($script:UU) { [string][char]0x2502 } else { '|' })
    switch -Regex -CaseSensitive ($L) {
        '^\[\S+ job \S+\] (step .*)$' { if ($Cmd -ne 'wait') { Write-UiStepLine $Matches[1] }; return }
        '^\[\S+ job \S+\] (exit|agent-bridge) ' { return }
        '^\[\S+ job \S+\] started in the background' { Out-Line "  $(Get-UiNow) It runs in the background now"; return }
        '^\[\S+ job \S+\] (.*?) started .* in ' { Out-Line "  $(Get-UiNow) $($Matches[1])"; return }
        '^\[\S+ job \S+\] (.*)$' { Write-UiWrap 4 $Matches[1]; return }
        '^\[wait\] result:' { $script:UiRes = $true; Out-Line ''; return }
        '^\[wait\] job=' { return }
    }
    if ($script:UiRes) {
        if ($L.StartsWith('  metrics ')) { return }
        if ($L.StartsWith('  step ')) { Write-UiStepLine $L.Substring(2); return }
        if ($L.StartsWith('  expected output missing: ')) { Write-UiCheck need "missing: $($L.Substring(27))"; return }
    }
    Out-Line "  $bar $L"
}
function Write-UiJobEnd([string]$Peer, [string]$Job, [int]$Code, [bool]$Bg) {
    $p = "agent-bridge $Peer"; $w = $Peer.Length + $Job.Length + 28; Out-Line ''
    if ($Bg -and $Code -eq 0) { Write-UiTitle 'What next'; Write-UiCmd "$p logs $Job --follow" 'watch its output' $w; Write-UiCmd "$p wait $Job" 'wait for the result' $w; Write-UiCmd "$p stop $Job" 'stop it' $w; Out-Line ''; return }
    switch ($Code) {
        0 { Out-Line "  $(Get-UiG done) $(Get-UiC '1;32' "$Job passed on $Peer")"; Out-Line ''; Write-UiCmd "$p fetch $Job" 'bring back commits it made' $w; Write-UiCmd "$p done $Job" "clean it up on $Peer" $w }
        2 { return }   # (a refusal: its own message is above)
        124 { Out-Line "  $(Get-UiG warn) $(Get-UiC '1;33' "$Job is still running on $Peer")"; Out-Line ''; Write-UiCmd "$p wait $Job" 'wait again' $w }
        143 { Out-Line "  $(Get-UiG warn) $(Get-UiC '1;33' "$Job was stopped")" }
        255 { Out-Line "  $(Get-UiG fail) $(Get-UiC '1;31' "The connection to $Peer was lost")"; Write-UiWrap 4 'The job may still be running there.' '0'; Out-Line ''; Write-UiCmd "$p wait $Job" 'pick it up again' $w }
        default { Out-Line "  $(Get-UiG fail) $(Get-UiC '1;31' "$Job failed on $Peer (exit $Code)")"; Out-Line ''; Write-UiCmd "$p logs $Job" 'read the whole log' $w; Write-UiCmd "$p ls" 'see all jobs there' $w }
    }
    Out-Line ''
}
function Write-UiJobLine([string]$Peer, [string]$L) {   # one of ls's "job=... state=..." lines
    if ($L -cnotmatch '^job=(\S+) state=(.*?)(?: (?:branch|worktree|steps|build_gb)=|$)') { if ($L -and -not $L.StartsWith('No jobs from ')) { Write-UiWrap 2 $L }; return }
    $n = $Matches[1]; $st = $Matches[2]; $script:UiAny = $true
    $t = if ($st -ceq 'running') { "$(Get-UiNow) $(Get-UiC 36 'running')" } elseif ($st -ceq 'queued') { "$(Get-UiG todo) waiting for a free slot" }
        elseif ($st -cmatch '(?<!\d)0$') { "$(Get-UiG done) $(Get-UiC 32 'passed')" } elseif ($st -cmatch '(\d+)$') { "$(Get-UiG fail) $(Get-UiC 31 "failed (exit $($Matches[1]))")" }
        else { "$(Get-UiG todo) $(Get-UiC 2 $(if ($st -ceq 'none') { 'synced, not run yet' } else { $st }))" }
    Out-Line "  $(Get-UiC 1 $n.PadRight(20))  $t"
    if ($L -cmatch ' subject="(.*)"$') { Write-UiWrap 4 $Matches[1] }
    if ($L -cmatch ' ahead=0*([1-9]\d*)(?: |$)') { Write-UiWrap 4 "$($Matches[1]) commit(s) to bring back: agent-bridge $Peer fetch $n" '33' }
    if ($L -cmatch ' dirty=0*([1-9]\d*)(?: |$)') { Write-UiWrap 4 "$($Matches[1]) uncommitted change(s) there" '33' }
}
function Write-UiNoJobs([string]$Peer) { Write-UiWrap 2 'No jobs there.' '0'; Out-Line ''; $w = $Peer.Length + 32; Write-UiCmd "agent-bridge $Peer sync <name>" 'send your code' $w; Write-UiCmd "agent-bridge $Peer job <name> -c '<cmd>'" 'run a command on it' $w }
# --- Errors
$script:UiCmds = 'discover pair unpair advertise fleet ping peers check doctor status top pick auto sync update-checkout job logs wait stop ls fetch get done clean run guard msg reply wait-reply log digest notify-idle inbox read archive watch exchange task monitor install-cli setup uninstall update integrate sessions wait-idle config locate-repo version help' -split ' '
function Get-UiNear([string]$A) {   # the command it was probably meant to be, or nothing
    $best = ''; $bd = 99
    foreach ($b in $script:UiCmds) {
        $prev = @(0..$b.Length)
        for ($i = 1; $i -le $A.Length; $i++) { $cur = @($i) + @(0) * $b.Length; for ($j = 1; $j -le $b.Length; $j++) { $cur[$j] = [Math]::Min([Math]::Min($prev[$j], $cur[$j - 1]) + 1, $prev[$j - 1] + [int]($A[$i - 1] -cne $b[$j - 1])) }; $prev = $cur }
        if ($prev[$b.Length] -lt $bd) { $best = $b; $bd = $prev[$b.Length] }
    }
    if ($bd -le 2 -and $bd -lt $A.Length) { $best } else { '' }
}
function Write-UiErr([string]$M) {   # what went wrong, and what to do; $false where stderr isn't a console (then the plain line)
    if ([Console]::IsErrorRedirected -or $env:PAIR_BG -or $env:TERM -eq 'dumb') { return $false }
    $was = $script:UI, $script:UC, $script:UU
    $script:UI = $true; $script:UC = -not $env:NO_COLOR; $script:UU = [Console]::OutputEncoding.CodePage -eq 65001; $script:UiErrOut = $true
    try {
        [Console]::Error.Write("`r$($script:Esc)[K")
        if ($M -cmatch "^unknown command '([^']*)'") {
            $w = $Matches[1]; Out-Line ''; Out-Line "  $(Get-UiG fail) $(Get-UiC '1;31' "There's no command '$w'")"; Out-Line ''
            $near = Get-UiNear $w; if ($near) { Write-UiCmd "agent-bridge $near" 'did you mean this?' }; Write-UiCmd 'agent-bridge help' 'every command'; Out-Line ''; return $true
        }
        if ($M.StartsWith('no peers configured')) { Out-Line ''; Out-Line "  $(Get-UiG fail) $(Get-UiC '1;31' 'No machines paired yet')"; Out-Line ''; Write-UiCmd 'agent-bridge pair' 'run it on both machines'; Out-Line ''; return $true }
        if ($M -cmatch '^([a-z][a-z-]*)( [a-z|-]+)* [<\[(]' -and $Matches[1] -cin $script:UiCmds) {
            Out-Line ''; Out-Line "  $(Get-UiG warn) $(Get-UiC '1;33' 'Something is missing. This is how it goes:')"; Write-UiWrap 4 "agent-bridge $M" '36'; Out-Line ''; return $true
        }
        $i = $M.IndexOf(': '); $t = if ($i -ge 0) { $M.Substring(0, $i) } else { $M }; $d = if ($i -ge 0) { $M.Substring($i + 2) } else { '' }
        if ($M.StartsWith("run agent-bridge inside the project's git repo")) { $t = 'This works inside a project'; $d = "Go to your project's folder (a git repository), then run it again." }
        Out-Line ''
        if ($t.Length -gt 70) { Out-Line "  $(Get-UiG fail) $(Get-UiC '1;31' "That didn't work")"; Write-UiWrap 4 $M '0' } else { Out-Line "  $(Get-UiG fail) $(Get-UiC '1;31' $t)"; if ($d) { Write-UiWrap 4 $d '0' } }
        Out-Line ''; return $true
    } finally { $script:UI, $script:UC, $script:UU = $was; $script:UiErrOut = $false }
}
# --- The monitor's screen: the twin of monitor.jq (read it), as lines
function Get-UiMonitor($M, [int]$H, [string]$Hint) {
    $w = Get-UiCols; $u = $script:UU; $now = [long]$M.now; $s = Get-UiDot; $to = if ($u) { [string][char]0x2192 } else { '->' }
    $cl = { param($x) ([string]$x) -replace '[\x00-\x1f\x7f-\x9f]+', ' ' }
    $cut = { param($x, [int]$n) $x = & $cl $x; if ($x.Length -gt $n) { $x.Substring(0, [Math]::Max(0, $n - 1)) + $(if ($u) { [char]0x2026 } else { '~' }) } else { $x } }
    $pad = { param($x, [int]$n) (& $cut $x $n).PadRight($n) }
    $age = { param($a) $a = [long]$a; if ($a -lt 10) { 'now' } elseif ($a -lt 60) { "${a}s ago" } elseif ($a -lt 3600) { "$([Math]::Floor($a / 60))m ago" } elseif ($a -lt 86400) { "$([Math]::Floor($a / 3600))h ago" } else { "$([Math]::Floor($a / 86400))d ago" } }
    $at = { param($t, $f) [DateTimeOffset]::FromUnixTimeSeconds([long]$t).ToLocalTime().ToString($f, [cultureinfo]::InvariantCulture) }
    $gb = { param($x) ([Math]::Round([double]$x, 1)).ToString([cultureinfo]::InvariantCulture) }
    $edit = 'Edit', 'Write', 'MultiEdit', 'NotebookEdit', 'apply_patch'; $o = [Collections.Generic.List[string]]::new()
    $nw = if (@($M.machines).Count) { [Math]::Min(24, (@($M.machines | ForEach-Object { ([string]$_.name).Length }) | Measure-Object -Maximum).Maximum) } else { 8 }
    $o.Add(''); $o.Add("  $(Get-UiC '1;94' (Get-UiArrow)) $(Get-UiC 1 'Monitor')  $(Get-UiC 2 "$(& $at $now 'HH:mm:ss')$(if ($Hint) { "$s$Hint" })")"); $o.Add(''); $o.Add("  $(Get-UiC 1 'Machines')")
    foreach ($mc in $M.machines) {
        $nm = Get-UiC 1 (& $pad $mc.name $nw)
        if ($mc.up) {
            $ld = & $pad $mc.load 5; if ($mc.load -cin 'busy', 'heavy') { $ld = Get-UiC 33 $ld }
            $mem = if ($mc.ram_total -and $mc.ram_free) { "memory $(& $gb ([double]$mc.ram_total - [double]$mc.ram_free)) of $(& $gb $mc.ram_total) GB" } else { '' }
            $o.Add("  $(Get-UiG done) $nm  $(& $pad (Get-UiOs $mc.os) 7)  $ld  $(& $pad "CPU $(if ($null -ne $mc.cpu) { $mc.cpu } else { '?' })%" 8)  $mem$(if ([int]$mc.jobs -gt 0) { "$s$($mc.jobs) job$(if ([int]$mc.jobs -gt 1) { 's' }) running" })$(if ("$($mc.ac)" -eq '0') { "${s}battery $(& $cl $mc.battery)%" })$(if ($mc.local) { Get-UiC 2 '  (this one)' })")
        } else {
            $r = & $cl $mc.reason; if ($r.StartsWith("$($mc.name) ")) { $r = $r.Substring(([string]$mc.name).Length + 1) }
            $o.Add("  $(Get-UiG fail) $nm  $(Get-UiC 31 'not reachable')"); $o.Add("      $(Get-UiC 2 (& $cut $r ($w - 8)))")
        }
    }
    $o.Add(''); $o.Add("  $(Get-UiC 1 'Agents')")
    $ss = @($M.sessions | Where-Object { $_ -and $_.state -cne 'ended' } | Sort-Object { switch -CaseSensitive ($_.state) { 'waiting' { 0 } 'working' { 1 } default { 2 } } }, { -[long]$_.updated })
    if (-not $ss.Count) { $o.Add("    $(Get-UiC 2 'No agents are running')") }
    foreach ($x in $ss) {
        $k, $mk, $t = switch -CaseSensitive ($x.state) { 'working' { '36', $(if ($u) { [string][char]0x25CF } else { '[..]' }), 'working' } 'waiting' { '1;33', $(if ($u) { '!' } else { '[!]' }), 'needs you' } default { '2', $(if ($u) { [string][char]0x25CB } else { '[  ]' }), [string]$x.state } }
        $pr = "$(if ($x.project) { $x.project } else { '-' })$(if ($x.branch) { " ($($x.branch))" })"
        $o.Add("  $(Get-UiC $k $mk) $(Get-UiC $k (& $pad $t 9))  $(Get-UiC 1 (& $pad $(if ($x.agent) { $x.agent } else { 'agent' }) 8))  $(& $pad $pr 30)  $(Get-UiC 2 "on $(& $cl $x.machine)$s$(& $age ($now - [long]$x.updated))")")
        if ($x.state -ceq 'waiting' -and $x.detail) { $o.Add("      $(Get-UiC 2 'Waiting for') $(& $cut $x.detail ($w - 20))") }
        if ($x.prompt) { $o.Add("      $(Get-UiC 2 'Task       ') $(& $cut $x.prompt ($w - 20))") }
        if ($x.state -ceq 'working' -and $x.tool) { $o.Add("      $(Get-UiC 2 'Right now  ') $(Get-UiC 2 (& $cut $(if ($x.tool -ceq 'Bash') { "running $($x.detail)" } elseif ($x.tool -cin $edit) { "editing $($x.detail)" } else { "$($x.tool) $($x.detail)" }) ($w - 20)))") }
    }
    $o.Add(''); $o.Add("  $(Get-UiC 1 'Jobs')")
    $js = @($M.jobs | Where-Object { $_ -and ($_.state -ceq 'running' -or $now - [long]$_.updated -lt 3600) } | Select-Object -First 6)
    if (-not $js.Count) { $o.Add("    $(Get-UiC 2 'No jobs in the last hour')") }
    foreach ($j in $js) {
        $k, $mk, $t = if ($j.state -ceq 'running') { '36', $(if ($u) { [string][char]0x25CF } else { '[..]' }), 'running' } elseif ("$($j.exit)" -eq '0') { '32', $(if ($u) { [string][char]0x2713 } else { '[ok]' }), 'passed' }
            elseif ($null -ne $j.exit) { '31', $(if ($u) { [string][char]0x2717 } else { '[!!]' }), 'failed' } else { '2', $(if ($u) { [string][char]0x25CB } else { '[  ]' }), [string]$j.state }
        $st = if ($j.started) { $j.started } elseif ($j.updated) { $j.updated } else { $now }
        $o.Add("  $(Get-UiC $k $mk) $(Get-UiC $k (& $pad $t 9))  $(Get-UiC 1 (& $pad $j.job 20))  $(& $cl $j.origin) $to $(& $cl $j.machine)$(if ($j.state -ceq 'running' -and $j.step) { "${s}step $(& $cl $j.step)$(if ($j.steps) { " of $($j.steps)" })" })$(if ($j.exit) { "${s}exit $($j.exit)" })$(Get-UiC 2 "$s$(& $age ($now - [long]$st))")")
    }
    $cs = @($M.connected | Where-Object { $_ -and $_.op -cnotin 'activity', 'hold' })
    if ($cs.Count) { $o.Add(''); $o.Add("  $(Get-UiC 1 'In use by another machine')"); foreach ($c in $cs) { $o.Add("    $(& $cl $c.origin) $to $(& $cl $c.machine)  $(& $cl $c.op)$(Get-UiC 2 "$s$(& $age ($now - [long]$c.at))")") } }
    $o.Add(''); $o.Add("  $(Get-UiC 1 'Recent activity')")
    $ev = [Collections.Generic.List[object]]::new(); $last = ''
    foreach ($e in $M.events) {
        if (-not $e -or ($e.kind -ceq 'prompt' -and ([string]$e.detail).StartsWith('<task'))) { continue }
        $key = if ($e.src -ceq 'hook' -and $e.kind -ceq 'tool') { "t|$($e.machine)|$($e.agent)|$($e.session)|$(if ($e.name -ceq 'Bash') { 'run' } elseif ($e.name -cin $edit) { 'edit' } else { $e.name })" } else { "e|$($e.ts)|$($e.src)|$($e.kind)|$($e.name)|$($e.detail)" }
        if ($ev.Count -and $key -ceq $last) { $ev[$ev.Count - 1].E = $e; $ev[$ev.Count - 1].N++ } else { $ev.Add([pscustomobject]@{ E = $e; N = 1 }) }; $last = $key
    }
    if (-not $ev.Count) { $o.Add("    $(Get-UiC 2 'Nothing in the last hour')") }
    foreach ($r in @($ev | Select-Object -Last ([Math]::Max(5, $H - $o.Count - 2)))) {
        $e = $r.E; $n = $r.N; $d = [string]$e.detail
        $who = switch -CaseSensitive ($e.src) { 'hook' { if ($e.agent) { $e.agent } else { 'agent' } } 'peer' { if ($e.origin) { $e.origin } else { '?' } } default { 'job' } }
        $what = if ($e.src -ceq 'hook') {
            if ($e.kind -ceq 'tool') {
                if ($e.name -ceq 'Bash') { if ($n -gt 1) { "ran $n commands" } else { "ran $d" } } elseif ($e.name -cin $edit) { if ($n -gt 1) { "made $n edits" } else { "edited $d" } }
                else { "used $((([string]$e.name) -creplace '^mcp__', '').Replace('__', ' '))$(if ($n -gt 1) { " $n times" })" }
            } elseif ($e.kind -ceq 'prompt') { "was asked: $d" } else { switch -CaseSensitive ($e.name) { 'idle' { 'finished, and is idle' } 'started' { 'session started' } 'ended' { 'session ended' } 'waiting' { "needs its owner: $d" } default { "$($e.name) $d" } } }
        } elseif ($e.src -ceq 'peer') { "$(switch -CaseSensitive ($e.name) { 'job_start' { 'started a job:' } 'sync' { 'sent code:' } 'run' { 'ran a command:' } default { "used this machine: $_" } }) $d$(if ($e.exit) { " (failed, exit $($e.exit))" })" }
        elseif ($e.src -ceq 'job') { "$(if ($e.job) { $e.job } else { $e.name }): $(if ($e.kind -ceq 'end') { if ("$($e.exit)" -eq '0') { 'passed' } else { "failed, exit $($e.exit)" } } elseif ($e.kind -ceq 'step') { "step $($e.name) $d" } else { "$($e.kind) $d" })" }
        else { "$($e.kind) $($e.name) $d" }
        $o.Add("    $(Get-UiC 2 (& $at $e.ts 'HH:mm'))  $(& $pad $e.machine $nw)  $(& $pad $who 8)  $(& $cut $what ($w - $nw - 24))")
    }
    $o
}
