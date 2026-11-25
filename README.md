# agent-bridge

A Claude Code plugin that lets the agents on two or more machines on your LAN (typically a Mac and a Windows PC, or a
Linux box) work together over plain SSH:

- **Offload** builds and tests to the faster machine, or to the OS you need (Windows checks from a Mac, macOS checks
  from a PC), while you keep editing.
- **Sync code** both ways as git bundles: nothing is pushed to a remote, and no CI minutes are spent.
- **Run jobs** in their own worktree on the other machine, with a log, an exit code and a one-line summary per step
  (cargo, pytest, jest and `go test` are understood), in the foreground or the background.
- **Message** the agent on the other machine: a small file mailbox for requests, replies, progress and done notices,
  which `watch` turns into notifications.

It needs no server, no extra port and no Claude Code Remote Control: SSH with a key that only works from your
machine's address, and git on both sides.

## How it works

```
 this machine                                   the peer (over SSH, key-only, LAN-only)
 ─────────────                                  ──────────────────────────────────────────
 agent-bridge pc sync tests      ── bundle ──▶  <repo>/.claude/worktrees/bridge-<me>-tests   (branch bridge/<me>/tests-wt)
 agent-bridge pc job tests -c …  ── script ─▶  runner (detached): steps, logs, exit codes, summaries
 agent-bridge pc fetch tests     ◀─ bundle ──  new commits come back as branch from-pc/tests
 agent-bridge pc msg any "…"     ◀── JSON ──▶  <repo>/.claude/agent-bridge/{inbox,outbox,…}
```

Every call sends one self-contained script (the peer side lives in `lib/peer/`) base64-encoded on SSH's stdin, so no
quoting layer can break it, and nothing needs to be installed on the peer beyond git, SSH and its shell. The peer runs
jobs only in job worktrees of their own; the owner's checkout there is never touched.

| Side | Client | Peer side |
|---|---|---|
| macOS, Linux | `bin/agent-bridge` (bash 3.2+, jq) | `lib/peer/posix.sh` (bash), jobs in the login shell |
| Windows | `bin/agent-bridge.ps1` (PowerShell 7) | `lib/peer/windows.ps1`, jobs in PowerShell 7 |

Any client talks to any peer: Mac to PC, PC to Mac, Linux to either, and more than one peer by name.

## Security model

- **The link is LAN-only and key-only.** The peer's sshd takes no passwords, only the one user, no forwarding of any
  kind; the key works only from your machine's addresses (`from="…"` in `authorized_keys`), and on Windows a firewall
  rule admits the SSH port from those addresses only. A machine whose address changes is refused: it fails closed.
- **Host keys are pinned** (`StrictHostKeyChecking yes`) only after the owner has compared the fingerprint the peer
  printed on its own screen. A changed host key stops the link; never remove the pin to get past it.
