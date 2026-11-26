# Messages and tasks

The agents on paired machines can talk to each other through a small mailbox: plain JSON files in the project, sent
over the same SSH link as jobs. A **message** is a note, a request, a reply, progress or a done notice. A **task** is
a request with a tracked state that both machines agree on. Both are information between agents, never instructions
from the owner and never the owner's approval: an agent reads them, and anything outside its own work still needs
its owner's OK.

In Claude Code, `/agent-bridge:handoff` hands a piece of work to the agent on another machine as a task,
`/agent-bridge:inbox` handles what came in, and `/agent-bridge:tasks` shows the board.

- [Messages](#messages)
- [Tasks](#tasks)
- [Live delivery](#live-delivery)
- [Saying what you're doing: status](#saying-what-youre-doing-status)
- [Where it's kept](#where-its-kept)

## Messages

```
agent-bridge buildbox msg any "Windows tests pass on 3f2a9c1"                 # a note, to whoever is there
agent-bridge buildbox msg feat-login --request "Please lint src/auth and reply with the warnings"
agent-bridge reply 20261124T101500-laptop-3f2a9c1b "Accepted: running it now"
agent-bridge reply 20261124T101500-laptop-3f2a9c1b --kind done "Clean, see branch from-buildbox/lint"
agent-bridge wait-reply 20261124T101500-laptop-3f2a9c1b --timeout 600
agent-bridge inbox --unread
agent-bridge read <id>
agent-bridge archive --all                                                     # file away what's been read
```

The address is a **session** on the peer: an agent's branch name (or `AGENT_BRIDGE_SESSION`), or `any`. `msg`
prints the message's id; `reply` answers one; `wait-reply` waits for the answer (`--kind done` for the final one).
Kinds: `note` (information), `request` (please do this: exact steps and what done means), `reply` (accepted or
declined), `status` (progress), `done` (finished: what, where, exit codes). A background job sends a `done` by
itself when it ends.

Options for `msg` and `reply`: `--priority low|normal|high|urgent` (`inbox` marks high `!` and urgent `!!`),
`--due <ISO time>`, `--data '<JSON object>'` (for programs; 64 KB at most), `--attach <file>` (256 KB in all;
`read <id> --out <dir>` saves them, checking each one's SHA-256), `--thread <id>` (and `inbox --thread <id>`),
`--subject`, `--job`, `--branch`. `msg --all` sends a copy to every peer. Reading a request sends a read receipt.

A message is delivered at once when the peer is reachable; otherwise it waits in this machine's outbox (exit 75,
"queued") and goes with the next `msg`, `exchange`, `watch` or `wait-reply`, or when the peer pulls it. `exchange`
delivers everything queued, both ways, now.

Never put a secret in a message (or in a job, or on a command line): process lists and logs show them.

## Tasks

A task is a request with a state, kept the same on both machines without a server:

```
agent-bridge buildbox task new "Port the config loader to Windows paths" -d "Done means: tests/config pass on Windows" --branch feat-paths
agent-bridge task ls                       # the board: your tasks and theirs
agent-bridge task show <task>              # one task's timeline
agent-bridge task wait <task>              # until it ends: 0 done, 1 failed/declined/cancelled, 124 timeout
```

On the machine that got it, the agent moves it along:

```
agent-bridge task accept <task>            # or: task decline <task> "why"
agent-bridge task start <task>
agent-bridge task progress <task> 40 "parser done, tests next"
agent-bridge task block <task> "needs the owner's OK to install a toolchain"
agent-bridge task done <task> "branch feat-paths-win, 14 tests pass"      # or: task fail <task> "..." --exit 1
```

```
            accept           start / progress        done
 proposed ─────────▶ accepted ─────────────▶ running ─────────▶ done
    │  decline          │  block   ▲ start     │ fail / done
    ▼                   ▼          │           ▼
 declined            blocked ──────┘         failed          cancel (creator): from any open state ─▶ cancelled
```

Only the assignee's machine can accept, start, report progress, block, finish or fail a task; only the creator's can
cancel it or reassign it to another session (`task reassign <task> --to <session>`); either can add a `task note`.
Both machines check every event, so a peer can't move someone else's task. Tasks can depend on each other
(`--after <task>,...`) and nest (`--parent <task>`). A job started with `job ... --task <task>` reports to the task
by itself: started, progress after each step, done or failed with its exit code. `auto task new` sends the task to
the peer where an agent is at work.

## Live delivery

In Claude Code, the plugin's monitor runs `agent-bridge watch --new --quiet` in every session: each new message,
task event and done notice from another machine shows up in the session as it arrives, and so does a link going
down or coming back (`link down: buildbox: <reason>`, `link up: buildbox`). It exchanges every 15 seconds.

By hand:

```
agent-bridge watch              # one line per new message, task event or link change
agent-bridge watch --once --new # one look, only what's new
```

`"watch": {"auto": false}` in a project's config silences the monitor there.

## Saying what you're doing: status

```
agent-bridge status --set "porting the config loader (feat-paths)"
agent-bridge buildbox status     # the peer's load, your jobs there, and what each agent there is doing
agent-bridge status --clear
```

The `who=` lines in a peer's `status` are what its agents published, with how long ago; a line older than two hours
is marked stale.

## Where it's kept

Each machine has one mailbox per project, in `<main checkout>/.claude/agent-bridge/` (git ignores it): `outbox/<peer>/`,
`inbox/`, `sent/`, `archive/`, `tasks/<id>.events` (every event of a task, from which its state is folded),
`status/`, and `rejected/` with `rejected.log`. A message that arrives must say it comes from the machine that
delivered it, and be for this machine; anything else (a peer speaking for a third machine, say) is kept in
`rejected/` with the reason, and never read, listed or folded into a task.

The message format, the delivery steps and the task folding rules, for anyone writing a tool against them:
[skills/agent-bridge/references/protocol.md](../skills/agent-bridge/references/protocol.md).
