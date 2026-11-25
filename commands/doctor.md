---
description: Check the whole agent-bridge link to a peer, both directions, and explain each problem
argument-hint: "[peer]"
---

Use the agent-bridge skill. Run `agent-bridge $ARGUMENTS doctor` (on Windows:
`pwsh -NoProfile -File "${CLAUDE_PLUGIN_ROOT}/bin/agent-bridge.ps1" $ARGUMENTS doctor`).

Report the result to the user: "All checks passed", or each `FAIL` and `warn` line with what it means and the fix it
names (the skill's "When it fails" section and the README's Troubleshooting explain them). Do not fix anything that
changes the link yourself (ssh config, keys, host-key pins, firewall, sshd, power settings): tell the user what to
change, or offer `/agent-bridge:setup`. Never remove a pinned host key to make an error go away.
