# Installing agent-bridge

agent-bridge is a Claude Code plugin. Install it on every machine you want to pair: pairing runs on both sides.
After pairing, a machine that only *receives* work needs nothing but SSH, git and its shell to run jobs; a peer you
[set up by hand](pairing.md#setting-up-a-link-by-hand) needs no plugin at all.

## Requirements

| | macOS | Linux | Windows |
|---|---|---|---|
| Shell | bash 3.2+ (the system one is fine) | bash | PowerShell 7.4+ (`winget install Microsoft.PowerShell`), not Windows PowerShell 5.1 |
| Tools | git, OpenSSH, jq (`/usr/bin/jq` ships with macOS 15+; older: `brew install jq`) | git, OpenSSH, jq | git, the OpenSSH client (built in) |
| Finding machines (pairing) | built in (`dns-sd`) | `avahi-utils` (`apt install avahi-utils`, `dnf install avahi-tools`), or PowerShell 7 | built in (agent-bridge's own mDNS responder in PowerShell 7) |
| To be a peer | Remote Login (pairing turns it on) | an SSH server (`apt install openssh-server`), with `Include /etc/ssh/sshd_config.d/*.conf` in `sshd_config` (the default on Debian 11+, Ubuntu 20.04+, Fedora, Arch) | OpenSSH Server (the setup script installs it) |
| On the peer, for jobs | a clone of the project | a clone of the project | a clone of the project |

You don't have to check this list by hand: `agent-bridge pair --check` (below) does.

## 1. Install the plugin

The repository is a Claude Code plugin marketplace with one plugin. In Claude Code:

```
/plugin marketplace add cruxbitlabs/agent-bridge
/plugin install agent-bridge@cruxbitlabs
```

or from a shell: `claude plugin marketplace add cruxbitlabs/agent-bridge`, then
`claude plugin install agent-bridge@cruxbitlabs`. For a private fork, Claude Code clones it with your own git
credentials, so `git clone` of it has to work for you first.

From then on, inside Claude Code sessions, `agent-bridge` is on the PATH, the `/agent-bridge:*` slash commands are
there, and the `agent-bridge` skill tells Claude how to use it.

## 2. Put `agent-bridge` on your own shell's PATH (optional, recommended)

Claude Code keeps the plugin in a versioned folder (`~/.claude/plugins/cache/cruxbitlabs/agent-bridge/<version>/`)
that moves every time the plugin updates, so it isn't on your terminal's PATH. To run `agent-bridge pair` (or
anything else) in a terminal:

```
agent-bridge install-cli            # ask Claude to run it, or use the full path that `agent-bridge config` prints
agent-bridge install-cli --status   # what's there
agent-bridge install-cli --dry-run  # what it would do
agent-bridge install-cli --uninstall
```

| | macOS, Linux | Windows |
|---|---|---|
| The command | `~/.local/bin/agent-bridge` | `%LOCALAPPDATA%\agent-bridge\bin\agent-bridge.cmd`, plus `agent-bridge` for Git Bash; the folder is added to your user PATH |
| It runs the plugin from | `~/.local/share/agent-bridge/current`, a link to the plugin's folder | the folder named in `%LOCALAPPDATA%\agent-bridge\current.txt` |

The command is a small script, not a link to the plugin's files. Each time a Claude Code session starts, the plugin's
session hook points `current` at the folder that session runs from, so the command keeps working after an update
(until a session has started once with the new version, it runs the previous one). If `~/.local/bin` isn't on your
PATH, install-cli says so: add `export PATH="$HOME/.local/bin:$PATH"` to your shell's profile. On Windows the user
PATH is edited in the registry as it is, so entries like `%USERPROFILE%\bin` stay as they were; open a new terminal
afterwards.

If you'd rather not, you can always run the full path that `agent-bridge config` prints under `plugin:`
(`<plugin>/bin/agent-bridge`, or `pwsh -File <plugin>\bin\agent-bridge.ps1` on Windows).

## 3. Check the machine

```
agent-bridge pair --check
```

It reads, and changes nothing. One line per check: `ok`, `warn` (pairing deals with it, or it only matters
sometimes) or `needs the owner:` with what to do. For example, on a Mac that never had Remote Login on:

```
ok    jq: /usr/bin/jq
ok    OpenSSH: /usr/bin/ssh-keygen
ok    finding machines on the LAN: dns-sd
ok    this machine: laptop (macos, me@laptop.local, 192.0.2.10)
warn  no SSH host key yet: pair asks for the owner's password to make it first (ssh-keygen -A; it opens nothing)
warn  Remote Login is off: pairing turns it on once the code is confirmed (the owner's password), or turn it on in System Settings > General > Sharing
Ready to pair: run 'agent-bridge pair' here and on the other machine at about the same time.
```

and on a Windows machine without an SSH server, on a network marked Public:

```
needs the owner: the network 'Home' is Public, where Windows blocks mDNS and SSH: make it Private (Settings > Network & internet > Wi-Fi > Private network)
needs the owner: the SSH server, in an elevated PowerShell 7: & 'C:\...\setup\enable-ssh-windows.ps1' (it lets nobody in yet: pairing adds each peer); or pair --no-accept (this machine then only connects out)
Not ready to pair: 2 thing(s) above need the owner first.
```

Then [pair](pairing.md).

## What the plugin does by itself

Nothing touches the network or another machine until you pair. From the moment it's installed:

- **Hooks** (`hooks/hooks.json`, asynchronous: a session never waits for them) write each Claude Code session's
  state into this machine's [activity journal](monitor.md). Until the machine has a peer they keep only the state
  (working, waiting, idle); once paired, also each tool call's name with a short redacted detail and the first line
  of each prompt. `"activity": {"level": "off"}` in `~/.config/agent-bridge/peers.json` turns them off. One more
  hook runs at a session's start, before its first answer: it gives the session one line when unread messages from
  other machines wait in the project's mailbox (their count, never their text).
- **A monitor** (`monitors/monitors.json`) runs `agent-bridge watch --new --quiet` in each session, which delivers
  [messages and task events](messages-and-tasks.md) from other machines into the session as they arrive. Outside a
  git repository, with no peers, or with `"watch": {"auto": false}`, it stays silent.

## Updating

From `/plugin` in Claude Code (or let it update marketplace plugins by itself). Every machine should run the same
version: the two
sides of a pairing, of a job and of the mailbox talk to each other. Nothing compares the versions for you (the peer
side of a command always comes from the client that sends it), so a difference shows only in the mailbox, as a
message one side refuses. After an update, start one Claude Code session so `install-cli`'s command follows the new folder.

## Uninstalling

On each machine, in this order:

1. `agent-bridge unpair <peer>` for each peer (it removes the key, host-key pin, ssh config block, `authorized_keys`
   line and the peer's entry; run it on both machines of a pair).
2. `agent-bridge advertise --uninstall` if you installed the advertiser, and `agent-bridge fleet leave` if you joined
   a fleet.
3. `agent-bridge install-cli --uninstall`, and `agent-bridge integrate <cli> --uninstall` for each
   [other agent CLI](other-clis.md) you set up.
4. `/plugin uninstall agent-bridge@cruxbitlabs`.
5. If you want sshd back as it was: delete `/etc/ssh/sshd_config.d/010-agent-bridge.conf` and reload sshd
   (macOS, Linux); on Windows remove the `agent-bridge` block at the top of `%ProgramData%\ssh\sshd_config` and the
   `agent-bridge-ssh` and `agent-bridge-mdns` firewall rules (`Remove-NetFirewallRule -Name agent-bridge-ssh`).
   `~/.config/agent-bridge/` and `~/.cache/agent-bridge/` hold the config and caches.
