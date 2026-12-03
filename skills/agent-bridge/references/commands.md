# agent-bridge: commands

Part of the agent-bridge skill ([../SKILL.md](../SKILL.md)); its Rules apply throughout.

## Commands

| Command | What it does |
|---|---|
| `peers` / `ping` | Every peer at once: up (round trip, OS, load, cores, clock skew) or down and why; plus unpaired machines seen on the LAN. `ping` is one peer. Both work outside a repo. |
| `discover` | Machines running agent-bridge on the LAN right now (pairing, or advertising), and whether each is paired here. |
| `install-cli` | Put `agent-bridge` on the user's own shell PATH: each Claude Code session does it by itself while it's missing, so run it only when `--status` says it's missing and `automatic: on` (say what it wrote); `automatic: off` means the user removed it: only with their OK. For pairing in a terminal, on both machines. |
| `pair --check` | What this machine still needs before it can pair, read-only: each `needs the owner:` line is the owner's to do first. |
| `pair --bg` / `--status` / `--confirm` | Pair with another machine (W0). Only the owner can finish it: `--confirm` asks them, in a dialog. |
| `locate-repo` | Where this project's clone is on the peer. A peer without `repo` gets it found (by the project's first commit) and saved the first time it's used. |
| `doctor` | Checks everything, both directions: ssh config, key, host-key pin, address vs `allowed_from`, port, login, repo, tools, disk, sleep settings, clocks, and the link itself (each side's OpenSSH, the key exchange, login and operation times). One `ok`/`warn`/`FAIL` line each, with the fix. Exit 1 on a FAIL. |
| `check` | Quick: the link works; the peer's hardware, tool versions (in its repo, so pinned toolchains answer), its repo, your jobs there. |
| `status [--json]` | The peer right now, one `key=value` line (`cpu_pct`, `load1`/`cores`, `ram_free_gb`, `disk_free_gb`, `build_free_gb`, `ac`, `battery_pct`, `throttled`, `gpu_util`, `top`, `slots_used`/`max_jobs`, `load=idle\|busy\|heavy`, `unread`), then `job=` lines (`state=queued` waits for a slot) and `who=` lines for agents there. `--json` for all of it as JSON. |
| `top [--once]` | Every peer's load at a glance, refreshed every `--interval` seconds. |
| `pick [--preset P] [--os O] [--need-ram GB] [--agent]` | The best peer for a job right now, with a reason line for each. Use `auto` as the peer to let it choose (`agent-bridge auto job ...`). |
| `status --set "<doing>"` / `--clear` | Publish what you're doing, for the other side's `status`. |
| `sync <job> [<ref>]` | Send `<ref>` (default HEAD) to the job worktree, as a bundle of only what the peer lacks (none when it has `<ref>`). Refuses when the worktree has commits you haven't fetched (`--force` drops them). |
| `update-checkout [--dry-run]` | Bring the peer owner's own checkout up to the remote's default branch: this machine fetches and sends what the peer lacks; the peer's `origin/<branch>` only moves forward, and its `<branch>` is only fast-forwarded, only when it's checked out with no uncommitted changes to tracked files. Otherwise it says what's in the way and changes nothing else. Use it after pushing, so the agent and the owner there see the new code; `--dry-run` first if unsure. |
| `job <job> -c '<cmd>' [-c ...]` / `-f <file>` / `--preset <name>` | Run in the job worktree. Every `-c`, preset step or `# step: <name>` line in the file is a **step** with its own log, exit code and summary. Output streams here; the exit code is the first failing step's. |
| `job <job> --bg ...` | The same, detached: it outlives the SSH session, and a `done` message comes to your inbox. |
| `job ... --expect <path>` | An output the job must produce (a report, a coverage file): deleted before the job, so a run that fails early can never leave an old one behind; missing afterwards means exit 65. `@build/<path>` is in the job's build folder. |
| `logs <job> [-n N] [--follow] [--step NN]` | The job's log, or one step's. |
| `wait <job> [--timeout S]` | Wait; prints each step's result line; returns the job's exit code (124 on timeout). |
| `stop <job>` | Kill the job and everything it started (exit 143). |
| `ls` | Your jobs there: state, branch, commits `ahead`, `dirty`, `steps=01-x:0,...`, sizes. |
| `fetch <job>` | The job worktree's new commits come back as branch `from-<peer>/<job>`. Fails loudly if the job's base branch is gone. |
| `get <job> <path> [<local>]` | Copy one file the job made (checks it exists first). |
| `done <job>` | Remove the job worktree, branches, build folder and logs. Refuses while it holds commits you haven't fetched or uncommitted changes (`--force` to drop them). |
| `clean [--apply] [--force] [--stale-days N]` | `done` every finished job with nothing left to fetch (jobs active in the last 2 hours are kept unless `--force`), and sweep this machine's build folders there: orphans and ones unused for N days (default 7). Dry run unless `--apply`. |
| `run -c '<cmd>'` | A one-off command in the peer's repo folder. For read-only checks only (`git log`, `ls`, versions). |
| `guard <key> --lcov <file> \| --value N [--job J]` | Before publishing a report: refuses when job J crashed (a test binary killed, not just failing) or lost an expected output, or when the value fell more than `--max-drop` points (default 2) below the last accepted one. |
| `msg`, `reply`, `wait-reply`, `inbox`, `read`, `archive`, `watch`, `exchange` | Messages: see below and [protocol.md](protocol.md). `--priority`, `--due`, `--data '<json>'`, `--attach <file>`, `msg --all`; `read --out <dir>` saves attachments. |
| `log add [--kind K] "<text>"`, `log [ls] [--since 2h] [-n N] [--json]` | The project log: an entry kept here and sent to every peer (`decision`, `finding`, `warning`, `note`); the list, marked seen for this session. The MCP tool `project_log` does both. |
| `digest [--json]` | What needs someone, one line each (urgent mail, tasks blocked, to accept, waiting, overdue or stale, paused threads, held and refused mail, sessions waiting for their owner). Read-only. The MCP tool `digest` does the same. |
| `<peer> notify-idle <session>` | One notice back when that session next goes idle or ends (a `status` message); returns at once. The MCP tool `notify_when_idle` does the same. |
| `task new\|accept\|decline\|start\|progress\|block\|done\|fail\|cancel\|note\|reassign\|ls\|show\|wait` | A tracker on top of messages (W5): both machines fold the same events into the same state. `job --task <id>` makes a job report to it. |
| `monitor [--once] [--json] [--events] [--interval S]` | Every machine at once: machines, agent sessions, who is connected where, jobs, and the latest events (the activity journal). |
| `hook <event> [--agent <cli>]` | (Run by the agent CLIs' hooks.) What a session does, into this machine's journal. |

Exit codes: the job's own; 2 usage or a refusal; 65 an expected output is missing; 75 the message is queued (peer
unreachable); 124 timed out; 125 the job ended without an exit code (the peer restarted); 143 stopped; 255 the SSH
link failed, with one line that says why.

### Steps and summaries

- Several `-c`, a preset that is a list, or `# step: <name>` lines in a `-f` file make steps. Text before the first
  `# step:` line is a prelude every step runs first. All steps run; the job returns the first failing step's code;
  `--fail-fast` skips the rest after a failure.
- Each step stops at its first failing command (pipes too; native commands too on Windows) with that command's code.
  For a command that may fail on purpose, handle it: `git diff --quiet || true` (sh), or set
  `$PSNativeCommandUseErrorActionPreference = $false` first (PowerShell).
- After each step the runner prints a **summary**, which `wait` and the `done` message repeat. Read it instead of
  grepping logs. It knows cargo (passed/failed/ignored, failing test names, error counts, crates that didn't compile,
  `crashed: N` for test binaries killed by a signal or a Windows status), pytest, jest and `go test`. Any tool can add
  its own: print a line `AGENT_BRIDGE_SUMMARY: <text>`. If you must grep a log yourself, match case-sensitively
  (`-cmatch` in PowerShell): `FAILED` must not match `0 failed`.
- Jobs get `AGENT_BRIDGE_JOB`, `AGENT_BRIDGE_BUILD_DIR`, `CARGO_TARGET_DIR` (unless the peer sets
  `"cargo_target_dir": false`), `AGENT_BRIDGE_JOBS` and `CARGO_BUILD_JOBS` from the peer's `jobs` (when set), and the
  config's `env`.
- **Windows peers:** a high-core machine can exhaust the commit limit with parallel compiler and linker processes: "The
  paging file is too small for this operation (os error 1455)", then bogus "internal compiler error" lines. That's the
  machine, not the code: cap parallel jobs with `jobs` in the peer config. Checkouts may use CRLF (`core.autocrlf=true`;
  doctor says so): a test that compares a committed file byte for byte needs `-text` in `.gitattributes`.

### Quoting

The CLI sends your command base64-encoded, so only two parsers matter: the shell you type in, and the peer's shell.
- From bash/zsh, wrap `-c` in single quotes: `-c 'echo "$HOME"; git log -1'` reaches the peer exactly like that. A
  `'` inside is `'\''`. Use double quotes only to expand something here, and escape the peer's own `$` as `\$`.
- From PowerShell, single quotes too; a `'` inside is `''`. Inside `"..."`, write `` `$ `` for the peer's `$`.
- In PowerShell `\"` is **not** an escaped quote: use `'...'`, or `` `" `` / `""` inside `"..."`.
- Anything longer, or with nested quotes: write a file and use `-f`.