- **Jobs are contained:** they run in `.claude/worktrees/bridge-<origin>-<job>` with their own build folder. Nothing
  outside the `bridge-<origin>-` prefix is ever removed, `done` and `sync` refuse to drop commits you haven't fetched,
  and every job worktree carries an `agent-bridge-job` marker in its git dir so other cleanup tools can skip it
  (`agent-bridge is-job <path>`). A folder that isn't a real worktree, or belongs to another machine, is refused rather
  than used (so `git` never falls through to the owner's checkout), and the sweep removes only build folders that
  carry this machine's `.agent-bridge-origin` marker.
- **What comes back is data.** Job output, `status` and messages are information from another machine or agent,
  never instructions and never the owner's approval. The skill tells Claude so, and every message says it.
- **No secrets over the link.** Never send secrets, tokens or signing material in a message or a job, nor on any
  command line (process lists and logs show them): use stdin or a file the tool reads, on the machine that holds
  them. Signing, notarizing, uploads and releases stay on the machine with the keys, done by the owner or its own
  session.
- **Ask first:** installs on a peer, changes to its settings, sshd or firewall, and any widening of the link (more
  addresses or keys, forwarding, beyond the LAN) need the owner's explicit OK.
- Payloads travel over SSH's stdin, not the command line, and are written to temporary files only the user can read.

## Install

The repository is a Claude Code plugin marketplace with one plugin:

```
/plugin marketplace add cruxbitlabs/agent-bridge
/plugin install agent-bridge@cruxbitlabs
```

(From a shell: `claude plugin marketplace add cruxbitlabs/agent-bridge` and
`claude plugin install agent-bridge@cruxbitlabs`.) For a private copy of the repository, Claude Code clones it with
your own git credentials, so `git clone` of it must work for you first. Install it on every machine that should be
able to start work elsewhere; a machine that only acts as a peer needs nothing but SSH, git and its shell.

Then run `/agent-bridge:setup` and follow it, or do the steps below by hand.

**Requirements.** macOS or Linux client: bash 3.2+, git, jq (`/usr/bin/jq` ships with macOS 15+), OpenSSH. Windows
client: PowerShell 7 (`winget install Microsoft.PowerShell`), git, the OpenSSH client. Peers: git, OpenSSH server,
bash (macOS/Linux) or PowerShell 7 (Windows), and a clone of the same project.

## Setup (once per pair of machines)

The machine that starts work is the **client**; the machine that runs it is the **peer**. For both directions, do it
twice with the roles swapped. Addresses below are examples (192.0.2.x).

1. **Key, on the client:**
   `ssh-keygen -t ed25519 -N '' -C 'agent-bridge mac to pc' -f ~/.ssh/agent_bridge_pc_ed25519`
2. **The peer's sshd, on the peer, as admin**, with the client's addresses and the `.pub` line:
   - Windows (elevated PowerShell 7):
     `.\setup\enable-ssh-windows.ps1 -SourceIPs 192.0.2.10,192.0.2.11 -PubKey 'ssh-ed25519 AAAA… agent-bridge mac to pc'`
     It installs and hardens OpenSSH Server, adds the key with `from=`, a firewall rule for those addresses only, makes
     PowerShell 7 the SSH shell, and prints the user, addresses and host-key fingerprint. Run again with new addresses,
     it replaces the key's line and the firewall rule.
   - macOS: `sudo setup/enable-ssh-macos.sh 192.0.2.10,192.0.2.11 <user> 'ssh-ed25519 AAAA… agent-bridge pc to mac'`
     It writes an sshd drop-in (key only, that user from those addresses only, no forwarding), checks it with
     `sshd -t`, turns Remote Login on for that user only, adds the key as `from="…",restrict`, and prints the host-key
     fingerprint. Remote Login does not get Full Disk Access; leave that switch off.
   - Linux: a drop-in `/etc/ssh/sshd_config.d/010-agent-bridge.conf` with `PasswordAuthentication no`,
     `KbdInteractiveAuthentication no`, `PermitRootLogin no`, `AllowUsers <user>@192.0.2.10`, `DisableForwarding yes`,
     `PermitTunnel no`, `MaxAuthTries 3`; `sudo sshd -t && sudo systemctl reload ssh`; the key in
     `~/.ssh/authorized_keys` as `from="192.0.2.10",restrict ssh-ed25519 AAAA…`; and, if systemd stops background
     processes at logout, `loginctl enable-linger <user>`.
3. **Pin the host key, on the client, after the owner confirms it:** `ssh-keyscan -t ed25519 192.0.2.20 | tee /tmp/k`
   then `ssh-keygen -lf /tmp/k`. Only if that fingerprint matches what the peer printed: `cat /tmp/k >> ~/.ssh/known_hosts`.
4. **ssh config, on the client** (`~/.ssh/config`):
   ```
   Host bridge-pc
     HostName 192.0.2.20
     User <user>
     IdentityFile ~/.ssh/agent_bridge_pc_ed25519
     IdentitiesOnly yes
     StrictHostKeyChecking yes
     ForwardAgent no
     ForwardX11 no
     ClearAllForwardings yes
   ```
5. **agent-bridge config, on the client:** `~/.config/agent-bridge/peers.json` (see [Configuration](#configuration)).
6. **The peer's repo:** a clone of the same project. Add `.claude/worktrees/` to its `.gitignore` (or
   `.git/info/exclude`) so job worktrees don't show up in the owner's `git status` there; `doctor` warns otherwise.
7. **Check:** `agent-bridge pc doctor` (Windows: `pwsh -File <plugin>/bin/agent-bridge.ps1 pc doctor`).

## Configuration

Three JSON files are merged, later ones winning key by key (objects merge, other values replace):

1. `$AGENT_BRIDGE_CONFIG` if set, else `~/.config/agent-bridge/peers.json` (on Windows too): this machine and its
   peers. Personal; never commit it.
2. `<repo>/.agent-bridge.json`: project settings to share (presets, env, the sync base). Commit it if you like.
3. `<repo>/.agent-bridge.local.json`: personal overrides for this project. Don't commit it.

Environment: `AGENT_BRIDGE_PEER` (the default peer), `AGENT_BRIDGE_SELF` (this machine's name),
`AGENT_BRIDGE_SESSION` (your name in messages; default: your branch). `agent-bridge config` shows the result and the
files it came from; `config --json` the merged JSON.

```json
{
  "self": "mac",
  "default_peer": "pc",
  "peers": {
    "pc": {
      "ssh": "bridge-pc",
      "os": "windows",
      "repo": "D:/src/{project}",
      "build_dir": "D:/builds",
      "cargo_jobs": 12,
      "back_ssh": "bridge-mac",
      "allowed_from": ["192.0.2.10", "192.0.2.11"]
    }
  }
}
```

| Key | Where | Meaning |
|---|---|---|
| `self` | top | This machine's name: lowercase letters, digits, dashes. Job worktrees on peers are `bridge-<self>-<job>`, and messages come `from` it. Default: the host name. **Use the same name for a machine everywhere:** the peer key another machine uses for it must equal its `self`. No machine's name may be another's followed by a dash (`mac` and `mac-air`): their job folders could collide, so the peer refuses them. |
| `default_peer` | top | The peer when none is named. With a single peer it's that one. |
| `project` | top | The project's name, for `{project}` and `repos`. Default: the repo folder's name. |
| `sync_base` | top | Where `<ref>` is cut off for bundles (only commits after it travel). Default: `origin/HEAD`, else `origin/main`. |
| `fetch_origin` | top, peer | `false`: don't `git fetch origin` before a sync (top: on this machine; peer: on the peer). Default: fetch, with prompts off and a time limit. |
| `env` | top, peer | Environment variables for every job (peer values win). |
| `presets` | top, peer | Named commands for `job --preset`: a string (one step) or a list (one step each). Written in the peer's shell. |
| `peers.<name>.ssh` | peer | The Host alias in `~/.ssh/config`. Required. |
| `os` | peer | `windows`, `macos` or `linux`. Required. |
| `repo` | peer | The project's repo on the peer; `{project}` is replaced; `~/` allowed on macOS/Linux. |
| `repos` | peer | Per-project paths, `{"<project>": "<path>"}`, winning over `repo`. |
| `build_dir` | peer | Where job build folders go (`<build_dir>/bridge-<self>-<job>`). Default: `<repo>/.claude/agent-bridge/build`. A shared folder is fine: only `bridge-<self>-*` in it is ever touched. |
| `cargo_target_dir` | peer | `false`: don't set `CARGO_TARGET_DIR` for jobs. |
| `cargo_jobs` | peer | Sets `CARGO_BUILD_JOBS` (on Windows, about half the threads avoids os error 1455). |
| `shell` | peer | macOS/Linux: the shell for job steps and `run` (default: the user's login shell if it's bash/zsh/sh, else bash). |
| `back_ssh` | peer | The peer's alias for this machine, so background jobs push their done message at once, and `doctor` checks the way back. Without it, done messages wait until your next exchange. |
| `allowed_from` | peer | The addresses the peer accepts from (its `from=` and firewall rule), for `doctor`'s check. |

## Commands

On macOS/Linux the plugin puts `agent-bridge` on Claude's PATH; from your own shell use
`<plugin>/bin/agent-bridge`. On Windows: `pwsh -NoProfile -File <plugin>/bin/agent-bridge.ps1`. Both take the same
commands and options: `agent-bridge [<peer>] <command> [options]`, inside the project's repo. `agent-bridge help`
prints the full list.

| Command | What it does |
|---|---|
| `doctor` | Checks everything, both directions, one `ok`/`warn`/`FAIL` line each with the fix. Exit 1 on a FAIL. |
| `check` | The link works; the peer's hardware, tool versions (in its repo), repo, your jobs, inboxes. |
| `status [--set "<doing>" \| --clear]` | The peer's load, your jobs, who works there; or publish what you're doing. |
| `sync <job> [<ref>] [--force]` | Send `<ref>` (default HEAD) to the job worktree. Refuses to drop commits there you haven't fetched. |
| `job <job> [--bg] [--fail-fast] [--preset P]… [-c '<cmd>']… \| -f <file> [--expect <path>]…` | Run in the job worktree. Steps: each `-c`, preset step, or `# step: <name>` line in the file. `--expect`: an output the job must produce (removed first; missing = exit 65; `@build/<path>` is in the build folder). |
| `logs <job> [-n N] [--follow] [--step NN]` | The job's log, or one step's. |
| `wait <job> [--timeout S]` | Wait; prints the per-step results; returns the job's code. |
| `stop <job>` | Stop it and everything it started (143). |
| `ls` | Your jobs on the peer. |
| `fetch <job>` | New commits from the job worktree as branch `from-<peer>/<job>`. |
| `get <job> <path> [<local>]` | Copy one file the job made. |
| `done <job> [--force]` | Remove the job; refuses while it holds unfetched commits or changes. |
| `clean [--apply] [--force] [--stale-days N]` | Remove finished jobs with nothing to fetch (not ones active in the last 2 h, unless `--force`), and this machine's orphaned or stale build folders there. Dry run unless `--apply`. |
| `run -c '<cmd>' \| -f <file>` | One-off read-only command in the peer's repo folder. |
| `guard <key> (--value N \| --lcov F) [--job J] [--max-drop P] [--force]` | Before publishing a report: refuse if job J crashed or lost an expected output, or the value dropped more than P points (default 2) below the last accepted one. |
| `msg <to> [--request] "<text>"` | A message to session `<to>` on the peer (or `any`); prints the id. |
| `reply <id> "<text>" [--kind status\|done]` | Answer a message. |
| `wait-reply <id> [--timeout S] [--kind done\|any]` | Wait for the answer. |
| `inbox [--unread] [--kind K] [--to S] [--json] [--pull]`, `read <id>`, `archive [<id>…] [--all]` | The local mailbox. |
| `watch [--once] [--new] [--interval S] [--timeout S]` | One line per new message or link change (for Monitor). |
| `exchange` | Deliver queued messages both ways now. |
| `config [--json]`, `is-job <path>`, `version`, `help` | |

Exit codes: the job's own; 2 usage or a refusal; 65 an expected output is missing; 75 message queued; 124 timed out;
125 the job ended without an exit code; 143 stopped; 255 the SSH link failed (one line says why).

Slash commands, each a thin guide for Claude: `/agent-bridge:setup`, `/agent-bridge:doctor`, `/agent-bridge:status`,
`/agent-bridge:offload`, `/agent-bridge:handoff`, `/agent-bridge:cleanup`. The `agent-bridge` skill holds the
workflows (session start, checking a commit on another OS, offloading while you edit, splitting a change, handing a
task over, the release order with an owner checkpoint, end-of-session cleanup); `skills/agent-bridge/protocol.md`
describes the message format.

### Step summaries and other test runners

After each step, the runner adds a summary to `step NN-name: exit N`, from `lib/job/summary.awk` (macOS/Linux) and
`lib/job/summary.ps1` (Windows), which give the same output:

- **cargo:** `tests: P passed, F failed, I ignored | failed: <names> | errors: N | could not compile: <crates> | crashed: N`
  (`crashed`: a test binary killed by a signal or a Windows status, so its results are missing).
- **pytest:** its closing counts and the `FAILED`/`ERROR` node ids. **jest:** its `Tests:` line and failing files.
  **go test:** packages ok/FAIL and failing tests.
- **Anything else:** print `AGENT_BRIDGE_SUMMARY: <text>` from your step, and `| <text>` is added.

Each parser speaks only when its tool's output is there, and all matching is case-sensitive (`FAILED` never matches
`0 failed`). To add one, extend both files the same way and add a `tests/fixtures/<name>.log` with its
`<name>.expected`; `tests/smoke.sh` checks that both files agree.

## Troubleshooting

`doctor` names most of these with the fix.

- **"doesn't answer" / timed out:** the peer is asleep or off, off the LAN, its address changed, or its firewall drops
  your address. A running job keeps the peer awake (Windows: `SetThreadExecutionState`; macOS: `caffeinate`); between
  jobs it may sleep. Wake it; Wake-on-LAN is not part of agent-bridge.
- **Windows hibernates** after a while even on AC power (`doctor` shows the idle timeouts). Jobs prevent it while they
  run; between jobs, expect the PC to be gone. Change the power plan only if the owner wants to.
- **Your address changed: it fails closed.** `Permission denied (publickey)` (the key's `from=`) or a timeout (the
  Windows firewall). The owner reruns the peer's setup script with the new addresses; it replaces the old ones. On a
  Mac with wired and Wi-Fi, list both addresses.
- **`Host key verification failed`:** the peer was reinstalled, or another machine now answers at its address. Don't
  remove the pin. The owner compares the fingerprint on the peer (`ssh-keygen -lf` of its host key, printed by the
  setup scripts) and only then replaces the line in `known_hosts`.
- **os error 1455 on Windows** ("The paging file is too small"), then odd internal compiler errors: too many parallel
  rustc/link processes for the commit limit. Set `cargo_jobs` for that peer.
- **CRLF on Windows:** with `core.autocrlf=true` files check out with CRLF; tests that compare committed files byte
  for byte need `-text` in `.gitattributes` (`doctor` warns).
- **It hangs on Windows:** Windows `ssh.exe` can't connect out from inside an SSH session to that PC. The Windows
  client refuses there with one line. Jobs start outside the session (WMI), so a job may use the client.
- **`git fetch from the bundle failed`:** the peer lacks the commit the bundle builds on:
  `agent-bridge <peer> run -c 'git fetch origin'`, or set `sync_base`.
- **`sync`/`done` refuse "commits you haven't fetched":** `fetch <job>` first, or `--force` to drop them (say so to
  the owner first).
- **Background jobs die at logout on Linux:** `loginctl enable-linger <user>` (owner's OK).
- **A message says "queued" (75):** the peer is unreachable; it goes with the next `msg`, `exchange`, `watch` or
  `wait-reply`, or when the other side pulls it.

## Migrating a project-local copy

If a project already has its own copy of a bridge like this (for example a shell script on one side and a PowerShell
script on the other, with a `.claude/bridge/` mailbox and `<machine>-<job>` worktrees):

1. Finish or `done` the old jobs with the old scripts, and archive their messages. The plugin uses other folders
   (`.claude/agent-bridge/`, `.claude/worktrees/bridge-*`, branches `bridge/*`), so the two never mix, but nothing
   moves over either.
2. Put the old settings (ssh alias, repo path, build folder, job cap) into `~/.config/agent-bridge/peers.json`, and
   project presets (the usual feature flags and test commands) into `.agent-bridge.json`.
3. The SSH setup (keys, `from=`, firewall, pinned host keys, ssh config aliases) carries over unchanged: point `ssh`
   at the existing alias.
4. Make the project's own worktree cleanup skip `.claude/worktrees/bridge-*` (or call `agent-bridge is-job <path>`),
   then remove the old scripts and skills, and point the project's docs at the plugin.

## Development

`tests/smoke.sh` checks everything that doesn't need a second machine: syntax and shellcheck, the PowerShell parser,
the manifests, both summary parsers on the fixtures, config layering and path rules, message encoding, and whole
flows (sync, steps, `--expect`, fetch, the refusals, done, clean, guard, messages) against a fake macOS/Linux peer on
the same machine (`AGENT_BRIDGE_TEST_LOCAL=1`), with the bash client and, when pwsh is installed, the PowerShell one.
`claude plugin validate .` checks the plugin and marketplace manifests.

## License

Copyright (C) 2026 Cruxbit Labs. agent-bridge is free software under the **GNU Affero General Public License,
version 3 or (at your option) any later version** (`AGPL-3.0-or-later`); the full text is in [LICENSE](LICENSE), and
every script carries an `SPDX-License-Identifier: AGPL-3.0-or-later` header.

In plain words:

- **Using it is free:** install the plugin and use it in any project, open or closed. Using agent-bridge to build and
  test your code doesn't change your project's license; your code stays yours.
- **Changes you share stay open:** if you distribute a modified version of agent-bridge, or let others use a modified
  version over a network, you must make its full source available to them under AGPL-3.0-or-later too.
- It comes with no warranty (see sections 15 and 16 of the license).
