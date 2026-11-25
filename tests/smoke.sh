#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge smoke test: everything that can be checked without a second machine.
#
#   tests/smoke.sh            # needs bash, git, jq; pwsh and shellcheck are used when present
#
# 1. syntax of every script (bash -n, the PowerShell parser) and shellcheck warnings
# 2. the plugin and marketplace manifests, the example configs
# 3. the step-summary parsers (summary.awk and summary.ps1) on tests/fixtures, which must agree
# 4. config layering, peer resolution and path mapping
# 5. message encoding: the runner's JSON escaping, and messages through a fake peer
# 6. whole flows (sync, jobs, steps, --expect, fetch, the refusals, done, clean, guard, messages) against a fake
#    macOS/Linux peer on this machine (AGENT_BRIDGE_TEST_LOCAL=1 runs the peer side here instead of over ssh), with
#    the bash client and, when pwsh is installed, the PowerShell client
set -uo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
AB="$root/bin/agent-bridge"
pass=0; fail=0
ok() { pass=$((pass + 1)); echo "ok    $*"; }
bad() { fail=$((fail + 1)); echo "FAIL  $*"; }
check() { local d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }
expect_out() { # description, expected substring, command...
  local d=$1 want=$2 out; shift 2
  out="$("$@" 2>&1)"
  case $out in *"$want"*) ok "$d" ;; *) bad "$d (wanted '$want')"; printf '%s\n' "$out" | sed 's/^/      /' | tail -15 ;; esac
}
expect_rc() { # description, expected exit code, command...
  local d=$1 want=$2 rc=0 out; shift 2
  out="$("$@" 2>&1)" || rc=$?
  if [ "$rc" = "$want" ]; then ok "$d"; else bad "$d (exit $rc, wanted $want)"; printf '%s\n' "$out" | sed 's/^/      /' | tail -15; fi
}
have_pwsh=""; command -v pwsh >/dev/null 2>&1 && have_pwsh=1
command -v jq >/dev/null 2>&1 || { echo "jq is needed"; exit 2; }

