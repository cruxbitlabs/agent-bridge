# agent-bridge

A Claude Code plugin that lets the agents on two or more machines on your LAN (macOS, Windows or Linux, in any mix)
work together over plain SSH:

- **Offload** builds and tests to the faster machine, or to the OS you need (Windows checks from a macOS laptop, macOS
  checks from a Windows workstation), while you keep editing.
- **Sync code** both ways as git bundles: nothing is pushed to a remote, and no CI minutes are spent.
- **Run jobs** in their own worktree on the other machine, with a log, an exit code and a one-line summary per step
  (cargo, pytest, jest and `go test` are understood), in the foreground or the background.
- **Message** the agent on the other machine: a small file mailbox for requests, replies, progress and done notices,
  which `watch` turns into notifications.
- **Pick the machine** for a job: `pick` weighs every peer's load, memory, disk, power and how fast the same preset
  ran there before; `agent-bridge auto job ...` sends it there, and a peer's `max_jobs` queues the rest. `top` and
  `status --json` show load, power, heat, GPU and the busiest processes.
- **Find and pair** machines on the LAN: `agent-bridge pair` on two machines finds the other over mDNS, both show the
  same 6-digit code, and once the owner confirms it on each, the keys, host-key pins, ssh config and peer entries are
  written on both, in both directions. `ping` and `peers` show who's up.
- **See what every machine and agent is doing:** `agent-bridge monitor` shows each machine, each agent session on it
  (working, waiting for a permission prompt, idle; what it last did and was asked), which machines use which, every
  job, and a live feed. At the Windows machine you see what the Mac's agent did there, and the other way round.
- **Live, in the session:** the plugin's monitor delivers messages, task events and done notices from the other
  machines into each running Claude Code session as they arrive.
- **Any agent CLI:** Claude Code as a plugin; Codex, Gemini (Antigravity, Gemini CLI) and Grok Build through
  `agent-bridge integrate <cli>` (the skill, the commands as skills, the activity hooks).

It needs no server, no extra port, no cloud relay and no Claude Code Remote Control: SSH with a key that only works
from your machine's address, and git on both sides.

## How it works

```
 this machine                                   the peer (over SSH, key-only, LAN-only)
 ─────────────                                  ──────────────────────────────────────────
 agent-bridge buildbox sync tests      ── bundle ──▶  <repo>/.claude/worktrees/bridge-<me>-tests   (branch bridge/<me>/tests-wt)
 agent-bridge buildbox job tests -c …  ── script ─▶  runner (detached): steps, logs, exit codes, summaries
 agent-bridge buildbox fetch tests     ◀─ bundle ──  new commits come back as branch from-buildbox/tests
 agent-bridge buildbox msg any "…"     ◀── JSON ──▶  <repo>/.claude/agent-bridge/{inbox,outbox,…}
```

Every call sends one self-contained script (the peer side lives in `lib/peer/`) base64-encoded on SSH's stdin, so no
quoting layer can break it, and nothing needs to be installed on the peer beyond git, SSH and its shell. The peer runs
jobs only in job worktrees of their own; the owner's checkout there is never touched, except by `update-checkout` (a
fast-forward only, only when it's clean).

| Side | Client | Peer side |
|---|---|---|
| macOS, Linux | `bin/agent-bridge` (bash 3.2+, jq) | `lib/peer/posix.sh` (bash), jobs in the login shell |
| Windows | `bin/agent-bridge.ps1` (PowerShell 7) | `lib/peer/windows.ps1`, jobs in PowerShell 7 |

Any client talks to any peer (macOS, Windows and Linux in either direction), and to more than one peer by name.

