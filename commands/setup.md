---
description: Guided setup of an agent-bridge link between this machine and a peer (keys, sshd, host-key pin, config)
argument-hint: "[peer name]"
---

Link this machine with a peer. **First choice: pairing** (`/agent-bridge:pair $ARGUMENTS`, the skill's W0): both
machines run `agent-bridge pair`, the user confirms the same code on each, and everything below is done by itself.
Use it when both machines have the plugin (or PowerShell 7 / bash and the plugin files) and share a LAN where mDNS
works. Run `agent-bridge discover` first: if the other machine shows up when it runs `pair`, pair.

Pairing runs `agent-bridge pair` in a terminal on the other machine, or `/agent-bridge:pair` in Claude Code there. For
a terminal, each Claude Code session there has put `agent-bridge` on the shell's PATH (the user opens a new terminal
window); `agent-bridge install-cli --status` says whether it is. If it says `automatic: off`, the user turned it off:
offer `agent-bridge install-cli` and run it only with their OK. Otherwise, when it's missing, run `agent-bridge
install-cli` (it writes `~/.local/bin/agent-bridge` and, when needed, one line in the shell's profile, or
`%LOCALAPPDATA%\agent-bridge\bin` on Windows) and say what it wrote. The same here.

Otherwise (mDNS blocked, the peer has no plugin, or the user prefers it), walk the user through the manual steps
below. Use the agent-bridge skill and the plugin's `docs/pairing.md` ("Setting up a link by hand"; `agent-bridge config` shows the plugin's folder). Go one step at a time, show each command
before it runs, and wait for the user where a step happens on the other machine or needs their eyes. Never print,
copy or send a private key. Peer name: `$ARGUMENTS` (ask if empty: short, lowercase, e.g. `buildbox`, `linuxbox`).

1. **Facts.** Ask: the peer's OS (windows, macos, linux), its LAN name (mDNS, e.g. `buildbox.local`, or DNS) and
   address, the user name there, this project's repo path there (it must be a clone of the same repo), and this
   machine's LAN address(es) as the peer will see them (show `ifconfig`/`Get-NetIPAddress` output to help). If this
   machine moves between addresses (Wi-Fi and a cable, DHCP), the owner may allow a network instead (e.g.
   `192.0.2.0/24`): that is the owner's decision. Pick this machine's name (`self`) and the peer's name; the same names
   must be used on both machines.
2. **Key (here).** `ssh-keygen -t ed25519 -N '' -C 'agent-bridge <self> to <peer>' -f ~/.ssh/agent_bridge_<peer>_ed25519`
   (skip if it exists). Show the user the `.pub` line only.
3. **Peer side (the user runs it there, as admin).**
   - Windows: copy the plugin's `setup/enable-ssh-windows.ps1` to that machine and run in an elevated pwsh:
     `.\enable-ssh-windows.ps1 -SourceIPs <this machine's IPs or network> -PubKey '<the .pub line>'`.
   - macOS: `sudo setup/enable-ssh-macos.sh <this machine's IPs or network, comma-separated> <user> '<the .pub line>'`.
   - Linux: `sudo setup/enable-ssh-linux.sh <this machine's IPs or network, comma-separated> <user> '<the .pub line>'`.
   The script prints the user, addresses and a `HOST KEY` fingerprint. Ask the user to read the fingerprint to you
   from the peer's own screen.
4. **Pin the host key, only after the owner confirms it.** Run `ssh-keyscan -t ed25519 <name or ip>` here and show
   its fingerprint (`ssh-keygen -lf -` on that output). Only if it matches what the peer printed, append it to
   `~/.ssh/known_hosts` under the alias (replace the first field with `<alias>`), so a new address keeps the pin. If
   it doesn't match, stop: something else answers at that address.
5. **ssh config (here).** Add to `~/.ssh/config`:
   ```
   Host <alias>
     HostName <peer's mDNS/DNS name, or its address>
     HostKeyAlias <alias>
     User <user>
     IdentityFile ~/.ssh/agent_bridge_<peer>_ed25519
     IdentitiesOnly yes
     StrictHostKeyChecking yes
     ForwardAgent no
     ForwardX11 no
     ClearAllForwardings yes
   ```
6. **agent-bridge config (here).** Create or extend `~/.config/agent-bridge/peers.json` (see
   the plugin's `examples/peers.example.json`): `self`, and under `peers.<name>`: `ssh` (the alias), `os`,
   `repo` (or `repos` per project), `allowed_from` (this machine's IPs or network), and optionally `addresses` (the
   peer's addresses, tried when its name doesn't resolve), `build_dir`, `jobs` (a cap on parallel build jobs, for a
   Windows machine that runs out of commit memory), `require_pq` (only a post-quantum key exchange with it).
   Project-wide presets can go in the repo's `.agent-bridge.json`.
7. **Check.** `agent-bridge <peer> doctor`, and fix what it reports. If the peer's repo doesn't ignore
   `.claude/worktrees/`, suggest adding it to that repo's `.gitignore` (or its `.git/info/exclude`).
8. **The other direction (optional).** Only if the peer's agent should use this machine too: repeat steps 2 to 7
   from the peer, with the roles swapped. Done messages don't need it: this machine's `watch` takes them from the
   peer (a long poll), so the peer needs no key into this one.

Ask before installing anything, and never widen the link (more addresses, a wider network, forwarding, a password
login, a port open to everyone) without the user's explicit OK. The user runs the peer-side scripts; never change a
peer's firewall, `authorized_keys` or sshd over the link.
