# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge: one-line summary of a job step's output (POSIX awk; the PowerShell twin is summary.ps1).
#
# Prints nothing, or " | ..." parts the runner appends to "step NN-name: exit N". Each parser only speaks when its
# tool's output is there. All matching is case-sensitive on purpose: 'FAILED' must never match '0 failed'.
#
#   cargo   "tests: P passed, F failed, I ignored | failed: <names> | errors: N | could not compile: <crates>
#            | crashed: N" (a test binary killed by a signal or a Windows status: its results are missing)
#   pytest  "pytest: <its final counts> | failed: <node ids>"
#   jest    "jest: <its Tests: line> | failed: <files>"
#   go      "go: N ok, M FAIL | failed: <tests>"
#   any     a line "AGENT_BRIDGE_SUMMARY: <text>" in the output adds " | <text>" (for any other tool: print it yourself)
#
# To add a parser: collect in the main block, print in END, and mirror it in summary.ps1 and tests/fixtures.

function add(list, item) {
  if (index(", " list ", ", ", " item ", ") > 0) return list
  return list == "" ? item : list ", " item
}
function capped(list, n,    a, k, out, i) {
  k = split(list, a, ", ")
  if (k <= n) return list
  out = a[1]
  for (i = 2; i <= n; i++) out = out ", " a[i]
  return out " (+" (k - n) " more)"
}
{ sub(/\r$/, "") }

# cargo
/^ *(Compiling|Checking|Finished|Running|Doc-tests) / { cargo = 1 }
/^test result: / {
  cargo = 1; ct = 1
  if (match($0, /[0-9]+ passed/)) cp += substr($0, RSTART, RLENGTH) + 0
  if (match($0, /[0-9]+ failed/)) cf += substr($0, RSTART, RLENGTH) + 0
  if (match($0, /[0-9]+ ignored/)) ci += substr($0, RSTART, RLENGTH) + 0
  next
}
/^test .* \.\.\. FAILED$/ { n = $0; sub(/^test /, "", n); sub(/ \.\.\. FAILED$/, "", n); cnames = add(cnames, n); next }
/^error: could not compile `/ { c = $0; sub(/^error: could not compile `/, "", c); sub(/`.*/, "", c); ccc = add(ccc, c); next }
/^error(\[[A-Z0-9]+\])?: / { if ($0 !~ /^error: (test failed|[0-9]+ targets? failed)/) cerr++ }
# a test binary that crashed (a signal, or a Windows status code) rather than failing its tests (exit 101)
/process didn't exit successfully: .*\((signal: |exit status: 0x|exit code: 0x)/ { crashed++ }

# pytest: the closing "==== 2 failed, 10 passed in 1.23s ====" line and the short summary's FAILED/ERROR lines
/^=+ .*(passed|failed|error|errors|skipped|deselected|no tests ran).* in [0-9.]+s.* =+$/ {
  p = $0; sub(/^=+ /, "", p); sub(/ in [0-9.]+s.*$/, "", p); pyt = p
}
/^(FAILED|ERROR) [^ ]+/ { split($0, w, " "); pyf = add(pyf, w[2]) }

# jest
/^Tests: +[0-9]/ { j = $0; sub(/^Tests: +/, "", j); jt = j }
/^FAIL [^ \t]/ { split($0, w, " "); jf = add(jf, w[2]) }

# go test
/^ok  \t/ { gok++ }
/^FAIL\t/ { gfail++ }
/^--- FAIL: / { g = $0; sub(/^--- FAIL: /, "", g); sub(/ \(.*$/, "", g); gf = add(gf, g) }

# anything else
/^AGENT_BRIDGE_SUMMARY: / { u = $0; sub(/^AGENT_BRIDGE_SUMMARY: /, "", u); custom = custom " | " u }

END {
  s = ""
  if (ct) s = s " | tests: " (cp + 0) " passed, " (cf + 0) " failed, " (ci + 0) " ignored"
  if (cnames != "") s = s " | failed: " capped(cnames, 20)
  if (cargo && cerr) s = s " | errors: " cerr
  if (ccc != "") s = s " | could not compile: " ccc
  if (crashed) s = s " | crashed: " crashed
  if (pyt != "") s = s " | pytest: " pyt
  if (pyt != "" && pyf != "") s = s " | failed: " capped(pyf, 20)
  if (jt != "") s = s " | jest: " jt
  if (jt != "" && jf != "") s = s " | failed: " capped(jf, 20)
  if (gok || gfail) s = s " | go: " (gok + 0) " ok, " (gfail + 0) " FAIL"
  if ((gok || gfail) && gf != "") s = s " | failed: " capped(gf, 20)
  printf "%s", s custom
}
