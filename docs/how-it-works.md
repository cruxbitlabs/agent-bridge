# How it works

```
 this machine (the client)                       a peer (over SSH: key-only, LAN-only)
 ─────────────────────────                       ──────────────────────────────────────────
 agent-bridge buildbox sync tests      ── bundle ──▶  <repo>/.claude/worktrees/bridge-<me>-tests  (branch bridge/<me>/tests-wt)
 agent-bridge buildbox job tests -c …  ── script ─▶  runner (detached): steps, logs, exit codes, summaries
 agent-bridge buildbox fetch tests     ◀─ bundle ──  new commits come back as branch from-buildbox/tests
 agent-bridge buildbox msg any "…"     ◀── JSON ──▶  <repo>/.claude/agent-bridge/{inbox,outbox,tasks,…}
 agent-bridge monitor                  ◀── JSON ──   the peer's activity journal
```

No server, no extra port, no cloud relay: SSH with a key that only works from your machine's addresses, and git on
both sides.

## Client and peer

Every machine is both: a **client** when it starts work elsewhere, a **peer** when it runs work for another. The
client is `bin/agent-bridge` (bash 3.2+ and jq, on macOS and Linux) or `bin/agent-bridge.ps1` (PowerShell 7.4+, on
Windows); both take the same commands and options, and any client talks to any peer, in any mix of macOS, Linux and
Windows, and to several peers by name.

The peer side needs nothing installed beyond git, SSH and its shell. Each command sends one self-contained script
(the peer side lives in `lib/peer/posix.sh` and `lib/peer/windows.ps1`, plus the activity journal's functions),
base64-encoded on SSH's stdin, so no quoting layer can break it and nothing lands on a command line. On macOS and
Linux one SSH connection per peer is kept open for a minute and shared by every call (`ControlMaster`), so a
sync-job-fetch round is one handshake.

## Code: git bundles cut against what the peer has

`sync` sends a git bundle with only the commits the peer lacks: the peer first lists the commits it has (its view of
the remote's branches, its own main, the job's branches), and the bundle is cut against those. `fetch` does the same
the other way. Nothing is pushed to a remote and nothing depends on the peer reaching one, which matters because a
peer often can't fetch over SSH (git credential helpers and keychains can need the owner's desktop session).
`update-checkout` brings the peer owner's own checkout up to the remote's default branch the same way, fast-forward
only.

## Jobs: worktrees, detached runners

A job gets its own worktree and branch in the peer's clone (`.claude/worktrees/bridge-<origin>-<job>`) and its own
build folder, so jobs from different machines and the owner's checkout never interfere. The runner
(`lib/job/runner.sh`, `runner.ps1`) starts detached from the SSH session (on Windows through WMI, outside the
session), keeps the machine awake, runs each step with its own log and exit code, adds a one-line summary
(`lib/job/summary.awk`, `summary.ps1`) and a metrics line, honors `max_jobs` with a machine-wide queue, and posts a
done message when it's a background job. See [Jobs](jobs.md).

## Messages: a file mailbox

Each project has a mailbox in `<main checkout>/.claude/agent-bridge/`. Sending writes to `outbox/<peer>/`, and an
exchange (one SSH call) delivers that peer's queue and brings back its queue for this machine, deduplicated by id at
every step. Tasks are messages too: every change is an event both machines fold the same way, so they agree on a
task's state without a server. See [Messages and tasks](messages-and-tasks.md) and the
[protocol](../skills/agent-bridge/references/protocol.md).

## Finding machines: mDNS

Pairing and `advertise` announce services on the LAN with mDNS/DNS-SD: `_agent-bridge-pair._tcp` while pairing,
`_agent-bridge._tcp` while advertising, both pointing at the SSH port (no new port). The backend is macOS's
`dns-sd`, Linux's `avahi-publish`/`avahi-browse`, or agent-bridge's own small responder in PowerShell 7
(`lib/discovery/mdns.ps1`, used on Windows and anywhere pwsh is installed). TXT records carry only names, OS, user,
host name, addresses and public keys. Pairing itself is commit-then-reveal over those records; see
[Pairing](pairing.md#why-the-code).

## What's in the plugin

| Part | What it is |
|---|---|
| `bin/agent-bridge`, `bin/agent-bridge.ps1`, `bin/agent-bridge.cmd` | The client: every command. On Claude Code's PATH; `install-cli` puts a wrapper on yours. |
| `lib/peer/` | The peer side, sent over SSH for each command. |
| `lib/job/` | The job runner, step runner and summary parsers (sent with a job). |
| `lib/pair/`, `lib/discovery/` | Pairing, fleet keys, advertising, mDNS. |
| `lib/activity/` | The activity journal and the hooks that feed it. |
| `lib/integrate/` | `install-cli` and `integrate`. |
| `setup/` | The SSH server setup scripts (one per OS), run with administrator rights by pairing or by you. |
| `skills/agent-bridge/` | The skill: how an agent uses agent-bridge, its rules, and references loaded when needed. |
| `commands/` | The `/agent-bridge:*` slash commands, each a short guide for the agent. |
| `hooks/hooks.json` | Claude Code hooks for the activity journal (asynchronous). |
| `monitors/monitors.json` | Claude Code's monitor: `watch --new --quiet`, which delivers messages into the session. |

## Compared with Claude Code's Remote Control

Remote Control lets a person drive one Claude Code session from a phone or the web, through Anthropic's servers.
agent-bridge is for agents (and their owner) working across their own machines:

| | Remote Control | agent-bridge |
|---|---|---|
| Path | Through Anthropic's servers; the transcript is kept there while connected | LAN only, machine to machine over SSH; nothing leaves the LAN |
| Accounts | claude.ai Pro, Max, Team, Enterprise; not API keys, Bedrock, Vertex, Foundry, a gateway, ZDR or HIPAA | Any: it doesn't touch the model provider, and works with Codex, Gemini and Grok too |
| What it does | A person drives one session remotely | Agents hand work to each other: jobs on the other OS or the faster machine, code sync as git bundles, tracked tasks |
| What you see | That one session | Every machine, agent session, connection, job and event at once (`monitor`) |
| Wake-ups | Push notifications to a phone | Messages, tasks and done notices delivered into the running sessions |

They also combine: drive a session from your phone with Remote Control, and let that session use agent-bridge to run
the Windows checks on the build machine next to it.
