# agent-bridge

**Your computers, working as one team of AI agents.** Let the agent on your laptop use your other machines: run the
heavy builds on the fast one, test on Windows from a Mac, and hand work to the agent there. Nothing leaves your
network.

<p align="center"><img src="docs/images/hero.svg" alt="A macOS laptop and a Windows machine on one LAN, linked by SSH: the laptop's agent sends a git bundle and runs the tests there, results and tasks come back, and agent-bridge monitor shows every machine, agent and job." width="100%"></p>

Once two machines are paired, just ask Claude:

> *"Run the tests on the Windows machine."*\
> *"Build this on the desktop, it's faster."*\
> *"Hand the Linux packaging to the agent on buildbox."*\
> *"What are the other machines doing?"*

## What it does

A Claude Code plugin that lets the agents on two or more machines on your LAN (macOS, Windows or Linux, in any mix)
work together over plain SSH:

- **Offload** builds and tests to the faster machine, or to the OS you need (Windows checks from a macOS laptop, macOS
  checks from a Windows workstation), while you keep editing.
- **Sync code** both ways as git bundles: nothing is pushed to a remote, and no CI minutes are spent.
- **Run jobs** in their own worktree on the other machine, with a log, an exit code and a one-line summary per step
  (cargo, pytest, jest and `go test` are understood), in the foreground or the background.
- **Hand work over:** messages and tracked tasks between the agents, delivered into each running session as they
  arrive.
- **Pick the machine:** by load, memory, disk, power and how fast the same work ran there before.
- **Pair in a minute:** `agent-bridge pair` on two machines finds the other over mDNS, both show the same 6-digit
  code, and once you confirm it on each, everything is set up on both, in both directions.
- **See everything:** `agent-bridge monitor` shows every machine, every agent session on it (working, waiting for a
  permission prompt, idle), who uses which machine, every job, and a live feed.
- **Any agent CLI:** Claude Code as a plugin; Codex, Gemini and Grok Build through `agent-bridge integrate`.

No server, no extra port, no cloud relay: SSH with a key that only works from your machine's addresses, and git on
both sides.

## Quick start

On each machine you want to link:

```
/plugin marketplace add cruxbitlabs/agent-bridge
/plugin install agent-bridge@cruxbitlabs
```

Then, on both machines at about the same time, in Claude Code:

```
/agent-bridge:pair
```

or in a terminal (the first Claude Code session after installing puts `agent-bridge` there; open a new terminal
window):

```
agent-bridge pair --check     # what this machine still needs, if anything
agent-bridge pair             # compare the code with the other machine's, answer y on each
```

Inside a project, check the link and send work over:

```
agent-bridge buildbox doctor
agent-bridge buildbox sync tests
agent-bridge buildbox job tests -c 'cargo test --workspace'
agent-bridge buildbox done tests
```

Or ask Claude, in your own words (examples at the top).

**Requirements:** git and OpenSSH everywhere; bash and jq on macOS and Linux (`avahi-utils` on Linux for pairing);
PowerShell 7.4+ on Windows. `agent-bridge pair --check` tells you what's missing. Details in [Install](docs/install.md).

## Documentation

| | |
|---|---|
| [Install](docs/install.md) | Requirements, installing, `install-cli`, updating, uninstalling |
| [Pairing](docs/pairing.md) | Linking machines, what each prompt is, who is let in, fleets, setting up by hand |
| [Jobs](docs/jobs.md) | Syncing code, running steps, results, fetching back, cleaning up, choosing the machine |
| [Messages and tasks](docs/messages-and-tasks.md) | The mailbox between agents, tracked tasks, live delivery |
| [Monitor](docs/monitor.md) | Every machine, agent session and job at once; the activity journal |
| [Other agent CLIs](docs/other-clis.md) | Codex, Gemini, Grok Build |
| [Commands](docs/commands.md) | Every command, option and exit code; the slash commands |
| [Configuration](docs/configuration.md) | Config files, every key, environment variables |
| [Security](docs/security.md) | What protects the link, and what agents can and can't do |
| [Troubleshooting](docs/troubleshooting.md) | Messages you may see, and what to do |
| [How it works](docs/how-it-works.md) | The architecture; compared with Claude Code's Remote Control |
| [Threat model](docs/threat-model.md) | What it defends against, mapped to the OWASP agentic Top 10 |
| [The link's design](docs/protocol.md) | Why SSH, what was weighed against it, and the off-LAN path |
| [Development](docs/development.md) | The two implementations, tests, releasing |

## Security in short

Pairing is confirmed by you on both machines: the code covers both sides' keys, and an agent can start a pairing but
never finish one. The link is LAN-only and key-only, from your machine's addresses only, with host keys pinned and
no forwarding of any kind. A cloned repository can't change the link or bring a mailbox with it, jobs run in
worktrees of their own, and whatever comes back from another machine is data, never instructions: a message is
checked against one rule before anything reads it, and a peer's answer is never run. A machine you pair can run
commands as you on the other one, so pair only machines you trust as much as the one you're at; for one you trust
less, `pair --messages-only` lets its agents talk with yours and run nothing. Installs, firewall
or sshd changes and any widening of the link need your OK. The full model: [Security](docs/security.md).

## License

Copyright (C) 2026 Cruxbit Labs. agent-bridge is free software under the **GNU Affero General Public License,
version 3 or (at your option) any later version** (`AGPL-3.0-or-later`); the full text is in [LICENSE](LICENSE), and
every script carries an `SPDX-License-Identifier: AGPL-3.0-or-later` header.

- **Using it is free:** install the plugin and use it in any project, open or closed. Using agent-bridge to build and
  test your code doesn't change your project's license; your code stays yours.
- **Changes you share stay open:** if you distribute a modified version of agent-bridge, or let others use a modified
  version over a network, you must make its full source available to them under AGPL-3.0-or-later too.
- It comes with no warranty (see sections 15 and 16 of the license).
