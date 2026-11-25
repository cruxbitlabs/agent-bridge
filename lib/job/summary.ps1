# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge: one-line summary of a job step's output (PowerShell; the POSIX twin is summary.awk, same output).
# Dot-source it, then: Get-StepSummary <log file>. Matching is case-sensitive (-cmatch): 'FAILED' never matches
# '0 failed'. See summary.awk for the parsers and how to add one.

function Get-StepSummary([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    $add = { param($list, $item) if (-not $list.Contains($item)) { $list.Add($item) } }
    $capped = { param($list, $n) $s = (@($list | Select-Object -First $n) -join ', '); if ($list.Count -gt $n) { $s += " (+$($list.Count - $n) more)" }; $s }
    $cargo = $false; $ct = $false; $cp = 0; $cf = 0; $ci = 0; $cerr = 0
    $cnames = [Collections.Generic.List[string]]::new(); $ccc = [Collections.Generic.List[string]]::new()
    $pyt = ''; $pyf = [Collections.Generic.List[string]]::new()
    $jt = ''; $jf = [Collections.Generic.List[string]]::new()
    $gok = 0; $gfail = 0; $gf = [Collections.Generic.List[string]]::new()
    $custom = ''; $crashed = 0
    foreach ($l in [IO.File]::ReadLines($Path)) {
        $l = $l.TrimEnd("`r")
        if ($l -cmatch '^ *(Compiling|Checking|Finished|Running|Doc-tests) ') { $cargo = $true }
        if ($l -cmatch '^test result: ') {
            $cargo = $true; $ct = $true
            if ($l -cmatch '(\d+) passed') { $cp += [int]$Matches[1] }
            if ($l -cmatch '(\d+) failed') { $cf += [int]$Matches[1] }
            if ($l -cmatch '(\d+) ignored') { $ci += [int]$Matches[1] }
            continue
        }
        if ($l -cmatch '^test (.*) \.\.\. FAILED$') { & $add $cnames $Matches[1]; continue }
        if ($l -cmatch '^error: could not compile `([^`]*)`') { & $add $ccc $Matches[1]; continue }
        if ($l -cmatch '^error(\[[A-Z0-9]+\])?: ' -and $l -cnotmatch '^error: (test failed|\d+ targets? failed)') { $cerr++ }
        if ($l -cmatch "process didn't exit successfully: .*\((signal: |exit status: 0x|exit code: 0x)") { $crashed++ }
        if ($l -cmatch '^=+ (.*(passed|failed|error|errors|skipped|deselected|no tests ran).*) in [0-9.]+s.* =+$') { $pyt = $Matches[1] }
        if ($l -cmatch '^(FAILED|ERROR) ([^ ]+)') { & $add $pyf $Matches[2] }
        if ($l -cmatch '^Tests: +([0-9].*)$') { $jt = $Matches[1] }
        if ($l -cmatch '^FAIL ([^ \t]+)') { & $add $jf $Matches[1] }
        if ($l -cmatch "^ok  `t") { $gok++ }
        if ($l -cmatch "^FAIL`t") { $gfail++ }
        if ($l -cmatch '^--- FAIL: ([^ ]+)') { & $add $gf $Matches[1] }
        if ($l -cmatch '^AGENT_BRIDGE_SUMMARY: (.*)$') { $custom += " | $($Matches[1])" }
    }
    $s = ''
    if ($ct) { $s += " | tests: $cp passed, $cf failed, $ci ignored" }
    if ($cnames.Count) { $s += ' | failed: ' + (& $capped $cnames 20) }
    if ($cargo -and $cerr) { $s += " | errors: $cerr" }
    if ($ccc.Count) { $s += ' | could not compile: ' + ($ccc -join ', ') }
    if ($crashed) { $s += " | crashed: $crashed" }
    if ($pyt) { $s += " | pytest: $pyt" }
    if ($pyt -and $pyf.Count) { $s += ' | failed: ' + (& $capped $pyf 20) }
    if ($jt) { $s += " | jest: $jt" }
    if ($jt -and $jf.Count) { $s += ' | failed: ' + (& $capped $jf 20) }
    if ($gok -or $gfail) { $s += " | go: $gok ok, $gfail FAIL" }
    if (($gok -or $gfail) -and $gf.Count) { $s += ' | failed: ' + (& $capped $gf 20) }
    $s + $custom
}
