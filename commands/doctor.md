---
description: Check the whole agent-bridge link to a peer, both directions, and explain each problem
argument-hint: "[peer]"
allowed-tools: Bash(agent-bridge doctor:*)
---

Use the agent-bridge skill. Run `agent-bridge doctor`, with `--peer <peer>` when a peer is named (`$ARGUMENTS`), so it
matches the pre-approved command. Run it inside the project's repo.

Report the result to the user: "All checks passed", or each `FAIL` and `warn` line with what it means and the fix it
names (the skill's `references/troubleshooting.md` and the plugin's `docs/troubleshooting.md` explain them (`agent-bridge config` shows the plugin's folder)). Do not fix anything that
changes the link yourself (ssh config, keys, host-key pins, firewall, sshd, power settings): tell the user what to
change, or offer `/agent-bridge:setup`. Never remove a pinned host key to make an error go away.
