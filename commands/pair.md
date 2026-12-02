---
description: Pair this machine with another one on the LAN running agent-bridge (both confirm the same 6-digit code)
argument-hint: "[peer name]"
---

Use the agent-bridge skill, workflow W0. Peer: `$ARGUMENTS` (optional: the only other machine pairing is picked by
itself).

1. `agent-bridge pair --check`: if a `needs the owner:` line appears, show it to the user and stop until it's done;
   `warn` lines are worth a sentence. `agent-bridge discover` and show the user what's on the LAN. Ask them to start pairing on the other machine
   now: `/agent-bridge:pair` in Claude Code there, or `agent-bridge pair` in a terminal there (once `agent-bridge
   install-cli` put it on that shell's PATH, which a Claude Code session there does by itself: a new terminal window
   has it; or run it with the path `agent-bridge config` prints).
2. `agent-bridge pair --bg $ARGUMENTS`, then `agent-bridge pair --status` until `phase=code` (or `phase=failed`: report
   the reason and stop).
3. Show the user the other machine's name, address and host-key fingerprint, and tell them this machine's code is in a
   window on its desktop, to type on the other machine (it isn't printed where you can read it).
4. `agent-bridge pair --confirm` (it takes no code). It opens a dialog on this machine where **the user** types the
   code the other machine shows: tell them it's there, and never answer it yourself. It may also offer to let the
   other machine in from its whole network (for a laptop that changes address there): that's the user's choice, so
   don't choose or suggest one for them. If it says the codes differ,
   stop and tell the user: something else answered, or a side restarted; nothing was written here. If there is no
   desktop, the user runs `agent-bridge pair --confirm` in a terminal on this machine.
5. A password dialog may open on this machine (macOS, a Linux desktop) or a UAC prompt (Windows): it lets the other
   machine in through sshd and the firewall. Tell the user it's theirs to answer. `agent-bridge pair --status` until
   `phase=done`. Report the `link=` and `sshd=` lines. If the `sshd:` line names a
   command, show it to the user (they run it: sudo, or an elevated PowerShell); if it says Remote Login is off or
   nothing listens on port 22, tell them to turn the SSH server on (macOS: System Settings > General > Sharing). Never run sudo yourself
   without the user, and never change the other machine's settings over the link.
6. Inside a project: `agent-bridge <peer> doctor`.

If both machines hold the same fleet key (`agent-bridge fleet status`), there is no code: `pair --status` goes
straight to `phase=done`. Never handle the fleet key yourself (no `fleet show`, no reading `fleet.key`).

Only the user can confirm a pairing. Never unpair, pass `--network`, run `pair --fleet` or `fleet accept on`, or
install the advertiser without their OK.
