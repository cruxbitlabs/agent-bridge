# Seeing every machine and agent: monitor

`agent-bridge monitor` shows, at once, every paired machine, every agent session on each (Claude Code, Codex,
Gemini, Grok), which machines are using which, every job, and a live feed of what happened. Sitting at the Windows
machine you see what the Mac's agent did there, and the other way round. In Claude Code, `/agent-bridge:monitor`
summarizes it.

```
  ⇄ Monitor  14:02:11 · refreshes every 5s · q to quit

  Machines
  ✓ laptop    macOS    idle   CPU 12%   memory 22.9 of 32 GB  (this one)
  ✓ buildbox  Windows  busy   CPU 64%   memory 43 of 64 GB · 2 jobs running

  Agents
  ! needs you  codex     app (main)                      on buildbox · 1m ago
      Waiting for Codex needs your approval
  ● working    claude    app (feat-login)                on laptop · now
      Task        Fix the login redirect
      Right now   editing src/auth.rs

  Jobs
  ● running    tests                 laptop → buildbox · step 02-cargo-test of 3 · 4m ago

  Recent activity
    14:01  laptop    claude    made 3 edits
    14:02  buildbox  laptop    sent code: 3f2a9c1b7d0e
    14:02  buildbox  job       tests: started 01-lint,02-cargo-test,03-doc
    14:02  laptop    claude    ran cargo build -p core
```

| Section | What it shows |
|---|---|
| Machines | Each machine: OS, idle or busy, CPU, memory in use, battery, its jobs; a machine that doesn't answer, and why. |
| Agents | Each agent session: its state (`needs you`: it waits for a permission prompt or its owner, at that machine; `working`; `idle`), CLI, project and branch, what it was asked, and what it does now. Those that need you come first. |
| Jobs | Jobs running or ended in the last hour, from every machine to every machine: step, result, how long ago. |
| In use by another machine | Shown when there is one: which machine used which in the last minutes, and for what. |
| Recent activity | The latest events, newest last; the same thing several times in a row is one line with a count. |

Piped (a script, an agent), it prints the same facts as plain lines, under `MACHINES`, `AGENTS`, `CONNECTED`, `JOBS` and
`FEED`.

```
agent-bridge monitor                 # redrawn every 5 s; q quits
agent-bridge monitor buildbox        # this machine and one peer
agent-bridge monitor --once          # one look
agent-bridge monitor --json          # the whole model, for a program
agent-bridge monitor --events        # one line per new event, for Claude's Monitor tool or a script
```

`--events` lines look like
`event ts=1795511729 machine=buildbox src=peer kind=op name="run" origin=laptop session=feat-login detail="cargo --version"`,
plus `link down: <peer>: <reason>` and `link up: <peer>` when a peer goes away or comes back. It works outside a
repository.

## The activity journal

Each machine keeps one activity journal for all its projects, `~/.local/state/agent-bridge/activity/` (on Windows
`%LOCALAPPDATA%\agent-bridge\activity\`): a week of it, 20 MB a day at most, readable by you only. `monitor` reads
this machine's journal and each peer's (one SSH call per peer, sharing one connection with the bash client). Three things
write to it:

- **The agent sessions on that machine**, through the plugin's hooks (other CLIs get theirs from
  [integrate](other-clis.md)): each session's state, each tool call's name and a short detail (the file, the first
  line of a command, a URL's host), and the first line of each prompt.
- **The peer side, for what other machines do there over the link:** each `sync`, `job`, `run`, `stop`, `done`,
  `update-checkout`, `clean`... with the machine and session it came from, the project, a short detail and how it
  ended. Looking around (`ping`, `status`, `logs`, the mailbox) only marks that machine as connected. This is always
  kept.
- **The job runner:** each job's queue, steps (exit code, summary) and end, for jobs from every machine and project.
  Always kept.

## What's kept of agent sessions

`"activity": {"level": "..."}` in `~/.config/agent-bridge/peers.json`:

| Level | Kept |
|---|---|
| `off` | nothing (the hooks exit at once) |
| `sessions` | each session's state only |
| `tools` | and each tool call: its name and a short detail |
| `prompts` | and the first line of each prompt |

Default: `prompts` once this machine has a peer, and `sessions` before (there's nobody to show the rest to). Every
detail and prompt line is redacted first: passwords, tokens and keys of the usual shapes, credentials in URLs, long
opaque strings. The hooks run asynchronously, so a session never waits for them, and they never print anything. (One more hook,
at a session's start and not in the background, gives the session a single line when unread messages wait in the
project's mailbox: their count, never their text. It keeps nothing.)
