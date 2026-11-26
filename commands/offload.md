---
description: Run a build or test job for the current commit on a peer, and report each step's result
argument-hint: "[peer] <preset or command> (e.g. \"buildbox test\" or \"cargo test --workspace\")"
---

Use the agent-bridge skill (workflows W2 and W3). Request: `$ARGUMENTS`.

1. Work out the peer (the first word if it is a peer name in `agent-bridge config`; with several peers and none
   named, `agent-bridge pick --preset <name>` and use `auto` as the peer, after showing the user its reason lines;
   else the default) and what to
   run: a preset name from the config, or the command itself, written for the **peer's** shell (PowerShell on Windows,
   the login shell on macOS/Linux). If it is unclear what to run, ask the user.
2. Make sure what should be checked is committed (the peer only sees commits). If there are uncommitted changes,
   ask the user whether to commit them first; don't commit on your own.
3. `agent-bridge <peer> status`: if `load=heavy` or another job is running there, tell the user before adding more.
4. Pick a job name: lowercase with dashes, from the branch and the purpose (e.g. `feat-x-tests`). Then
   `agent-bridge <peer> sync <job>` and `agent-bridge <peer> job <job> --bg --preset <name>` (or `-c '<command>'`;
   several `-c` make several steps). Add `--expect <path>` for any report the job must produce.
5. Wait without blocking the user: with the plugin's monitor running, the job's done notice arrives by itself;
   otherwise `agent-bridge watch --once --new` with `run_in_background`, or `agent-bridge <peer> wait <job>` when
   they asked to wait. Then report each step's summary line (passed/failed
   counts, failing test names, crashes) and, for a failure, the relevant part of `agent-bridge <peer> logs <job>
   --step NN -n 80`.
6. Leave the job in place for the next round (its build folder stays warm) and tell the user; `done <job>` when the
   work is merged or abandoned.
