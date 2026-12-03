# Contributing to agent-bridge

Thanks for helping. agent-bridge links one owner's machines so their AI coding agents can work together, so changes
are held to two things above all: **it stays safe without asking anything of the owner**, and **the bash and
PowerShell clients behave the same**. This page is the short version; the details are in
[Development](docs/development.md).

## Ways to help

- **Report a bug:** open an [issue](https://github.com/cruxbitlabs/agent-bridge/issues) with what you ran, what you
  expected, what happened, and the output of `agent-bridge version` and `agent-bridge <peer> doctor`. Say which
  machines are involved (macOS, Linux, Windows) and which agent CLI.
- **Suggest a feature:** open an issue first and describe the problem, not only the solution, so we can weigh it
  against the design rules below before anyone writes code.
- **Fix docs and translations:** typos, unclear steps and better translations are always welcome.
- **Send code:** fork, branch, change, test, open a pull request.

**Security problems:** please don't put the details in a public issue. Open an issue that only asks for a private
contact, and we'll take it from there.

## The design rules

Every change is weighed against these. A change that breaks one needs a very good reason, and stays opt-in and off
by default.

1. **Zero-touch.** The only manual step is the one-time 6-digit pairing code. Keys, rotation, signing, updates and
   safety checks are automatic: no new prompts, no commands to remember.
2. **No third parties.** Only what ships on the machines already: OpenSSH, git, the OS's own tools, and agent-bridge
   itself. No new services, accounts, servers, relays or package installs on the default path.
3. **No remote setup.** Each machine configures and updates itself; nothing is set up from another machine.
4. **Policy, not prompts.** Safety comes from allowlisted operations, the sandbox and deny rules, not from asking.
5. **What comes back is data.** Anything from another machine is checked and treated as information, never as
   instructions.

## Two implementations, one behaviour

Everything a client does exists twice: in bash (`bin/agent-bridge`, `lib/**/*.sh`, bash 3.2) and in PowerShell 7.4
(`bin/agent-bridge.ps1`, `lib/**/*.ps1`). They must stay interchangeable: the same commands, options, output and exit
codes; the same files and formats; the same wire behaviour. **A change to one is a change to both, in the same
commit, with a test that runs both.** The peer side (`lib/peer/posix.sh`, `lib/peer/windows.ps1`), the message rule
(`lib/msg/check.jq`, `lib/msg/check.ps1`) and the step summaries follow the same rule.

## Working on it

```
git clone https://github.com/<you>/agent-bridge && cd agent-bridge
claude --plugin-dir .          # load your checkout instead of the installed plugin
bin/agent-bridge help          # or run the CLI straight from the checkout
```

## Tests

```
tests/smoke.sh                         # everything that needs no second machine (bash, git, jq; pwsh and shellcheck if present)
pwsh -File tests/windows-loopback.ps1  # the Windows peer side, over an sshd of its own on loopback
```

- Run `tests/smoke.sh` before every pull request; it takes about ten minutes. On Windows run it from Git Bash in a
  shell that isn't elevated.
- Tests never touch the real `~/.ssh`, `/etc/ssh`, `peers.json` or network, never open a real prompt, and stop
  whatever they start. New tests must keep it that way.
- Use the documentation address ranges (`192.0.2.0/24`, `198.51.100.0/24`) and example names (`laptop`,
  `buildbox`) in tests and docs, never real hosts.
- Changes to pairing, keys, the sandbox, the link or self-update must also be tried on real machines (macOS, Linux
  and Windows) before they're merged. Say in the pull request what you ran it on.

Teaching agent-bridge a new tool's output for step summaries: add a real log to `tests/fixtures/<name>.log` and the
one expected line to `<name>.expected`, then extend `lib/job/summary.awk` and `lib/job/summary.ps1` the same way.

## The website and translations

The site at [cruxbitlabs.github.io/agent-bridge](https://cruxbitlabs.github.io/agent-bridge/) lives in `site/` and
is published by `.github/workflows/pages.yml` on every push to `main` that changes it.

```
python site/dev.py             # http://127.0.0.1:8642/ , rebuilds and reloads as you edit (needs pandoc, jq, Python 3)
bash site/build.sh             # a one-off build into _site/
```

- **Docs pages** are built from `docs/*.md`; edit the Markdown, not the HTML.
- **The landing page** is `site/index.html`, filled from one strings file per language in `site/i18n/`
  (`en.json` is the source). To improve a translation, edit its JSON file; keep every HTML tag and `{{r}}` exactly as
  in English (the build refuses a file whose tags differ). To add a language, add `site/i18n/<code>.json` and one
  line to `site/i18n/languages.json`.
- **The READMEs** in other languages (`README.<code>.md`) are short overviews that link to the English docs; keep
  their meaning in step with `README.md`.
- Security statements must keep their exact meaning in every language: never stronger, never weaker.

## Pull requests

- One topic per pull request, with a description of what changed and why, and how you tested it.
- Keep commits focused; write commit messages that say what the change does for the user.
- Every script carries the `SPDX-License-Identifier: AGPL-3.0-or-later` header; new files should too.
- Version bumps and release tags are done by the maintainers (`tools/release.sh`).

## License

By contributing, you agree that your contribution is licensed under the project's license,
[AGPL-3.0-or-later](LICENSE).
