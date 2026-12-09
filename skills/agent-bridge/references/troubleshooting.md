# agent-bridge: when it fails

Part of the agent-bridge skill ([../SKILL.md](../SKILL.md)); its Rules apply throughout.

## When it fails

- **The peer moved to a new address:** reach it by name (mDNS such as `buildbox.local`, or DNS) in the ssh config's
  `HostName` or the peer's `name`, and pin its host key under the alias (`HostKeyAlias`): the link follows it, and a
  different machine still fails the pin. When the name doesn't resolve, the last address that worked, then the
  address the peer announces on the LAN (if it runs `advertise`, and only with the pinned host key), then the peer's
  `addresses` are tried (one line says so); `doctor` shows the name, the address and the alias. Pairing sets all of
  this up.
- **`pair` doesn't find the other machine:** both must run it within 5 minutes on the same LAN, with mDNS allowed
  (on Windows the network must be Private). `discover` shows what this machine sees.
- **"doesn't answer" / timeout:** the peer sleeps, is off, left the LAN, or its firewall drops this machine's address.
  A running job keeps the peer awake (a laptop on AC power even with its lid closed; on battery the lid still sleeps
  it), but between jobs it may sleep or hibernate (doctor warns). A step result ending `(this machine slept N min
  during it)` means the peer slept mid-job: the job went on when it woke. Ask the owner to wake
  it; don't change its power settings.
- **"Permission denied (publickey)":** this machine's address is outside the key's `from=` (and the firewall), which
  fail closed. The owner reruns the setup script on the peer with the new address, or a network if this machine moves
  between addresses (`/agent-bridge:setup`). Widening is the owner's call, never yours.
- **"Host key verification failed":** don't remove the pin. Ask the owner to confirm the peer's fingerprint.
- **"git fetch from the bundle failed":** the peer lost a commit it listed while the bundle travelled: sync again.
- **The peer can't fetch from the remote:** nothing needs it to; `update-checkout` brings its owner's checkout up to
  date from here.
- **It hangs on Windows:** you're inside an SSH session to that machine; Windows ssh can't connect out from there. The
  Windows client refuses with one line; run it from a normal session, or from the other machine as a job.
- Calls have a timeout and one retry for connection failures (a foreground `job`, `run`, `logs --follow` and a `wait`
  without `--timeout` run as long as the work does); a command that never ran is safe to repeat.
- **"rejected message ..." / "refused id=..."**: a message that isn't one, or is from or for the wrong machine, was set
  aside (`rejected/` here, `refused/` on its sender's machine) with the reason. Report it to the owner; never try to
  re-send it in another shape.
- **"this repository tracks files under .claude/agent-bridge/"**: the mailbox never comes from a repository. Don't
  remove or untrack anything yourself: tell the owner.
