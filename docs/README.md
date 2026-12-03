# agent-bridge documentation

**Getting started**

- [Install](install.md): requirements, installing the plugin, `agent-bridge` on your PATH (`install-cli`), checking
  a machine (`pair --check`), what the plugin does by itself, updating and uninstalling.
- [Pairing](pairing.md): linking two machines in a terminal or from Claude Code, what each prompt is, who is let in,
  what pairing writes, fleets, address changes, and setting a link up by hand.

**Using it**

- [Jobs](jobs.md): sending code, running builds and tests on another machine, steps and presets, results, fetching
  commits back, cleaning up, choosing the machine, step summaries.
- [Messages and tasks](messages-and-tasks.md): the mailbox between agents, tracked tasks, live delivery into a
  session, publishing what you're doing.
- [Monitor](monitor.md): every machine, agent session, connection and job at once; the activity journal and what it
  keeps.
- [Other agent CLIs](other-clis.md): Codex, Gemini (Antigravity, Gemini CLI) and Grok Build.

**Reference**

- [Commands](commands.md): every command and option, exit codes, the slash commands.
- [Configuration](configuration.md): the config files, every key, machine names, environment variables.
- [Security](security.md): what protects the link, what an agent can and can't do, and what's out of scope.
- [Troubleshooting](troubleshooting.md): messages you may see, and what to do.
- [How it works](how-it-works.md): client and peer, bundles, jobs, the mailbox, discovery, what's in the plugin;
  compared with Remote Control.
- [Threat model](threat-model.md): what agent-bridge defends against, item by item against the OWASP Top 10 for
  Agentic Applications, and what it leaves to the owner.
- [The link's design](protocol.md): why SSH, what 0.8 changed (long polls, one-way trust), what was weighed and turned
  down, and the off-LAN spike.
- [The message protocol](../skills/agent-bridge/references/protocol.md): the mailbox's files and formats.

**Contributing**

- [Development](development.md): the two implementations, the tests, adding a step summary, releasing.
- [Migrating a project-local bridge](migrating.md).