Bundles carry only what the peer lacks: the peer lists the commits it has (its view of the remote's branches, its
own main and the job's branches) and the bundle is cut against those. A peer often can't fetch from the remote over
SSH (git credential helpers and keychains can need the owner's desktop session), so nothing depends on it; and
`update-checkout` brings the peer owner's own checkout up to the remote's default branch the same way.

## Security model

- **Pairing is confirmed by the owner, on both machines.** `pair` announces each machine over mDNS (only while it
  runs), and each side commits to its keys and a random nonce before either reveals the nonce, so nothing on the
  network can make the two codes match by trying. The 6-digit code covers both sides' names, users, addresses, host
  keys and client keys: when both screens show the same code, each has the other's real keys. That replaces reading
  a fingerprint aloud; nothing is written before the owner's yes, and a wrong code (or a timeout) writes nothing. An
  agent may start a pairing (`pair --bg`), but only the owner can finish it: `pair --confirm` takes no code itself;
  it asks a person, at this terminal or in a dialog on this machine's desktop, for the code the *other* machine
  shows, and refuses when there is neither. `--network` takes LAN ranges only (private, VPN or documentation
  ranges, /16 or narrower).
- **A cloned repository can't change the link.** `<repo>/.agent-bridge.json` may set only what a project shares
  (`presets`, `env`, `default_peer`, `default_branch`, `fetch_origin`, `project`, and `presets`/`env` of peers you
  already have);
  anything else in it (an ssh alias, a repo path, this machine's name, the way back) is ignored with one warning.
  `<repo>/.agent-bridge.local.json` counts as yours only while git doesn't track it. ssh aliases are checked before
  any ssh or scp runs, and never reach them as options.
- **A peer speaks only for itself.** A message that arrives must say it comes from the machine that delivered it, and
  be for this machine; anything else (a peer speaking for a third machine, say) is kept in
  `.claude/agent-bridge/rejected/` with the reason in `rejected.log`, and never read or folded into a task.
- **A fleet key is a standing yes.** `agent-bridge fleet init` makes a random 256-bit key; the owner types it into
  `agent-bridge fleet join` on each machine (never a chat, a message or a command line; it is kept in
  `~/.config/agent-bridge/fleet.key`, readable by the user only). Machines holding the same key prove it to each
  other with an HMAC over the whole pairing exchange and pair without the code; only a hash of the key (its id) is
  announced, so it can't be guessed from the network. With `fleet accept on` and `advertise` running, a machine
  answers a member's `pair --fleet` by itself (zero-touch joins), letting it in from `--network` (which its sshd must
  already allow: a background service can't run sudo). Every such pairing goes to `~/.cache/agent-bridge/fleet.log`.
  Anyone with the key can join, so treat it like a password: `fleet init --force` replaces it everywhere.
- **What goes on the LAN, and when.** While `pair` runs (5 minutes at most): the machine's agent-bridge name, OS,
  user, mDNS host name, LAN addresses and public keys. With `advertise --install` (opt-in, the owner's decision): the
  name, OS, host name, addresses and the SSH host key, so paired peers find it after an address change. Never a
  project, path, token or private key. A peer found at a new address is used only when it announces the host key
  that is already pinned, and ssh checks the pin regardless.
- **The link is LAN-only and key-only.** The peer's sshd takes no passwords, only the one user, no forwarding of any
  kind; the key works only from your machine's addresses (`from="…"` in `authorized_keys`), and on Windows a firewall
  rule admits the SSH port from those addresses only. An address outside those lists is refused: it fails closed.
  The lists can hold networks (`192.0.2.0/24`) as well as addresses, so a client that moves between Wi-Fi, a cable and
  DHCP leases keeps working; how wide they are is the owner's decision.
- **Host keys are pinned** (`StrictHostKeyChecking yes`) only after the owner has compared the fingerprint the peer
  printed on its own screen. A changed host key stops the link; never remove the pin to get past it. Pin it under the
  ssh alias (`HostKeyAlias`), not an address: the peer can then move to a new address and keep its pin, while a
  different machine at that name or address still fails it.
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
  addresses or keys, a wider network, forwarding, beyond the LAN) need the owner's explicit OK. The setup scripts
  support networks, but the owner runs them; an agent never changes a firewall, `authorized_keys` or sshd on a peer
  over the link (Claude Code's own safety checks refuse it too). `pair` writes `authorized_keys` and asks for the
  owner's password (sudo in a terminal; in an agent session, the system's own password dialog on macOS or a Linux
  desktop, a UAC prompt on Windows) to let the peer through sshd and the firewall only on the machine it runs on,
  after the owner confirmed the code there. Before the code, the only such request is for a machine with no SSH host
  keys yet (`ssh-keygen -A`, which opens nothing); fleet joins answered by `advertise` never ask.
- Payloads travel over SSH's stdin, not the command line, and are written to temporary files only the user can read.

## Install

The repository is a Claude Code plugin marketplace with one plugin:

```
/plugin marketplace add cruxbitlabs/agent-bridge
/plugin install agent-bridge@cruxbitlabs
```

(From a shell: `claude plugin marketplace add cruxbitlabs/agent-bridge` and
`claude plugin install agent-bridge@cruxbitlabs`.) For a private copy of the repository, Claude Code clones it with
your own git credentials, so `git clone` of it must work for you first. Install it on every machine you pair (`pair`
runs on both). Once paired, a machine that only acts as a peer needs nothing but SSH, git and its shell at run time,
and a peer set up by hand (below) needs no plugin at all.

Then run `/agent-bridge:setup` and follow it, or do the steps below by hand. Inside Claude Code the plugin's
`agent-bridge` is on the PATH; for your own terminal (pairing runs there, on both machines), `agent-bridge
install-cli` puts it on your shell's PATH: `~/.local/bin/agent-bridge`, or `%LOCALAPPDATA%\agent-bridge\bin` on
Windows (added to your user PATH). It keeps working when Claude Code updates the plugin and moves its folder: the
plugin's session hook keeps it pointed at the new one. Ask Claude to run it, or run it once with the full path
`agent-bridge config` prints (`plugin:`).

**Requirements.** macOS or Linux client: bash 3.2+, git, jq (`/usr/bin/jq` ships with macOS 15+), OpenSSH; for
pairing on Linux, avahi-utils (`apt install avahi-utils`, `dnf install avahi-tools`) or PowerShell 7. Windows client:
PowerShell 7.4+ (`winget install Microsoft.PowerShell`), git, the OpenSSH client. Peers: git, OpenSSH server, bash
(macOS/Linux) or PowerShell 7.4+ (Windows), and a clone of the same project. `agent-bridge pair --check` says what a
machine still needs before it can pair (read-only), with what to do about each.

## Pair two machines (recommended)

On each machine, at about the same time, in any folder:

```
agent-bridge pair --check    # what this machine still needs, if anything (read-only)
agent-bridge pair            # (agent-bridge install-cli first, for a terminal; or /agent-bridge:pair in Claude Code)
```

Each finds the other on the LAN (name it, `agent-bridge pair buildbox`, when more than two are pairing), and both
print the same code, the other's address and host-key fingerprint. Answer `y` on each if the codes match. Then each
side, on its own machine only:

- makes a key for the other (`~/.ssh/agent_bridge_<peer>_ed25519`), pins the other's host key as `bridge-<peer>` in
  `known_hosts`, adds a `Host bridge-<peer>` block (key only, strict host-key checking, no forwarding) to
  `~/.ssh/config`, and adds the peer to `~/.config/agent-bridge/peers.json` (with `back_ssh`, both directions);
- lets the other's key in from the other's addresses (`from="…",restrict` in `authorized_keys`), and has sshd allow
  them: `setup/enable-ssh-<os>.sh --add` under sudo on macOS and Linux (from an agent session: the system's password
  dialog), `setup/enable-ssh-windows.ps1 -Add` through a UAC prompt on Windows (which also turns the firewall rule on for those addresses only). `--network 192.0.2.0/24`
  lets the peer in from a whole network instead (for a client that moves between Wi-Fi and a cable; the owner's
  call), and the confirm prompt or dialog offers the same for the other machine's /24 ("Pair: all of …"), only to
  the owner. `--no-accept` pairs a machine that only connects out. Each side announces the addresses of its LAN
  interfaces only (no VPN tunnels, container or VM bridges); for a peer reached over a VPN, set
  `AGENT_BRIDGE_MY_IPS` or pass `--network` on the other side;
- pings the other over the new link.

The project's repo on the peer is found by itself the first time a project uses it (a clone holding the project's
first commit, in the usual source folders), and kept in `peers.json`; `agent-bridge <peer> locate-repo` lists the
candidates when there are several. Then, inside a project: `agent-bridge <peer> doctor`.

From an agent session (no terminal for the prompt): `agent-bridge pair --bg`, then `agent-bridge pair --status`
shows where it is, and `agent-bridge pair --confirm` opens a dialog on this machine where the owner types the code the
other machine shows (in a terminal, it asks there instead).
`agent-bridge unpair <peer>` removes what pairing wrote on that machine (run it on both).

**A fleet of machines.** Instead of a code per pair, give every machine the same fleet key once: `agent-bridge
fleet init` on one (it prints the key), `agent-bridge fleet join` on the others (it asks for it). Pairing between
two holders then needs no code. For zero-touch joins, on the machines that should accept newcomers:
`agent-bridge fleet accept on --network 192.0.2.0/24` (sshd there must allow that network:
`sudo setup/enable-ssh-<os>.sh --add 192.0.2.0/24 <user>`) and `agent-bridge advertise --install`; a new machine
then runs `agent-bridge fleet join` and `agent-bridge pair --fleet`. `fleet status` shows the fleet, whether joins
are accepted, and the last entries of `fleet.log`.

To keep finding each other after an address change, `agent-bridge advertise --install` on a machine announces it
on the LAN from then on (a launchd agent, a systemd user unit, or a logon entry on Windows; `--uninstall` stops it);
`agent-bridge discover` lists what's there.

## Setup by hand (once per pair of machines)

The machine that starts work is the **client**; the machine that runs it is the **peer**. For both directions, do it
twice with the roles swapped. Names and addresses below are examples: the client is `laptop`, the peer `buildbox`
(`buildbox.local` on mDNS), addresses are 192.0.2.x.

1. **Key, on the client:**
   `ssh-keygen -t ed25519 -N '' -C 'agent-bridge laptop to buildbox' -f ~/.ssh/agent_bridge_buildbox_ed25519`
2. **The peer's sshd, on the peer, as admin**, with the client's addresses (or its network, e.g. `192.0.2.0/24`, if
   the client moves between addresses) and the `.pub` line:
   - Windows (elevated PowerShell 7):
     `.\setup\enable-ssh-windows.ps1 -SourceIPs 192.0.2.10,192.0.2.11 -PubKey 'ssh-ed25519 AAAA… agent-bridge laptop to buildbox'`
     It installs and hardens OpenSSH Server, adds the key with `from=`, a firewall rule for those addresses only, makes
     PowerShell 7 the SSH shell, and prints the user, addresses and host-key fingerprint. Run again with new addresses,
     it replaces the key's line and the firewall rule.
   - macOS: `sudo setup/enable-ssh-macos.sh 192.0.2.10,192.0.2.11 <user> 'ssh-ed25519 AAAA… agent-bridge laptop to buildbox'`
     It writes an sshd drop-in with a `Match` block for that user from those addresses (key only, no forwarding;
     other users and addresses keep the server's settings), checks it with `sshd -t`, turns Remote Login on (adding
     the user to its "only these users" list when that list is in use), adds the key as `from="…",restrict`, and
     prints the host-key fingerprint. Remote Login does not get Full Disk Access; leave that switch off.
   - Linux: `sudo setup/enable-ssh-linux.sh 192.0.2.10,192.0.2.11 <user> 'ssh-ed25519 AAAA… agent-bridge laptop to buildbox'`
     It writes the same kind of drop-in (`/etc/ssh/sshd_config.d/010-agent-bridge.conf`; if the server already limits
     logins with `AllowUsers`, it adds the user there too), checks it with `sshd -t`, reloads sshd and adds the key as
     `from="…",restrict`. If systemd stops background processes at logout,
     `loginctl enable-linger <user>`.
3. **Pin the host key, on the client, after the owner confirms it:** `ssh-keyscan -t ed25519 buildbox.local | tee /tmp/k`
   then `ssh-keygen -lf /tmp/k`. Only if that fingerprint matches what the peer printed, add it under the alias:
   `sed 's/^[^ ]*/bridge-buildbox/' /tmp/k >> ~/.ssh/known_hosts`.
4. **ssh config, on the client** (`~/.ssh/config`). `HostName` is the peer's mDNS or DNS name (or a fixed address);
   `HostKeyAlias` keeps the pin under the alias, so a new address doesn't break it:
   ```
   Host bridge-buildbox
     HostName buildbox.local
     HostKeyAlias bridge-buildbox
     User <user>
     IdentityFile ~/.ssh/agent_bridge_buildbox_ed25519
     IdentitiesOnly yes
     StrictHostKeyChecking yes
     ForwardAgent no
     ForwardX11 no
     ClearAllForwardings yes
   ```
5. **agent-bridge config, on the client:** `~/.config/agent-bridge/peers.json` (see [Configuration](#configuration)).
6. **The peer's repo:** a clone of the same project. Add `.claude/worktrees/` to its `.gitignore` (or
   `.git/info/exclude`) so job worktrees don't show up in the owner's `git status` there; `doctor` warns otherwise.
7. **Check:** `agent-bridge buildbox doctor` (in Claude Code, or in a terminal after `agent-bridge install-cli`).

## Configuration

Three JSON files are merged, later ones winning key by key (objects merge, other values replace):

1. `$AGENT_BRIDGE_CONFIG` if set, else `~/.config/agent-bridge/peers.json` (on Windows too): this machine and its
   peers. Personal; never commit it.
2. `<repo>/.agent-bridge.json`: project settings to share. Commit it if you like. It may set only `presets`, `env`,
   `default_peer`, `default_branch`, `fetch_origin`, `project`, and `presets`/`env` under peers that the first file
   already has:
   a cloned repository is not trusted with this machine's link. Other keys are ignored, with a warning.
3. `<repo>/.agent-bridge.local.json`: personal overrides for this project, anything the first file can hold. Read only
   while git doesn't track it (a committed one is ignored, with a warning).

Environment: `AGENT_BRIDGE_PEER` (the default peer), `AGENT_BRIDGE_SELF` (this machine's name),
`AGENT_BRIDGE_SESSION` (your name in messages; default: your branch). `agent-bridge config` shows the result and the
files it came from; `config --json` the merged JSON.

```json
{
  "self": "laptop",
  "default_peer": "buildbox",
  "peers": {
    "buildbox": {
      "ssh": "bridge-buildbox",
      "os": "windows",
      "name": "buildbox.local",
      "addresses": ["192.0.2.20", "192.0.2.21"],
      "repo": "C:/src/{project}",
      "build_dir": "C:/builds",
      "jobs": 8,
      "back_ssh": "bridge-laptop",
      "allowed_from": ["192.0.2.0/24"]
    }
  }
}
```

| Key | Where | Meaning |
|---|---|---|
| `self` | top | This machine's name: lowercase letters, digits, dashes. Job worktrees on peers are `bridge-<self>-<job>`, and messages come `from` it. Default: the host name. **Use the same name for a machine everywhere:** the peer key another machine uses for it must equal its `self`. No machine's name may be another's followed by a dash (`build` and `build-2`): their job folders could collide, so the peer refuses them. |
| `default_peer` | top | The peer when none is named. With a single peer it's that one. |
| `project` | top | The project's name, for `{project}` and `repos`. Default: the repo folder's name. |
| `default_branch` | top | The remote's branch `update-checkout` brings the peer to. Default: `origin/HEAD`, else `main`, else `master`. |
| `fetch_origin` | top, peer | `false`: don't `git fetch origin` (top: on this machine, before `update-checkout`; peer: on the peer, before a sync). Default: try, with prompts off and a time limit; nothing depends on it working. |
| `env` | top, peer | Environment variables for every job (peer values win). |
| `presets` | top, peer | Named commands for `job --preset`: a string (one step) or a list (one step each). Written in the peer's shell. |
| `peers.<name>.ssh` | peer | The Host alias in `~/.ssh/config`. Required. |
| `name` | peer | The peer's mDNS or DNS name (`buildbox.local`), used instead of the ssh config's `HostName`. Optional: putting the name in the ssh config works the same. |
| `addresses` | peer | Addresses to try, in order, when the name doesn't resolve (after the last address that worked, which is kept in `~/.cache/agent-bridge/<peer>.addr`, on Windows `%LOCALAPPDATA%\agent-bridge\<peer>.addr`). Pin the host key under the alias (`HostKeyAlias`) or these fail the host-key check. |
| `os` | peer | `windows`, `macos` or `linux`. Required. |
| `repo` | peer | The project's repo on the peer; `{project}` is replaced; `~/` allowed on macOS/Linux. |
| `repos` | peer | Per-project paths, `{"<project>": "<path>"}`, winning over `repo`. |
| `build_dir` | peer | Where job build folders go (`<build_dir>/bridge-<self>-<job>`). Default: `<repo>/.claude/agent-bridge/build`. A shared folder is fine: only `bridge-<self>-*` in it is ever touched. |
| `cargo_target_dir` | peer | `false`: don't set `CARGO_TARGET_DIR` for jobs. |
| `max_jobs` | peer | How many jobs may run on the peer at once, from every project and machine: more wait as `queued` (`ls`), and `pick` skips a full peer. Not set: no cap. |
| `weight` | peer | The owner's preference in `pick` (each point is worth 10 score points; negative to avoid a peer). |
| `jobs` | peer | A cap on parallel build jobs: jobs get `AGENT_BRIDGE_JOBS` (use it in your own commands, e.g. `make -j$AGENT_BRIDGE_JOBS`) and `CARGO_BUILD_JOBS`. Not set by default. (`cargo_jobs` is read as an older name for it.) |
| `shell` | peer | macOS/Linux: the shell for job steps and `run` (default: the user's login shell if it's bash/zsh/sh, else bash). |
| `back_ssh` | peer | The peer's alias for this machine, so background jobs push their done message at once, and `doctor` checks the way back. Without it, done messages wait until your next exchange. |
| `allowed_from` | peer | The addresses or networks (`192.0.2.0/24`) the peer accepts from (its `from=` and firewall rule), for `doctor`'s check. |
| `fleet.accept` | top (user file) | `true`: while `advertise` runs, answer a fleet member's `pair --fleet` by itself. Set with `agent-bridge fleet accept on\|off`. |
| `fleet.network` | top (user file) | Where fleet joiners are let in from (`from=`), e.g. `192.0.2.0/24`; sshd must allow it. Without it, the joiner's own addresses. |
| `activity.level` | top (user file) | What the activity journal keeps of agent sessions (the hooks): `off`, `sessions` (state only), `tools` (and each tool call: its name and a short, redacted detail), `prompts` (and the first line of each prompt, redacted; the default once this machine has a peer: before, `sessions`). What other machines do here over the link and jobs' steps are always kept. |
| `watch.auto` | top | `false`: the plugin's monitor (`watch --quiet`) stays silent in this project. |

## Commands

Inside Claude Code the plugin puts `agent-bridge` on the PATH; `agent-bridge install-cli` puts it on your own
shell's (on Windows, as `agent-bridge.cmd`, which runs `bin/agent-bridge.ps1` in PowerShell 7). Both clients take the
same commands and options: `agent-bridge [<peer>] <command> [options]`, inside the project's repo. `agent-bridge help`
prints the full list.

| Command | What it does |
|---|---|
| `discover [--seconds N] [--json]` | Machines running agent-bridge on the LAN: pairing now, or advertising; whether each is paired here, and whether its host key is still the pinned one. |
| `pair --check` | What this machine still needs before it can pair, one `ok`/`warn`/`needs the owner:` line each (read-only). `pair --bg` runs it first and refuses to start when the owner must act. |
| `pair [<peer>] [--network CIDR] [--no-accept] [--timeout S]` | Pair with a machine running `pair` at the same time (see [Pair two machines](#pair-two-machines-recommended)). `--bg`, `--status`, `--confirm` (asks the owner for the other machine's code, in a dialog or this terminal), `--cancel` for agent sessions. |
| `unpair <peer> [--yes]` | Remove what pairing wrote on this machine for `<peer>`. |
| `advertise --install \| --uninstall \| --status` | Announce this machine on the LAN from now on (opt-in), so paired peers find it at a new address. |
| `fleet init \| join \| show \| status \| leave \| accept on\|off [--network CIDR]` | The fleet key: machines that hold it pair without the code; `accept on` (with `advertise` running) answers joins by itself. |
| `pair --fleet` | Pair with every fleet member that accepts joins and isn't paired here yet. |
| `ping [--all]` | The peer answers: round trip, OS, load, cores, uptime, clock skew. Works outside a repo. |
| `peers [--json]` | Every configured peer at once (up, or down and why), plus unpaired machines seen on the LAN. Exit 1 when one is down. |
| `locate-repo [--save <path>]` | Find this project's clone on the peer (the same first commit). A peer without `repo` gets it found and saved the first time it's used. |
| `doctor` | Checks everything, both directions, one `ok`/`warn`/`FAIL` line each with the fix. Exit 1 on a FAIL. |
| `check` | The link works; the peer's hardware, tool versions (in its repo), repo, your jobs, inboxes. |
| `status [--set "<doing>" \| --clear] [--json]` | The peer's load (CPU, load averages, memory, disks, AC or battery, throttling, GPU, top processes, `max_jobs` slots in use), your jobs, who works there; or publish what you're doing. |
| `top [--once] [--interval S]` | Every peer's load at a glance, refreshed (for Monitor). |
| `pick [--preset P]… [--os O] [--need-ram GB] [--need-disk GB] [--allow-battery] [--agent] [--json]` | The best peer right now, with one reason line per peer: it must answer, run that OS, be on AC power, have the RAM and disk, not be heavy or at its `max_jobs`; then idle cores, free RAM, its jobs, how fast the preset ran there before (`~/.cache/agent-bridge/history.jsonl`) and its `weight` decide. Exit 1 when none fits. |
| `auto <command> <job> …` | `auto` as the peer: `pick` chooses (with the job's presets), and the job's later `wait`, `logs`, `fetch`, `done`… find that peer again by the job's name. `auto task new` prefers a peer where an agent is at work. |
| `sync <job> [<ref>] [--force]` | Send `<ref>` (default HEAD) to the job worktree, as a bundle of only what the peer lacks (none when it has `<ref>`). Refuses to drop commits there you haven't fetched. |
| `update-checkout [--dry-run]` | Bring the peer owner's own checkout up to the remote's default branch: this machine fetches, sends what the peer lacks and moves the peer's `origin/<branch>` forward (never back), then fast-forwards its `<branch>` only when that branch is checked out with no uncommitted changes to tracked files. Otherwise it says what's in the way and changes nothing else. `--dry-run` only reports. |
| `job <job> [--bg] [--fail-fast] [--preset P]… [-c '<cmd>']… \| -f <file> [--expect <path>]… [--task T]` | Run in the job worktree; `--task` makes it report to that task. Steps: each `-c`, preset step, or `# step: <name>` line in the file. `--expect`: an output the job must produce (removed first; missing = exit 65; `@build/<path>` is in the build folder). |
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
| `msg <to> [--request] "<text>"` | A message to session `<to>` on the peer (or `any`); prints the id. `--priority low\|normal\|high\|urgent`, `--due <ISO>`, `--data '<JSON>'`, `--attach <file>` (256 KB in all), `--thread <id>`; `--all` sends it to every peer. |
| `reply <id> "<text>" [--kind status\|done]` | Answer a message. |
| `wait-reply <id> [--timeout S] [--kind done\|any]` | Wait for the answer. |
| `inbox [--unread] [--kind K] [--to S] [--thread ID] [--json] [--pull]`, `read <id> [--out <dir>]`, `archive [<id>…] [--all]` | The local mailbox. Reading a request sends a read receipt; `--out` saves its attachments (each checked). |
| `watch [--once] [--new] [--interval S] [--timeout S]` | One line per new message, task event or link change (for Monitor). |
| `task new "<title>" [--to S] [-d "<details>"] [--parent T] [--after T,...] [--job J] [--branch B]` | A task for the peer's agent (prints its id). |
| `task accept\|decline\|start\|block\|done\|fail\|cancel\|note <task> ["<text>"]`, `task progress <task> <pct>`, `task reassign <task> --to S` | Move it along: only the assignee's machine works it, only the creator's cancels it; both sides check. |
| `task ls [--mine\|--theirs] [--state S] [--all] [--json]`, `task show <task>`, `task wait <task>` | The board, one task's timeline, or wait for it to finish (0 done, 1 failed/declined/cancelled, 124 timeout). |
| `exchange` | Deliver queued messages both ways now. |
| `monitor [<peer>] [--once] [--json] [--events] [--interval S]` | Every machine at once (see [Monitor](#monitor-every-machine-and-agent)): MACHINES, AGENTS, CONNECTED, JOBS, FEED, redrawn every 5 s (`q` quits); `--once`, `--json` for one look, `--events` one line per event (for Monitor). Works outside a repo. |
| `integrate <codex\|antigravity\|gemini\|grok> [--dry-run\|--uninstall]`, `integrate --status` | Make agent-bridge usable from another agent CLI (see [Other agent CLIs](#other-agent-clis-codex-gemini-grok)). |
| `hook <event> [--agent <cli>]` | Run by the agent CLIs' hooks: what a session does, into this machine's activity journal. |
| `install-cli [--dry-run\|--uninstall\|--status]` | Put `agent-bridge` on your shell's PATH (see [Install](#install)); it follows the plugin when Claude Code updates it. |
| `config [--json]`, `is-job <path>`, `version`, `help` | `config` also shows the plugin's folder. |

Exit codes: the job's own; 2 usage or a refusal; 65 an expected output is missing; 75 message queued; 124 timed out;
125 the job ended without an exit code; 143 stopped; 255 the SSH link failed (one line says why).

Slash commands, each a thin guide for the agent: `/agent-bridge:setup`, `/agent-bridge:pair`, `/agent-bridge:doctor`,
`/agent-bridge:peers`, `/agent-bridge:status`, `/agent-bridge:monitor`, `/agent-bridge:offload`, `/agent-bridge:handoff`
(and `/agent-bridge:inbox`, the receiving side), `/agent-bridge:tasks`, `/agent-bridge:cleanup`. The read-only ones
pre-approve their own `agent-bridge` commands. The `agent-bridge` skill holds the everyday workflows and the rules,
and loads the rest only when needed: `references/commands.md` (every command), `references/workflows.md` (pairing,
another OS, splitting a change, the release order with an owner checkpoint, end-of-session cleanup),
`references/troubleshooting.md` and `references/protocol.md` (the message format).

### Monitor: every machine and agent

Each machine keeps one activity journal for all its projects (`~/.local/state/agent-bridge/activity/`, on Windows
`%LOCALAPPDATA%\agent-bridge\activity\`; a week of it, 20 MB a day at most). Three things write to it:

- **The agent sessions there**, through the plugin's hooks (`hooks/hooks.json`, all asynchronous, so a session never
  waits on them; other CLIs get theirs from `integrate`): each session's state (`working`, `waiting` for a permission
  prompt, `idle`, `ended`), each tool call's name and a short detail (the file, the first line of a command, a URL's
  host), and the first line of each prompt. Everything is redacted first (passwords, tokens and keys of the usual
  shapes, credentials in URLs, long opaque strings); `activity.level` keeps less. Until the machine has a peer, only
  the sessions' state is kept.
- **The peer side**, for what other machines do there over the link: each `sync`, `job`, `run`, `stop`, `done`,
  `update-checkout`, `clean`... with the machine and session it came from, the project, a short detail and how it
  ended. Looking around (`ping`, `status`, `logs`, the mailbox) only marks that machine as connected.
- **The job runner**: each job's queue, steps (exit code, summary) and end, for jobs from every machine and project.

`agent-bridge monitor` reads this machine's journal and every peer's (one SSH call each, multiplexed on
macOS/Linux) and draws:

```
agent-bridge monitor  14:02:11   every 5s, q quits
MACHINES
  laptop         macos   idle   cpu 12%  ram 9.1/32.0 GB  (this machine)
  buildbox       windows busy   cpu 64%  ram 21.0/64.0 GB  jobs 2
AGENTS
  laptop/claude          feat-login@app                 working Edit: src/auth.rs  8s  "Fix the login redirect"
  buildbox/codex         main@app                       waiting Codex needs your approval  1m
CONNECTED
  buildbox <- laptop/feat-login  job_start  4s ago  (app)
JOBS
  laptop -> buildbox  tests (app)  running  02-cargo-test of 3  4m
FEED
  14:02:07  buildbox     laptop/feat-login ->         sync 3f2a9c1b7d0e
  14:02:09  buildbox     job tests from laptop        started 01-lint,02-cargo-test,03-doc
  14:02:10  laptop       claude feat-login            Bash: cargo build -p core
```

`--events` prints one line per new event (`event ts=... machine=... src=peer kind=op name="run" ... detail="..."`)
and `link down`/`link up`, for Claude's Monitor tool or a script; `--json` is the whole model.

## Other agent CLIs (Codex, Gemini, Grok)

The CLI is plain bash and PowerShell, and the skill is an [Agent Skills](https://agentskills.io) folder, so any agent
that can run a shell command can use agent-bridge. On each machine, for each CLI you use there:

```
agent-bridge integrate codex          # also: antigravity, gemini (Gemini CLI), grok; --dry-run shows what it would do
agent-bridge integrate --status
agent-bridge integrate codex --uninstall
```

It puts `agent-bridge` on PATH (`install-cli`: `~/.local/bin/agent-bridge`; on Windows
`%LOCALAPPDATA%\agent-bridge\bin`, added to your user PATH), links the skill into that CLI's skills folder (Codex `~/.agents/skills`, Antigravity
`~/.gemini/config/skills`, Gemini CLI `~/.gemini/skills`, Grok `~/.grok/skills`; copied on Windows), turns each slash
command into a skill that runs only when asked by name (`agent-bridge-offload`, `agent-bridge-handoff`, ...; for Gemini
CLI, TOML commands `/agent-bridge:<name>`), and adds the activity hooks where the CLI's hook format is known: Codex
(`~/.codex/hooks.json`; trust them in `/hooks`), Gemini CLI (`~/.gemini/settings.json`), Grok
(`~/.grok/hooks/agent-bridge.json`; `/hooks-trust`). JSON files are merged, with a backup once. Antigravity gets no
hooks yet (its hook format isn't settled), so its own tool calls don't reach the monitor, though what it does on peers
does. Each CLI's hook payload (Claude Code's, Codex's, Gemini's, Grok's and Antigravity's shapes) is read into the same
journal lines, so the monitor shows `agent=codex` next to `agent=claude`.

- **Codex**'s default sandbox has no network, so `ssh` can't run inside it: let agent-bridge run outside the sandbox
  when Codex asks, or allow network access in its config. That's the owner's choice.
- **Grok Build** also reads Claude Code plugins and marketplaces as they are.
- Messages and tasks work the same between any two agents: a task from Claude Code on the laptop can be taken by
  Codex on the build machine.

## Compared with Claude Code's Remote Control

Remote Control lets a person drive one Claude Code session from a phone or the web, through Anthropic's servers.
agent-bridge is for agents (and their owner) working across their own machines:

| | Remote Control | agent-bridge |
|---|---|---|
| Path | Through Anthropic's servers; the transcript is kept there while connected | LAN only, machine to machine over SSH; nothing leaves the LAN |
| Accounts | claude.ai Pro, Max, Team, Enterprise; not API keys, Bedrock, Vertex, Foundry, a gateway, ZDR or HIPAA | Any: it doesn't touch the model provider, and works with Codex, Gemini and Grok too |
| What it does | A person drives one session remotely | Agents hand work to each other: jobs on the other OS or the faster machine, code sync as git bundles, tracked tasks |
| What you see | That one session | Every machine, agent session, connection, job and event at once (`monitor`) |
| Wake-ups | Push notifications to a phone | Messages, tasks and done notices delivered into the running sessions (the plugin's monitor) |

They also combine: drive a session from your phone with Remote Control, and let that session use agent-bridge to run
the Windows checks on the build machine next to it.

### Step summaries and other test runners

After each step, the runner adds a summary to `step NN-name: exit N`, from `lib/job/summary.awk` (macOS/Linux) and
`lib/job/summary.ps1` (Windows), which give the same output:

- **cargo:** `tests: P passed, F failed, I ignored | failed: <names> | errors: N | could not compile: <crates> | crashed: N`
  (`crashed`: a test binary killed by a signal or a Windows status, so its results are missing).
- **pytest:** its closing counts and the `FAILED`/`ERROR` node ids. **jest:** its `Tests:` line and failing files.
  **go test:** packages ok/FAIL and failing tests.
- **Anything else:** print `AGENT_BRIDGE_SUMMARY: <text>` from your step, and `| <text>` is added.

After each step, a `metrics NN-name: duration_s=… peak_cpu=… min_ram_free_gb=…` line follows (from the runner's
samples of the machine every 5 s, in the job's `metrics.tsv`); `wait` and the done message show it, and this machine
keeps each finished job's duration per peer and preset for `pick`.

Each parser speaks only when its tool's output is there, and all matching is case-sensitive (`FAILED` never matches
`0 failed`). To add one, extend both files the same way and add a `tests/fixtures/<name>.log` with its
`<name>.expected`; `tests/smoke.sh` checks that both files agree.

## Troubleshooting

`doctor` names most of these with the fix.

- **`pair` doesn't see the other machine:** both must run it within the same 5 minutes, on the same LAN segment, with
  mDNS allowed (UDP 5353; on Windows the network must be Private, or the firewall drops it). `agent-bridge discover`
  shows what this machine sees. Linux needs `avahi-utils` (or PowerShell 7).
- **"the code entered isn't this machine's" / the codes differ:** stop. Something else answered, or one side restarted;
  run `pair` again on both. Nothing was written on a side that refused.
- **"doesn't answer" / timed out:** the peer is asleep or off, off the LAN, or its firewall drops your address. A
  running job keeps the peer awake (Windows: `SetThreadExecutionState`; macOS: `caffeinate`); between jobs it may sleep.
  Wake it; Wake-on-LAN is not part of agent-bridge.
- **Windows hibernates** after a while even on AC power (`doctor` shows the idle timeouts). Jobs prevent it while they
  run; between jobs, expect that machine to be gone. Change the power plan only if the owner wants to.
- **The peer moved to a new address:** with a name (mDNS `buildbox.local`, or DNS) in `HostName` or `name`, the link
  follows it. If the name doesn't resolve, the last address that worked, then the address the peer announces on the
  LAN (when it runs `advertise`, and only with the pinned host key), then `addresses` are tried (one line says so). With the host key pinned under the alias (`HostKeyAlias`), the pin holds at any address; without it, a
  new address fails the host-key check (fails closed; `doctor` warns).
- **Your address is outside what the peer accepts: it fails closed.** `Permission denied (publickey)` (the key's
  `from=`) or a timeout (the Windows firewall). The owner reruns the peer's setup script with the new addresses, or
  with the network (`192.0.2.0/24`) if this machine moves between Wi-Fi, a cable and DHCP leases; it replaces the old
  ones. Never change a peer's allow lists from an agent session.
- **`Host key verification failed`:** the peer was reinstalled, or another machine now answers at its address. Don't
  remove the pin. The owner compares the fingerprint on the peer (`ssh-keygen -lf` of its host key, printed by the
  setup scripts) and only then replaces the line in `known_hosts`.
- **os error 1455 on Windows** ("The paging file is too small"), then odd internal compiler errors: a high-core
  machine can exhaust the commit limit with parallel compiler and linker processes. Cap parallel jobs with `jobs` in
  the peer config.
- **CRLF on Windows:** with `core.autocrlf=true` files check out with CRLF; tests that compare committed files byte
  for byte need `-text` in `.gitattributes` (`doctor` warns).
- **It hangs on Windows:** Windows `ssh.exe` can't connect out from inside an SSH session to that machine. The Windows
  client refuses there with one line. Jobs start outside the session (WMI), so a job may use the client.
- **`git fetch from the bundle failed`:** the peer lost a commit it listed while the bundle was on its way (a branch
  deleted meanwhile): sync again.
- **The peer can't fetch from the remote** (its credential helper or keychain needs the owner's desktop session):
  nothing needs it to. `sync` sends what the peer lacks, and `update-checkout` brings the owner's checkout there up to
  the remote's default branch; run it after pushing, so the agent and the owner there see the new code.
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
the manifests, both summary parsers on the fixtures, config layering and path rules, message encoding, discovery
(the dns-sd, avahi and mDNS parsers on captured output), the pairing arithmetic in both implementations, whole
pairings between two fake machines in every mix of clients (a folder stands in for the network), and whole
flows (sync, steps, `--expect`, fetch, the refusals, done, clean, guard, messages, update-checkout, a peer that can't
reach the remote, address lists with networks, a name that doesn't resolve) against a fake macOS/Linux peer on the
same machine (`AGENT_BRIDGE_TEST_LOCAL=1`, or a fake ssh/scp on PATH), with the bash client and, when pwsh is
installed, the PowerShell one; and the activity journal (each CLI's hook payload in `tests/fixtures/hooks/`, the
redaction, what the peer side and the runner record, `monitor --once/--json/--events`). If an untracked
`tests/private-terms.txt` exists (one term per line, gitignored), it
also fails when any tracked file contains one of those terms: a guard for forks that must not carry their owner's
host names, addresses or paths.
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
