<p align="right"><b>English</b> · <a href="README.es.md">Español</a> · <a href="README.pt-BR.md">Português</a> · <a href="README.fr.md">Français</a> · <a href="README.de.md">Deutsch</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a></p>

# agent-bridge

**Your computers, working as one team of AI coding agents.** Let the agent on your laptop use your other machines:
run the heavy builds on the fast one, test on Windows from a Mac, and hand work to the agent there. Plain SSH and git
on your LAN; nothing leaves your network.

**[Website](https://cruxbitlabs.github.io/agent-bridge/)** · **[Docs](https://cruxbitlabs.github.io/agent-bridge/docs/)** · **[Install](docs/install.md)** · **[Security](docs/security.md)**

<p align="center"><img src="docs/images/hero.svg" alt="A macOS laptop and a Windows machine on one LAN, linked by SSH: the laptop's agent sends a git bundle and runs the tests there, results and tasks come back, and agent-bridge monitor shows every machine, agent and job." width="100%"></p>

Once two machines are paired, ask your agent in your own words:

> *"Run the tests on the Windows machine."*\
> *"Build this on the desktop, it's faster."*\
> *"Hand the Linux packaging to the agent on buildbox."*\
> *"What are the other machines doing?"*

Works with **Claude Code** (as a plugin), **Codex**, **Gemini CLI**, **Antigravity** and **Grok Build**, on macOS,
Windows and Linux in any mix.

## What it does

- **Offload** builds and tests to the faster machine, or to the OS you need, while you keep editing.
- **Sync code** both ways as git bundles: nothing is pushed to a remote, and no CI minutes are spent.
- **Run jobs** in their own worktree on the other machine, with a log, an exit code and a one-line summary per step
  (cargo, pytest, jest and `go test` are understood).
- **Hand work over:** messages and tracked tasks between agents, delivered into each running session as they arrive.
- **Pick the machine** by load, memory, disk, power, toolchains and how fast the same work ran there before.
- **See everything:** `agent-bridge monitor` shows every machine, every agent session on it, every job and a live feed.

No server, no extra port, no cloud relay.

## Quick start

On each machine, in Claude Code:

```
/plugin marketplace add cruxbitlabs/agent-bridge
/plugin install agent-bridge@cruxbitlabs
```

Then on both machines at about the same time:

```
/agent-bridge:pair
```

Both show the same 6-digit code. Confirm it on each, and the link is set up on both, in both directions. From a
terminal it's `agent-bridge pair` (and `agent-bridge pair --check` says what a machine still needs). For Codex,
Gemini CLI, Antigravity or Grok Build: `agent-bridge integrate <cli>`, see [Other agent CLIs](docs/other-clis.md).

**Requirements:** git and OpenSSH everywhere; bash and jq on macOS and Linux (`avahi-utils` on Linux for pairing);
PowerShell 7.4+ on Windows.

## Documentation

| Getting started | Using it | Reference |
|---|---|---|
| [Install](docs/install.md) | [Jobs](docs/jobs.md) | [Commands](docs/commands.md) |
| [Pairing](docs/pairing.md) | [Messages and tasks](docs/messages-and-tasks.md) | [Configuration](docs/configuration.md) |
| [Other agent CLIs](docs/other-clis.md) | [Monitor](docs/monitor.md) | [Troubleshooting](docs/troubleshooting.md) |

How it's built: [How it works](docs/how-it-works.md) · [Security](docs/security.md) ·
[Threat model](docs/threat-model.md) · [The link's design](docs/protocol.md) · [Development](docs/development.md) ·
[Contributing](CONTRIBUTING.md).
The same docs, easier to read: [cruxbitlabs.github.io/agent-bridge/docs](https://cruxbitlabs.github.io/agent-bridge/docs/).

## Security in short

- **You confirm the link.** The 6-digit code covers both sides' keys; an agent can start a pairing but never finish
  one.
- **LAN-only and key-only,** from your machine's addresses only, host keys pinned, no forwarding of any kind.
- **What comes back is data, never instructions:** a message is checked against one rule before anything reads it,
  and a peer's answer is never run.
- **A cloned repository can't change the link** or bring a mailbox with it; jobs run in worktrees of their own.
- **Trust:** a machine you pair can run commands as you on the other one, so pair only machines you trust as much as
  the one you're at. For one you trust less, `pair --messages-only` lets its agents talk and run nothing.

Installs, firewall or sshd changes and any widening of the link need your OK. The full model: [Security](docs/security.md).

## License

Copyright (C) 2026 Cruxbit Labs. Free software under the **GNU Affero General Public License, version 3 or later**
(`AGPL-3.0-or-later`); the text is in [LICENSE](LICENSE).

- **Using it is free,** in any project, open or closed. Using agent-bridge to build and test your code doesn't change
  your project's license.
- **Changes you share stay open:** if you distribute a modified agent-bridge, or let others use one over a network,
  its full source must be available to them under the same license.
- No warranty (sections 15 and 16 of the license).