echo "== 1. syntax"
for f in "$root"/bin/agent-bridge "$root"/lib/peer/posix.sh "$root"/lib/job/*.sh "$root"/setup/*.sh "$root"/tests/*.sh; do
  check "bash -n ${f#"$root"/}" bash -n "$f"
done
if command -v shellcheck >/dev/null 2>&1; then
  check "shellcheck (warnings)" shellcheck -s bash -S warning -e SC2154,SC2088 "$root"/bin/agent-bridge "$root"/lib/peer/posix.sh "$root"/lib/job/*.sh "$root"/setup/*.sh
else echo "skip  shellcheck (not installed)"; fi
if [ -n "$have_pwsh" ]; then
  for f in "$root"/bin/*.ps1 "$root"/lib/peer/*.ps1 "$root"/lib/job/*.ps1 "$root"/setup/*.ps1; do
    check "PowerShell parser ${f#"$root"/}" pwsh -NoProfile -Command "\$e = \$null; [void][System.Management.Automation.Language.Parser]::ParseFile('$f', [ref]\$null, [ref]\$e); if (\$e) { \$e | ForEach-Object { \$_.Message }; exit 1 }"
  done
else echo "skip  PowerShell parser (no pwsh)"; fi

echo "== 2. manifests"
check "plugin.json is JSON with a name" jq -e '.name == "agent-bridge"' "$root/.claude-plugin/plugin.json"
check "marketplace.json lists the plugin" jq -e '.plugins[0].name == "agent-bridge" and .owner.name' "$root/.claude-plugin/marketplace.json"
for f in "$root"/examples/*.json; do check "example ${f##*/} is JSON" jq -e . "$f"; done
for f in "$root"/skills/*/SKILL.md "$root"/commands/*.md; do check "frontmatter ${f#"$root"/}" grep -q '^description: ' "$f"; done
if command -v claude >/dev/null 2>&1; then check "claude plugin validate" claude plugin validate "$root"; fi

echo "== 3. step summaries"
for f in "$root"/tests/fixtures/*.log; do
  b="${f%.log}"; want="$(cat "$b.expected")"
  got="$(awk -f "$root/lib/job/summary.awk" "$f")"
  if [ "$got" = "$want" ]; then ok "summary.awk ${f##*/}"; else bad "summary.awk ${f##*/}: [$got] wanted [$want]"; fi
  if [ -n "$have_pwsh" ]; then
    got="$(pwsh -NoProfile -Command ". '$root/lib/job/summary.ps1'; Get-StepSummary '$f'")"
    if [ "$got" = "$want" ]; then ok "summary.ps1 ${f##*/}"; else bad "summary.ps1 ${f##*/}: [$got] wanted [$want]"; fi
  fi
done

echo "== 4. config and paths"
T="$(mktemp -d "${TMPDIR:-/tmp}/agent-bridge-smoke.XXXXXX")"
trap 'rm -rf "$T"' EXIT
git init -q --bare "$T/origin.git"
git clone -q "$T/origin.git" "$T/here" 2>/dev/null
git clone -q "$T/origin.git" "$T/peer" 2>/dev/null
for r in here peer; do git -C "$T/$r" config user.email smoke@example.com; git -C "$T/$r" config user.name Smoke; done
( cd "$T/here" && printf '.claude/worktrees/\n' > .gitignore && echo one > a.txt && git add . && git commit -qm one && git push -q origin HEAD:main )
git -C "$T/peer" pull -q origin main 2>/dev/null
os="$( [ "$(uname)" = Darwin ] && echo macos || echo linux )"
cat > "$T/user.json" <<EOF
{ "self": "alpha", "peers": { "beta": { "ssh": "unused-alias", "os": "$os", "repo": "/nowhere/{project}",
  "repos": { "here": "$T/peer" }, "cargo_jobs": 3, "env": { "SMOKE": "from user" },
  "presets": { "hello": "echo hello-preset" } },
  "gamma": { "ssh": "g", "os": "windows", "repo": "D:/src/{project}" } } }
EOF
cat > "$T/here/.agent-bridge.json" <<'EOF'
{ "default_peer": "beta", "presets": { "pair": ["echo first", "echo second"] }, "peers": { "beta": { "env": { "SMOKE": "from project", "QUOTE": "it's \"quoted\"" } } } }
EOF
export AGENT_BRIDGE_CONFIG="$T/user.json" AGENT_BRIDGE_TEST_LOCAL=1 AGENT_BRIDGE_SESSION=smoke
cd "$T/here" || exit 2
expect_out "repos[project] wins over repo" "repo=$T/peer" "$AB" config
expect_out "{project} is filled in" "repo=D:/src/here" "$AB" config
expect_out "presets merge across files" "presets: hello, pair" "$AB" config
expect_out "the project file overrides the user file key by key" '"SMOKE": "from project"' "$AB" config --json
expect_rc "an unknown peer is refused" 2 "$AB" nosuch status
expect_rc "a bad job name is refused" 2 "$AB" beta sync Bad_Name
expect_rc "--expect refuses '..'" 2 "$AB" beta job x --expect ../etc/passwd -c true
expect_rc "--expect refuses absolute paths" 2 "$AB" beta job x --expect /tmp/x -c true
expect_rc "is-job is false for a normal checkout" 1 "$AB" is-job "$T/here"
printf '{ "self": "Not OK" }' > "$T/here/.agent-bridge.local.json"
expect_rc "the local file overrides, and a bad self is refused" 2 "$AB" config
rm "$T/here/.agent-bridge.local.json"
if [ -n "$have_pwsh" ]; then
  expect_out "PowerShell client: same config" "repo=$T/peer" pwsh -NoProfile -File "$root/bin/agent-bridge.ps1" config
  expect_out "PowerShell client: {project}" "repo=D:/src/here" pwsh -NoProfile -File "$root/bin/agent-bridge.ps1" config
fi

echo "== 5. message encoding"
js="$(sed -n '/^json_str()/,/^}/p' "$root/lib/job/runner.sh")"
weird=$'tab\there "quotes" back\\slash\nnew line'
got="$(bash -c "$js"$'\n''json_str "$1"' _ "$weird" | jq -r .)"
if [ "$got" = "$weird" ]; then ok "runner json_str round-trips quotes, backslashes, tabs, newlines"; else bad "json_str: [$got]"; fi

echo "== 6. flows against a fake peer"
flows() { # <label> <client...>
  local L=$1; shift
  local C=("$@") wt="$T/peer/.claude/worktrees/bridge-alpha-f$L"
  echo "-- $L client"
  ( cd "$T/here" && echo "$L" > "c-$L.txt" && git add . && git commit -qm "commit for $L" )
  expect_out "$L: sync sends a bundle" "worktree $wt" "${C[@]}" sync "f$L"
  check "$L: the job worktree has the marker" "$AB" is-job "$wt"
  expect_out "$L: preset steps and env reach the job" "from project" "${C[@]}" job "f$L" --preset pair -c 'echo "$SMOKE"' -c 'echo "$QUOTE"'
  expect_out "$L: CARGO_BUILD_JOBS from cargo_jobs" "jobs=3" "${C[@]}" job "f$L" -c 'echo "jobs=$CARGO_BUILD_JOBS target=$CARGO_TARGET_DIR"'
  expect_rc "$L: a failing step's code comes back" 7 "${C[@]}" job "f$L" -c 'echo a' -c 'exit 7' -c 'echo still runs'
  expect_rc "$L: a missing --expect output is exit 65" 65 "${C[@]}" job "f$L" -c 'echo hi' --expect out.txt
  expect_rc "$L: a produced --expect output passes" 0 "${C[@]}" job "f$L" -c 'echo x > "$AGENT_BRIDGE_BUILD_DIR/r.txt"' --expect @build/r.txt
  expect_out "$L: get copies a job's file" "Copied" "${C[@]}" get "f$L" @build/r.txt "$T/r-$L.txt"
  expect_rc "$L: get refuses a file that isn't there" 2 "${C[@]}" get "f$L" nothere.txt
  expect_out "$L: ls shows the steps" "steps=01-" "${C[@]}" ls
  ( cd "$wt" && echo peer > "p-$L.txt" && git add "p-$L.txt" && git commit -qm "peer work $L" )
  expect_rc "$L: sync refuses to drop unfetched peer commits" 2 "${C[@]}" sync "f$L"
  expect_rc "$L: done refuses while commits aren't fetched" 2 "${C[@]}" done "f$L"
  expect_out "$L: fetch brings them back" "peer work $L" "${C[@]}" fetch "f$L"
  expect_rc "$L: done works once fetched" 0 "${C[@]}" done "f$L"
  expect_rc "$L: the worktree is gone" 1 test -d "$wt"
  expect_out "$L: msg is delivered" "delivered" "${C[@]}" msg any "hello from $L"
  check "$L: sync for a background job" "${C[@]}" sync "g$L"
  expect_out "$L: a background job starts" "started in the background" "${C[@]}" job "g$L" --bg -c 'sleep 2; echo bg'
  expect_rc "$L: wait returns the bg job's code" 0 "${C[@]}" wait "g$L" --timeout 60
  expect_out "$L: its done message is pulled" "kind=done" "${C[@]}" exchange
  expect_out "$L: clean keeps a job active minutes ago" "keep  g$L: active" "${C[@]}" clean
  expect_out "$L: clean --force --apply removes it" "done  g$L" "${C[@]}" clean --force --apply
}
flows bash "$AB"
[ -z "$have_pwsh" ] || flows pwsh pwsh -NoProfile -File "$root/bin/agent-bridge.ps1"

echo "-- fetch fails loudly when the base branch is gone"
"$AB" sync base-gone >/dev/null 2>&1
git -C "$T/peer" branch -D bridge/alpha/base-gone >/dev/null 2>&1
expect_rc "fetch refuses without the base branch" 2 "$AB" fetch base-gone
"$AB" done base-gone --force >/dev/null 2>&1
echo "-- a peer named on the command line"
expect_out "bash: <peer> first loads that peer" "No jobs from alpha on beta" "$AB" beta ls
[ -z "$have_pwsh" ] || expect_out "pwsh: <peer> first loads that peer" "No jobs from alpha on beta" pwsh -NoProfile -File "$root/bin/agent-bridge.ps1" beta ls
echo "-- safety"
expect_rc "--expect refuses .git" 2 "$AB" beta job x --expect .git/config -c true
expect_rc "clean exits 0 (bash)" 0 "$AB" clean
[ -z "$have_pwsh" ] || expect_rc "clean exits 0 (pwsh)" 0 pwsh -NoProfile -File "$root/bin/agent-bridge.ps1" clean
mkdir -p "$T/peer/.claude/worktrees/bridge-alpha-left"
owner_branch="$(git -C "$T/peer" symbolic-ref --short HEAD)"
expect_rc "sync refuses a leftover folder that isn't a worktree" 2 "$AB" sync left
expect_rc "job refuses it too" 2 "$AB" job left -c true
check "the owner's checkout kept its branch" test "$(git -C "$T/peer" symbolic-ref --short HEAD)" = "$owner_branch"
check "and got no marker" test ! -e "$T/peer/.git/agent-bridge-job"
rmdir "$T/peer/.claude/worktrees/bridge-alpha-left"
AGENT_BRIDGE_SELF=alpha-x "$AB" sync y >/dev/null 2>&1
expect_rc "a dash-prefix origin's worktree is refused (alpha + x-y vs alpha-x + y)" 2 "$AB" sync x-y
AGENT_BRIDGE_SELF=alpha-x "$AB" done y >/dev/null 2>&1
echo "-- sweep with spaces in the path"
mkdir -p "$T/sp ace"; git clone -q "$T/origin.git" "$T/sp ace/peer" 2>/dev/null
jq --arg r "$T/sp ace/peer" '.peers.delta = {ssh: "d", os: .peers.beta.os, repo: $r}' "$T/user.json" > "$T/user2.json"
mkdir -p "$T/sp" && touch "$T/sp/keep"
AGENT_BRIDGE_CONFIG="$T/user2.json" "$AB" delta sync sw >/dev/null 2>&1
AGENT_BRIDGE_CONFIG="$T/user2.json" "$AB" delta job sw -c true >/dev/null 2>&1
b="$T/sp ace/peer/.claude/agent-bridge/build"
mkdir -p "$b/bridge-alpha-decoy"     # no origin marker: not the sweep's to remove
git -C "$T/sp ace/peer" worktree remove --force "$T/sp ace/peer/.claude/worktrees/bridge-alpha-sw"; rm -rf "$T/sp ace/peer/.claude/agent-bridge/jobs/alpha-sw"
expect_out "the orphaned build folder is listed with its full path" "would sweep $b/bridge-alpha-sw (its job is gone)" env AGENT_BRIDGE_CONFIG="$T/user2.json" "$AB" delta clean
AGENT_BRIDGE_CONFIG="$T/user2.json" "$AB" delta clean --apply >/dev/null 2>&1
check "clean --apply removed it" test ! -e "$b/bridge-alpha-sw"
check "the unmarked decoy is kept" test -d "$b/bridge-alpha-decoy"
check "nothing outside was touched" test -f "$T/sp/keep"
echo "-- guard"
printf 'SF:a\nLF:100\nLH:90\nend_of_record\n' > "$T/good.info"; printf 'SF:a\nLF:100\nLH:60\nend_of_record\n' > "$T/low.info"
expect_out "guard records a first value" "ok: cov = 90.00" "$AB" guard cov --lcov "$T/good.info"
expect_rc "guard refuses a sharp drop" 1 "$AB" guard cov --lcov "$T/low.info"
expect_rc "guard --force accepts it" 0 "$AB" guard cov --lcov "$T/low.info" --force
"$AB" sync crash >/dev/null 2>&1
"$AB" job crash -c 'printf "%s\n" "  process didn'"'"'t exit successfully: x (signal: 11, SIGSEGV: invalid memory reference)"' >/dev/null 2>&1
expect_rc "guard refuses a job whose test binary crashed" 1 "$AB" guard cov2 --value 95 --job crash
"$AB" done crash >/dev/null 2>&1
echo "-- inbox"
expect_out "inbox lists the done messages" "kind" "$AB" inbox --json
expect_out "archive files them" "Archived" "$AB" archive --all

echo
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
