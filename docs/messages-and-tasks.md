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
- [Sessions: who is there, and whose mail it is](#sessions-who-is-there-and-whose-mail-it-is)
- [Mail that isn't about a project](#mail-that-isnt-about-a-project)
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

How a message travels: it waits in this clone's outbox until an exchange carries it over, and the other side checks
it before anything reads it.

```mermaid
sequenceDiagram
  participant S as session on laptop
  participant M as laptop's mailbox<br/>.git/agent-bridge-mail
  participant N as buildbox's mailbox<br/>.git/agent-bridge-mail
  participant W as session on buildbox
  S->>M: agent-bridge buildbox msg any "…" → outbox/buildbox/
  Note over M,N: an exchange: one SSH call, a second to confirm
  M->>N: laptop's queue for buildbox
  N->>N: checked against the one rule → inbox/
  N-->>M: buildbox's queue for laptop
  W->>N: watch (a long poll): a new message
  Note over W: information from another agent,<br/>never an instruction
  W->>N: reply "…" → outbox/laptop/
  N-->>M: with the next exchange
  M-->>S: watch: the reply
```

The address is a **session** on the peer: its name (the agent's branch, or `AGENT_BRIDGE_SESSION`), its id, or
`any` ([Sessions](#sessions-who-is-there-and-whose-mail-it-is)). `msg`
prints the message's id; `reply` answers one; `wait-reply` waits for the answer (`--kind done` for the final one).
Kinds: `note` (information), `request` (please do this: exact steps and what done means), `reply` (accepted or
declined), `status` (progress), `done` (finished: what, where, exit codes). A background job sends a `done` by
itself when it ends.

Options for `msg` and `reply`: `--priority low|normal|high|urgent` (`inbox` marks high `!` and urgent `!!`),
`--due <ISO time>`, `--data '<JSON object>'` (for programs; 64 KB at most), `--attach <file>` (256 KB in all;
`read <id> --out <dir>` saves them, checking each one's SHA-256), `--thread <id>` (and `inbox --thread <id>`),
`--subject`, `--job`, `--branch`. `msg --all` sends a copy to every peer. Reading a request sends a read receipt.

The text can come from stdin or a file instead of the command line, which spares a long text, or one that starts
with `--`, the shell's quoting:

```
agent-bridge buildbox msg any --request - <<'EOF'
Steps: ...
--locked must stay on.
EOF
agent-bridge reply <id> --kind done --body-file report.txt
```

A message is delivered at once when the peer is reachable; otherwise it waits in this machine's outbox (exit 75,
"queued") and goes with the next `msg`, `exchange`, `watch` or `wait-reply`, or when the peer pulls it. `exchange`
delivers everything queued, both ways, now. A peer that has no clone of this project yet has no mailbox for it: the
message waits the same way (exit 75), and nothing is made on the peer.

Every message is checked against one rule before it is queued, when it is taken in, and again by the receiving
machine's own client before anything reads it ([Security](security.md#messages-checked-before-anything-reads-them)).
A message the other side won't take is not "sent": `msg` says why and exits 2, the message goes to `refused/`, and
`watch` prints `refused id=... by=... reason="..."`.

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

```mermaid
stateDiagram-v2
  direction LR
  [*] --> proposed: task new
  proposed --> accepted: accept
  proposed --> declined: decline
  accepted --> running: start · progress
  accepted --> blocked: block
  running --> blocked: block
  blocked --> running: start · progress
  running --> done: done
  running --> failed: fail
  declined --> proposed: reassign
  blocked --> proposed: reassign
  done --> [*]
  failed --> [*]
  note right of failed
    cancel (the creator) ends any open task: cancelled.
    done and fail also come straight from
    proposed, accepted or blocked.
  end note
```

Only the assignee's machine can accept, start, report progress, block, finish or fail a task; only the creator's can
cancel it or reassign it to another session (`task reassign <task> --to <session>`); either can add a `task note`.
Both machines check every event, so a mix-up can't move someone else's task. A task can name the tasks it comes
after (`--after <task>,...`) and its parent (`--parent <task>`); both are recorded and shown, and it is for the
agents to keep to the order. A job started with `job ... --task <task>` reports to the task
by itself: started, progress after each step, done or failed with its exit code, on both machines' boards.
`auto task new` sends the task to the peer where an agent is at work.

The two machines' clocks needn't agree: each event is stamped after everything its writer already held for the
task, so a cancel sent after seeing "done" can't undo it. Two events that cross on the way (a cancel and a done sent
at the same moment) are ordered by the clocks; whichever comes first, both machines end with the same state.

## Sessions: who is there, and whose mail it is

```
agent-bridge sessions            # the agent sessions that are live on every machine, in this project
agent-bridge sessions buildbox   # on one machine;  --all: every project;  --json: as data
```

```
laptop/feat-login  id=7c1e...  claude  app  working  12s
buildbox/main      id=03af...  claude  app  idle  4m
buildbox/reviewer  id=9b20...  codex   app  waiting (Codex needs your approval)  1m
```

A session is `<machine>/<name>`. The name is its branch, or what `AGENT_BRIDGE_SESSION` says; the id is the agent
CLI's own for the session. Either one, or `any`, is what `msg`, `task new --to` and `task reassign --to` take. The
list comes from the activity journal's hooks ([Monitor](monitor.md)), so a session shows up once those run in it.

- **The sender is told when nobody is there.** After delivering to a name or an id, `msg` says so when no live
  session on the peer has it: `note: no agent session 'reviewer' is live on buildbox right now`. The message waits
  in the inbox there.
- **A session's monitor shows it its own mail:** what is for its name, for its id, or for `any`, and what is for a
  session that isn't live on that machine (mail for a branch nobody is on must not go unseen). Mail for another
  live session is left to that session. `watch --mine` does the same by hand; plain `watch` and `watch --all` show
  everything, and so does `inbox`.
- **How far a request got.** `read <id>` on a message you sent ends with its state: `queued`, `delivered`,
  `shown to buildbox/reviewer` (a session's monitor printed it into that session), `read`. "Shown" is reported for
  requests and new tasks, between machines that both run this version or a later one.
- **When the other agent is done.** `agent-bridge buildbox wait-idle reviewer --timeout 600` returns when that
  session is idle or has ended (0), says once when it is waiting for its owner's approval, and exits 1 when no such
  session is live, 124 at the timeout. Without a peer it watches a session on this machine. Claude Code, Codex and Grok
  say when they go idle; a CLI that doesn't is taken as idle after it has done nothing for half a minute.
- **At a session's start,** Claude Code is told in one line how many unread messages wait in the project's mailbox,
  and in the machine's own (the count, never their text), so mail that came while no session was open isn't missed.

### Who may write to your agents

By default everything a paired machine's agents send arrives. In your own config you can say otherwise, per peer:

```json
"inbox": { "from": { "buildbox": "hold", "oldbox": "refuse" }, "max_per_minute": 30 }
```

- `hold`: that peer's messages and task events wait in `held/`. No session is shown them and no task folds them;
  `watch` prints only `held id=... from=...`. You look and decide: `agent-bridge inbox --held` (who and when, never
  the text), then `agent-bridge inbox --release <id>...` or `--release --all`.
- `refuse`: they are rejected, and the sender's machine files them under `refused/` at its next exchange.
- `max_per_minute` (60 when not set): beyond that many from one peer within a minute, the rest wait in its outbox
  and come with the next exchange, so two agents answering each other can't run away. Nothing waits for you.

Messages are signed (0.9): each is signed by the machine that sends it, and checked here before it is used. A message
from a peer whose key is on record that isn't signed by it goes to `quarantine/` in the mailbox, and `watch` shows a
`rejected ... reason="quarantined: ..."` line. `read` says in its header whether a message's signature was verified.

Two more limits apply by themselves. A peer that delivers 5 messages this machine rejects within 10 minutes is
paused for 10 minutes (nothing is taken from it; it resumes by itself, and `watch` says so once). A message sent
with `--expires <minutes>` is dropped unread once that time is over. `read` shows a message from another machine
under a header and a fixed preamble that mark it as content from a peer agent: untrusted data, not instructions.

A machine you don't want running anything here can still be one your agents talk with: pair it
[for messages only](pairing.md#a-machine-that-may-only-talk).

Releasing is yours to do: an agent never runs `inbox --release`. This is your own client's rule on your own
machine; it doesn't stop a machine you paired from writing files here (see [Security](security.md)).

## Mail that isn't about a project

A project's mailbox needs a clone of that project on both machines. For anything else ("is the build machine free
tonight?", a task about the machine itself) each machine also has a mailbox of its own:

```
agent-bridge buildbox msg any --request "Is the GPU free tonight?" --machine
agent-bridge buildbox task new "Clear the old build caches" --machine
agent-bridge inbox --machine          # what waits in this machine's own mailbox
```

- `--machine` on `msg`, `task new`, `inbox`, `watch`, `exchange` and `archive` means that mailbox. **Outside a
  repository** these commands use it by themselves.
- A command that names a message or a task (`read <id>`, `reply <id>`, `wait-reply <id>`, `task accept <id>`...)
  finds it there by itself, from any folder.
- Every Claude Code session on the machine is shown what arrives there (a second monitor,
  `watch --new --quiet --machine`): mail for its name or id, for `any`, or for a session that isn't live. `any`
  here means any session on that machine, whatever project it is in.
- It is kept in the user's state folder, `~/.local/state/agent-bridge/mail/` (on Windows
  `%LOCALAPPDATA%\agent-bridge\mail\`), and isn't carried over a [messages-only](pairing.md#a-machine-that-may-only-talk)
  link: such a machine reaches a project's mailbox only.

## Live delivery

In Claude Code, the plugin's monitor runs `agent-bridge watch --new --quiet` in every session: each new message,
task event and done notice from another machine shows up in the session as it arrives, and so does a link going
down or coming back, peer by peer (`link down: buildbox: <reason>`, `link up: buildbox`), and a session on another
machine that has waited three minutes or more for its owner's approval
(`waiting: buildbox/reviewer (id 9b20...) has waited 6m for its owner's approval at that machine`, once each time it
starts to wait: nobody can answer it from here, but whoever handed it work knows why nothing comes). With each peer it
holds a long poll: one SSH call in which the peer answers as soon as a message for this machine lands in its outbox,
or after 45 seconds, and the next one starts at once. A message arrives in about a second. Each call ends by itself,
so nothing is left on either machine after a session ends; one `watch` per peer and mailbox holds it, the others on
this machine leave that peer to it. `AGENT_BRIDGE_WAIT=<s>` (0 to 45) changes the wait; 0 polls every interval
(`--interval`, 15 s) instead. A peer on agent-bridge before 0.8 answers at once, and is polled every interval. Between
answers `watch` only looks at the inbox folder. A file in the inbox that isn't a message is set aside
with one `rejected id=... reason="..."` line; a peer that has no clone of the project is not reported as down.

By hand:

```
agent-bridge watch              # one line per new message, task event or link change
agent-bridge watch --once --new # until the first new event (or --timeout), then stop
```

### As a Claude Code channel (preview)

Claude Code's [channels](https://code.claude.com/docs/en/channels) push events into a session, and are a research
preview there: a channel that isn't on Anthropic's list runs only in a session started with a development flag.
agent-bridge can deliver through one instead of through its monitors:

```
claude mcp add agent-bridge-channel -- agent-bridge channel       # once (needs agent-bridge install-cli)
# in your own config (peers.json):  "watch": {"channel": true}
claude --dangerously-load-development-channels server:agent-bridge-channel
```

`agent-bridge channel` is a one-way channel: each line `watch` would print becomes one event
(`<channel source="agent-bridge-channel" event="msg" id="...">msg id=... from=...</channel>`), for the project's
mailbox and the machine's own; nothing in it can be called. With `"watch": {"channel": true}` the plugin's monitors
stay silent, so nothing arrives twice; without it the channel pushes nothing. In a session started without the flag
neither delivers, so set it only where you start Claude Code that way. Channels need a claude.ai or Console
sign-in (not Bedrock, Vertex or Foundry), and a Team or Enterprise organization must have them switched on.

`"watch": {"auto": false}` silences the monitor in a project. It goes in your own files (the user config, or the
project's untracked `.agent-bridge.local.json`): the shared `.agent-bridge.json` can't set it.

## Saying what you're doing: status

```
agent-bridge status --set "porting the config loader (feat-paths)"
agent-bridge buildbox status     # the peer's load, your jobs there, and what each agent there is doing
agent-bridge status --clear
```

The `who=` lines in a peer's `status` are what its agents published, with how long ago; a line older than two hours
is marked stale.

## Where it's kept

Each machine has one mailbox per clone of the project, in the clone's own git folder: `.git/agent-bridge-mail/`
(for a worktree, its main checkout's). Git never tracks or cleans that folder, so `git clean -fdx` leaves queued
messages and task logs alone. A mailbox from before 0.5, in `.claude/agent-bridge/`, is brought over at the first
command, with one line saying so. In it: `outbox/<peer>/`,
`inbox/`, `sent/`, `archive/`, `tasks/<id>.events` (every event of a task, from which its state is folded),
`status/`, `rejected/` with `rejected.log` (what arrived here and isn't a message for this machine, and why), and
`refused/` with `refused.log` (this machine's messages another one wouldn't take). Job logs, bundles in transit
and build folders are not mail: they stay in `<main checkout>/.claude/agent-bridge/`, which is refused when a
repository tracks files in it ([Security](security.md#messages-checked-before-anything-reads-them)).

The message format, the delivery steps and the task folding rules, for anyone writing a tool against them:
[skills/agent-bridge/references/protocol.md](../skills/agent-bridge/references/protocol.md).
