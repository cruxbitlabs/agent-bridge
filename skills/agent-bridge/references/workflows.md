# agent-bridge: more workflows

Part of the agent-bridge skill ([../SKILL.md](../SKILL.md)); its Rules apply throughout.

## Workflows

Each one is a pipeline to follow step by step. Replace the example commands with the project's own (the config's
`presets` are the place for them).

### W0. Pair with another machine (when the owner asks to connect one)

1. `agent-bridge pair --check`: each `needs the owner:` line is for the owner to do first (show it, and stop until
   it's done). `agent-bridge discover`: what's on the LAN. Tell the owner to start pairing on the other machine (`/agent-bridge:pair` in
   Claude Code there, or `agent-bridge pair` in a terminal there, in a new terminal window once a Claude Code session there put it on PATH), then
   start this side: `agent-bridge pair --bg [<name>]`.
2. `agent-bridge pair --status` until it shows `phase=code`. Tell the owner the other machine's name, address and
   host-key fingerprint from that output, and where this machine's code is: a window on this machine's desktop, for the owner to type on the other machine
   (it isn't printed where you can read it).
3. `agent-bridge pair --confirm` (no code: it takes none). It opens a dialog on this machine's desktop, where **the
   owner** types the code the other machine shows; tell them it's there. Never try to answer it, compute the code,
   or confirm on the owner's behalf. If it says the codes differ, something else answered: say so and stop. If it
   says there is no desktop, the owner runs `agent-bridge pair --confirm` in a terminal on this machine.
4. The owner confirms on the other machine too. Each machine may then open a password dialog (macOS, a Linux desktop)
   or a UAC prompt (Windows) to let the other in: the owner's to answer, never yours. `pair --status` ends with `phase=done` and `link=up`. Its `sshd:` line
   says what happened there: a command to run (NOT updated, or the hardening) is for the owner (sudo, or an elevated
   PowerShell on Windows); "Remote Login is off" / "nothing listens on port 22" means the owner turns the SSH server
   on (System Settings > General > Sharing on macOS).
5. Inside the project: `agent-bridge <peer> doctor` (the repo there is found by itself).

### W2. Check a commit on the other OS (every release; after big refactors or dependency updates)

```bash
agent-bridge buildbox sync os-check <ref>
agent-bridge buildbox job os-check --preset check          # or -c '<lint>' -c '<tests>' ...
```

1. Read each step's summary. A failing step keeps its full log: `agent-bridge buildbox logs os-check --step 2 -n 80`.
2. Sort the failures: path separators, file locking, line endings, time zones and case-insensitive file systems are
   real platform behaviour (fix the code, add a test); os error 1455 means capping `jobs`; `crashed:` means a test binary
   died: look at its log before anything else.
3. Keep the job between runs: incremental builds take minutes, a cold one far longer. `done os-check` at the end.

### W4. Split one big change across machines

1. Split by module or crate so the faster machine gets the bigger share (`pick --preset <p>` shows which one that is:
   it remembers how long each preset took on each peer). Keep shared files (manifests, lock files,
   module lists) on one side: that's where conflicts come from.
2. This machine's half: a normal worktree and branch here.
3. The peer's half: commit a starting point, `sync <job> <start>`, then either hand it to the agent there (W5) or
   drive it yourself with `job <job> -f <script>`. Work is committed in the job worktree there.
4. `fetch <job>` brings it back as `from-<peer>/<job>`. Review it like any agent branch, merge both halves into one
   integration branch, then run W2 and this machine's checks on the result.

### W6. Release pipeline across machines (owner checkpoint)

1. **Every platform green on the release commit:** this machine's checks here, W2 on each peer.
2. **Reports** (coverage, quality gates) that a peer produces: run the job with `--expect` for each report file, copy
   it back with `get`, then `guard <key> --lcov <file> --job <job>` before you publish or upload it. A refusal means
   a crash, a missing report or a sharp drop: find out why; never publish it to make a gate pass.
3. **Owner checkpoint.** Report every platform's results, the gate and the findings to the owner, and wait for their
   go-ahead before any version bump, tag, upload, promote or store build.
4. **Builds that sign or upload** happen on the machine that holds the keys, by the owner or that machine's own
   session, never over the link.
5. Clean up (W7).

### W7. End of a session

1. `agent-bridge <peer> ls`: `done <job>` for jobs that are merged or abandoned (say so to the owner before you
   `--force` away commits).
2. `agent-bridge <peer> clean`: a dry run. Then `clean --apply` only for what you're sure is finished.
3. `agent-bridge archive` for read messages, and `agent-bridge status --clear`.

