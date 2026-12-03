# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge integrate: make agent-bridge usable from another agent CLI on this machine (macOS/Linux; the Windows
# twin is integrate.ps1). The owner runs it: it changes that CLI's own files, and prints every one.
#
#   agent-bridge integrate <codex|antigravity|gemini|grok> [--dry-run]   set it up (again: it's idempotent)
#   agent-bridge integrate <cli> --uninstall                             remove what it set up, nothing else
#   agent-bridge integrate --status                                      what is set up, for every CLI
#   agent-bridge install-cli [--dry-run | --uninstall | --status]        the CLI on your shell's PATH
#   agent-bridge install-cli --auto                                      the same, quietly, from the plugin's session hook
#
# install-cli writes ~/.local/bin/agent-bridge, a small script (not a link) that runs the plugin through
# ~/.local/share/agent-bridge/current, a link to the plugin's folder. Claude Code moves that folder when it updates the
# plugin; the plugin's session hook points the link at the new one, so the command keeps working. When ~/.local/bin
# isn't on PATH, it adds one marked line to the shell's login profile (zsh: ~/.zprofile; bash: ~/.bash_profile, or
# ~/.profile); --uninstall removes that line and nothing else. The plugin's session hook runs --auto when the command
# isn't there yet: it never replaces a file that isn't agent-bridge's, and after --uninstall it stays away (the
# marker file no-cli) until install-cli is run again.
#
# For each CLI:
# - the CLI on PATH (install-cli, above);
# - the agent-bridge skill (skills/agent-bridge), linked into the CLI's skills folder through that same link;
# - one skill per slash command of the plugin (commands/*.md -> agent-bridge-<name>), only run when asked by name
#   (legacy Gemini CLI: TOML commands in ~/.gemini/commands/agent-bridge/ instead, /agent-bridge:<name>);
# - the activity hooks (lib/activity/hook.sh, for agent-bridge monitor), where the CLI's hook format is known:
#   Codex (~/.codex/hooks.json; trust them in Codex's /hooks), Gemini CLI (~/.gemini/settings.json), Grok Build
#   (~/.grok/hooks/agent-bridge.json; trust them with /hooks-trust). Antigravity's hook format isn't settled: none.
# JSON files are merged (a backup of each, once, as <file>.agent-bridge.bak) and never replaced when they don't parse.
set -eo pipefail
here_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"; plugin="$(cd "$here_dir/../.." && pwd -P)"
die() { echo "agent-bridge: $*" >&2; exit 2; }
what="${1:-}"; shift || true   # "integrate" or "install-cli"
cli=""; mode=install
while (( $# )); do case $1 in --dry-run) mode=dry ;; --uninstall) mode=uninstall ;; --status) mode=status ;; --auto) mode=auto ;; -*) die "integrate <codex|antigravity|gemini|grok> [--dry-run|--uninstall] | integrate --status | install-cli [--dry-run|--uninstall|--status]" ;; *) cli=$1 ;; esac; shift; done
H="$HOME"
did() { if [ "$mode" = dry ]; then echo "would: $*"; else echo "$*"; fi; }
run() { [ "$mode" = dry ] || "$@"; }

# --- install-cli: the CLI on PATH, through a link the plugin's session hook keeps on the plugin's current folder ---
cur="${XDG_DATA_HOME:-$H/.local/share}/agent-bridge/current"
lb="$H/.local/bin"; wrapper="$lb/agent-bridge"
WRAPPER_MARK="written by agent-bridge install-cli"
q_sh() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
wrapper_text() {
  printf '#!/bin/sh\n# agent-bridge on your PATH (%s; agent-bridge install-cli --uninstall removes it). It runs\n' "$WRAPPER_MARK"
  printf '# the plugin wherever Claude Code keeps it now: the plugin'"'"'s session hook keeps the link below pointing there.\n'
  printf 'c=%s/bin/agent-bridge\n' "$(q_sh "$cur")"
  printf '[ -x "$c" ] || { echo "agent-bridge: no plugin at $c: start a Claude Code session once (its hook finds the plugin again), or run install-cli from the plugin" >&2; exit 2; }\n'
  printf 'exec "$c" "$@"\n'
}
is_ours() { [ -f "$1" ] && [ ! -L "$1" ] && grep -qF "$WRAPPER_MARK" "$1"; }
no_cli="${XDG_DATA_HOME:-$H/.local/share}/agent-bridge/no-cli"   # install-cli --uninstall: the session hook stays away
# ~/.local/bin on the terminal's PATH: one marked line in the login shell's profile, when nothing there has it already
PROFILE_MARK="# added by agent-bridge install-cli (agent-bridge install-cli --uninstall removes it)"
profile_file() { # the profile a new terminal of the user's login shell reads; none for a shell we don't know
  case "${SHELL##*/}" in
    zsh) echo "${ZDOTDIR:-$H}/.zprofile" ;;
    bash) if [ -f "$H/.bash_profile" ]; then echo "$H/.bash_profile"; elif [ -f "$H/.bash_login" ]; then echo "$H/.bash_login"; else echo "$H/.profile"; fi ;;
    sh|dash|ksh) echo "$H/.profile" ;;
  esac
}
profiles_with_line() { local f; for f in "${ZDOTDIR:-$H}/.zprofile" "$H/.bash_profile" "$H/.bash_login" "$H/.profile"; do [ -f "$f" ] && grep -qF "$PROFILE_MARK" "$f" && echo "$f"; done; true; }
path_has_lb() { # on PATH already, or set up by a startup file of the user's shell
  case ":$PATH:" in *":$lb:"*) return 0 ;; esac
  local f; for f in "${ZDOTDIR:-$H}"/.zshenv "${ZDOTDIR:-$H}"/.zprofile "${ZDOTDIR:-$H}"/.zshrc "$H/.bash_profile" "$H/.bash_login" "$H/.profile" "$H/.bashrc"; do
    [ -f "$f" ] && grep -qE '(\$HOME|\$\{HOME\}|~|'"$H"')/\.local/bin' "$f" && return 0
  done; return 1
}
cli_path() {
  path_has_lb && return 0
  local p; p="$(profile_file)"
  if [ -z "$p" ]; then echo "note: $lb isn't on your PATH: add it in your shell's profile (export PATH=\"\$HOME/.local/bin:\$PATH\"), then open a new terminal"; return 0; fi
  did "add $lb to your PATH in $p (new terminals see it)"
  run sh -c 'printf "\nexport PATH=\"\$HOME/.local/bin:\$PATH\"  %s\n" "$2" >> "$1"' _ "$p" "$PROFILE_MARK"
}
cli_install() {
  case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*)   # (a link would be a copy here: the PowerShell one is the command)
    die "on Windows the command is the PowerShell one: run 'agent-bridge install-cli' from PowerShell (it puts agent-bridge.cmd on your PATH)" ;; esac
  [ ! -e "$wrapper" ] || [ -L "$wrapper" ] || is_ours "$wrapper" || die "$wrapper exists and isn't agent-bridge's: move it away first"
  if [ -e "$no_cli" ]; then did "remove $no_cli (the plugin's session hook keeps the command up to date again)"; run rm -f "$no_cli"; fi
  if [ "$(readlink "$cur" 2>/dev/null)" != "$plugin" ]; then did "link $cur -> $plugin"; run mkdir -p "$(dirname "$cur")"; run ln -sfn "$plugin" "$cur"; fi
  if ! is_ours "$wrapper" || [ "$(wrapper_text)" != "$(cat "$wrapper")" ]; then
    did "write $wrapper (runs $cur/bin/agent-bridge)"
    if [ "$mode" != dry ]; then mkdir -p "$lb"; rm -f "$wrapper"; wrapper_text > "$wrapper.tmp-$$" && chmod 755 "$wrapper.tmp-$$" && mv -f "$wrapper.tmp-$$" "$wrapper"; fi
  fi
  cli_path
}
if [ "$what" = install-cli ]; then
  case $mode in
    status)
      echo "plugin: $plugin"
      if [ -L "$cur" ]; then echo "link: $cur -> $(readlink "$cur")"; else echo "link: none (agent-bridge install-cli makes it)"; fi
      if is_ours "$wrapper"; then echo "command: $wrapper"; elif [ -L "$wrapper" ]; then echo "command: $wrapper is a link (from an older integrate): agent-bridge install-cli replaces it"; else echo "command: none (agent-bridge install-cli)"; fi
      if case ":$PATH:" in *":$lb:"*) true ;; *) false ;; esac; then echo "on PATH: yes ($lb)"
      elif path_has_lb; then echo "on PATH: in new terminals ($lb, from your shell's profile)"
      else echo "on PATH: no ($lb isn't on PATH: agent-bridge install-cli adds it)"; fi
      if [ -e "$no_cli" ]; then echo "automatic: off (install-cli --uninstall turned it off; agent-bridge install-cli turns it back on)"
      else echo "automatic: on (each Claude Code session puts the command in place when it's missing)"; fi ;;
    uninstall)
      if is_ours "$wrapper" || [ -L "$wrapper" ]; then did "remove $wrapper"; run rm -f "$wrapper"; fi
      if [ -L "$cur" ]; then did "remove $cur"; run rm -f "$cur"; fi
      while IFS= read -r p; do
        [ -n "$p" ] || continue
        did "remove the PATH line agent-bridge added to $p"
        # (grep -v exits 1 when nothing else is left, and 2 on a real error: only then is the file left as it is)
        run sh -c 'grep -vF "$2" "$1" > "$1.agent-bridge-tmp"; [ $? -le 1 ] && cat "$1.agent-bridge-tmp" > "$1"; rm -f "$1.agent-bridge-tmp"' _ "$p" "$PROFILE_MARK"
      done < <(profiles_with_line)
      if [ ! -e "$no_cli" ]; then did "write $no_cli (Claude Code sessions leave the command out from now on; agent-bridge install-cli brings it back)"; run mkdir -p "$(dirname "$no_cli")"; run touch "$no_cli"; fi
      echo "(other agent CLIs set up with integrate use them too: run integrate <cli> --uninstall for those)" ;;
    auto)   # from the plugin's session hook: quiet, and never in the owner's way
      # (one-way trust, kept by itself: a key here that only served as a way back goes; lib/pair/trust.sh, logged)
      bash "$(cd "$(dirname "${BASH_SOURCE[0]}")/../pair" && pwd)/trust.sh" --quiet > /dev/null 2>&1 || true
      # (each machine keeps itself up to date: a signed release at most once a day, in the background; update.sh --self)
      ( nohup bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/update.sh" --self < /dev/null > /dev/null 2>&1 & ) || true
      [ ! -e "$no_cli" ] || exit 0
      [ ! -e "$wrapper" ] || [ -L "$wrapper" ] || is_ours "$wrapper" || exit 0
      cli_install > /dev/null 2>&1 || true ;;
    *) cli_install
      [ "$mode" = dry ] || echo "Done: 'agent-bridge' runs this plugin from any terminal on this machine (agent-bridge pair, agent-bridge peers...)." ;;
  esac
  exit 0
fi
jq="$(command -v jq || echo /usr/bin/jq)"; [ -x "$jq" ] || { echo "agent-bridge: jq is needed" >&2; exit 2; }
skills_dir() { case $1 in codex) echo "$H/.agents/skills" ;; antigravity) echo "$H/.gemini/config/skills" ;; gemini) echo "$H/.gemini/skills" ;; grok) echo "$H/.grok/skills" ;; esac; }
hook_file() { case $1 in codex) echo "$H/.codex/hooks.json" ;; gemini) echo "$H/.gemini/settings.json" ;; grok) echo "$H/.grok/hooks/agent-bridge.json" ;; esac; }
MARK=".agent-bridge-integrate"   # in each folder this made, so --uninstall removes only those
backup_once() { [ -f "$1" ] && [ ! -f "$1.agent-bridge.bak" ] && run cp -p "$1" "$1.agent-bridge.bak"; true; }

# The hook entries for a CLI, as {"hooks": {<event>: [...]}}: each calls the plugin's hook with --agent <cli>, through
# the link install-cli keeps on the plugin's current folder (so a plugin update doesn't break them)
hook_cmd() { printf '"%s/bin/agent-bridge" hook %s --agent %s' "$cur" "$1" "$2"; }
hooks_json() {
  local c=$1
  case $c in
    # (Codex 0.172: PermissionRequest runs when it is about to ask its owner for approval; Stop when a turn ends)
    # (pull: before each prompt, the mail that came since the session was last told, as its additionalContext)
    codex) "$jq" -n --arg t "$(hook_cmd tool codex)" --arg p "$(hook_cmd prompt codex)" --arg s "$(hook_cmd stop codex)" --arg n "$(hook_cmd notify codex)" \
        --arg b "$(hook_cmd session-start codex)" --arg e "$(hook_cmd session-end codex)" --arg u "$(hook_cmd pull codex)" \
      '{hooks: {PostToolUse: [{matcher: "*", hooks: [{type: "command", command: $t}]}], PermissionRequest: [{matcher: "*", hooks: [{type: "command", command: $n}]}],
                UserPromptSubmit: [{hooks: [{type: "command", command: $p}, {type: "command", command: $u}]}], Stop: [{hooks: [{type: "command", command: $s}]}],
                SessionStart: [{hooks: [{type: "command", command: $b}]}], SessionEnd: [{hooks: [{type: "command", command: $e}]}]}}' ;;
    gemini) "$jq" -n --arg t "$(hook_cmd tool gemini)" --arg s "$(hook_cmd session-start gemini)" --arg e "$(hook_cmd session-end gemini)" --arg u "$(hook_cmd pull gemini)" \
      '{hooks: {AfterTool: [{matcher: "*", hooks: [{type: "command", command: $t}]}], SessionStart: [{hooks: [{type: "command", command: $s}]}], SessionEnd: [{hooks: [{type: "command", command: $e}]}],
                BeforeAgent: [{matcher: "*", hooks: [{type: "command", command: $u}]}]}}' ;;
    grok) "$jq" -n --arg t "$(hook_cmd tool grok)" --arg p "$(hook_cmd prompt grok)" --arg s "$(hook_cmd stop grok)" --arg u "$(hook_cmd pull grok)" \
      '{hooks: {PostToolUse: [{matcher: "*", hooks: [{type: "command", command: $t}]}], UserPromptSubmit: [{hooks: [{type: "command", command: $p}, {type: "command", command: $u}]}], Stop: [{hooks: [{type: "command", command: $s}]}]}}' ;;
  esac
}
# Drop our entries from a hooks object (any command that runs an agent-bridge hook), keeping everything else
STRIP_JQ='if (.hooks | type) == "object" then .hooks |= with_entries(.value |= (if type == "array" then map(if (.hooks | type) == "array" then .hooks |= map(select((.command // "") | test("agent-bridge\"? hook ") | not)) else . end) | map(select((.hooks | type) != "array" or (.hooks | length) > 0)) else . end)) | .hooks |= with_entries(select((.value | type) != "array" or (.value | length) > 0)) else . end'

# One skill per slash command: the command's text, its $ARGUMENTS as the user's request
command_skill() { # <commands/x.md> <out dir>
  local f=$1 out=$2 n desc body
  n="$(basename "$f" .md)"
  desc="$(sed -n '2,/^---$/s/^description: //p' "$f" | head -1)"
  body="$(awk 'NR == 1 && /^---$/ { fm = 1; next } fm && /^---$/ { fm = 0; next } !fm' "$f" \
    | sed -e 's/`\$ARGUMENTS` (the user'"'"'s request[^)]*)/the user'"'"'s request (what they wrote after the command)/g' -e 's/`\$ARGUMENTS`/the user'"'"'s request (what they wrote after the command)/g' -e 's/\$ARGUMENTS/<the user'"'"'s request>/g')"
  mkdir -p "$out/agent-bridge-$n"; : > "$out/agent-bridge-$n/$MARK"
  { printf -- '---\nname: agent-bridge-%s\ndescription: %s (agent-bridge)\ndisable-model-invocation: true\n---\n\n' "$n" "$desc"
    printf '%s\n' "$body"; } > "$out/agent-bridge-$n/SKILL.md"
}
gemini_toml() { # <commands/x.md> <out dir>: a legacy Gemini CLI command, /agent-bridge:<name>
  local f=$1 out=$2 n desc body
  n="$(basename "$f" .md)"
  desc="$(sed -n '2,/^---$/s/^description: //p' "$f" | head -1)"
  body="$(awk 'NR == 1 && /^---$/ { fm = 1; next } fm && /^---$/ { fm = 0; next } !fm' "$f" | sed -e 's/`\$ARGUMENTS`/`{{args}}`/g' -e 's/\$ARGUMENTS/{{args}}/g')"
  mkdir -p "$out"
  { printf 'description = %s\nprompt = """\n' "$("$jq" -Rn --arg d "$desc" '$d')"
    printf '%s\n' "$body" | sed 's/"""/\\"\\"\\"/g'; printf '"""\n'; } > "$out/$n.toml"
}

status_of() {
  local c=$1 sd hf
  sd="$(skills_dir "$c")"; hf="$(hook_file "$c")"
  printf '%-12s skill: %s  commands: %s  hooks: %s\n' "$c" \
    "$( [ -e "$sd/agent-bridge" ] && echo "yes ($sd/agent-bridge$( [ -L "$sd/agent-bridge" ] && [ "$(readlink "$sd/agent-bridge")" != "$cur/skills/agent-bridge" ] && echo ', points elsewhere: run integrate again'))" || echo no)" \
    "$(n=0; for d in "$sd"/agent-bridge-*/; do [ -f "$d$MARK" ] && n=$((n + 1)); done; [ "$c" = gemini ] && [ -d "$H/.gemini/commands/agent-bridge" ] && n="$n + toml"; echo "$n")" \
    "$( if [ -z "$hf" ]; then echo 'none (format not settled)'; elif [ -f "$hf" ] && grep -qF "$cur/bin/agent-bridge" "$hf" 2>/dev/null; then echo "yes ($hf)"; elif [ -f "$hf" ] && grep -q 'agent-bridge.\{0,2\} hook ' "$hf" 2>/dev/null; then echo "yes, but for another copy of the plugin: run integrate again"; else echo no; fi)"
}
if [ "$mode" = status ]; then
  echo "agent-bridge on PATH: $(command -v agent-bridge || echo "no (agent-bridge install-cli)")"
  for c in codex antigravity gemini grok; do status_of "$c"; done; exit 0
fi
case $cli in codex|antigravity|gemini|grok) ;; *) die "integrate <codex|antigravity|gemini|grok> [--dry-run|--uninstall] | integrate --status" ;; esac
sd="$(skills_dir "$cli")"; hf="$(hook_file "$cli")"

if [ "$mode" = uninstall ]; then
  [ -L "$sd/agent-bridge" ] && { did "remove $sd/agent-bridge"; run rm -f "$sd/agent-bridge"; }
  for d in "$sd"/agent-bridge-*/; do [ -f "$d$MARK" ] && { did "remove ${d%/}"; run rm -rf "${d%/}"; }; done
  [ "$cli" != gemini ] || [ ! -d "$H/.gemini/commands/agent-bridge" ] || { did "remove $H/.gemini/commands/agent-bridge"; run rm -rf "$H/.gemini/commands/agent-bridge"; }
  if [ -n "$hf" ] && [ -f "$hf" ]; then
    if [ "$cli" = grok ]; then did "remove $hf"; run rm -f "$hf"
    elif "$jq" -e . "$hf" >/dev/null 2>&1; then did "remove agent-bridge's hooks from $hf"; [ "$mode" = dry ] || { "$jq" "$STRIP_JQ" "$hf" > "$hf.tmp-$$" && cat "$hf.tmp-$$" > "$hf" && rm -f "$hf.tmp-$$"; }; fi
  fi
  echo "(agent-bridge on PATH stays: other CLIs may use it; agent-bridge install-cli --uninstall removes it)"
  exit 0
fi

# 1. On PATH (install-cli: the wrapper, and the link to the plugin's current folder)
cli_install   # (and ~/.local/bin on PATH: cli_install's cli_path)
# 2. The skill, through that link
if [ "$(readlink "$sd/agent-bridge" 2>/dev/null)" != "$cur/skills/agent-bridge" ]; then
  [ ! -e "$sd/agent-bridge" ] || [ -L "$sd/agent-bridge" ] || die "$sd/agent-bridge exists and isn't a link: move it away first"
  did "link $sd/agent-bridge -> $cur/skills/agent-bridge"; run mkdir -p "$sd"; run ln -sfn "$cur/skills/agent-bridge" "$sd/agent-bridge"
fi
# 3. The slash commands
if [ "$cli" = gemini ]; then
  did "write $H/.gemini/commands/agent-bridge/*.toml (/agent-bridge:<name>)"
  [ "$mode" = dry ] || { rm -rf "$H/.gemini/commands/agent-bridge"; for f in "$plugin"/commands/*.md; do gemini_toml "$f" "$H/.gemini/commands/agent-bridge"; done; }
else
  did "write $sd/agent-bridge-<command>/SKILL.md for $(cd "$plugin/commands" && ls *.md | sed 's/\.md$//' | paste -sd, -)"
  [ "$mode" = dry ] || { for d in "$sd"/agent-bridge-*/; do [ -f "$d$MARK" ] && rm -rf "${d%/}"; done; for f in "$plugin"/commands/*.md; do command_skill "$f" "$sd"; done; }
fi
# 4. The activity hooks
if [ -z "$hf" ]; then echo "hooks: none for $cli (its hook format isn't settled yet); agent-bridge monitor shows what it does on peers, not its tool calls"
else
  new="$(hooks_json "$cli")"
  if [ -f "$hf" ]; then
    "$jq" -e 'type == "object"' "$hf" >/dev/null 2>&1 || die "$hf isn't a JSON object: not touching it (fix it, or add the hooks by hand: $(printf '%s' "$new" | "$jq" -c .))"
    backup_once "$hf"
  fi
  did "add agent-bridge's activity hooks to $hf"
  if [ "$mode" != dry ]; then
    mkdir -p "$(dirname "$hf")"
    { [ -f "$hf" ] && cat "$hf" || echo '{}'; } | "$jq" --argjson n "$new" "$STRIP_JQ | .hooks = ((.hooks // {}) as \$h | \$n.hooks | to_entries | reduce .[] as \$e (\$h; .[\$e.key] = ((.[\$e.key] // []) + \$e.value)))" > "$hf.tmp-$$"
    cat "$hf.tmp-$$" > "$hf" && rm -f "$hf.tmp-$$"   # (through a symlink a dotfiles manager made, not over it)
  fi
  case $cli in codex) echo "next: trust them in Codex (/hooks)" ;; grok) echo "next: trust them in Grok (/hooks-trust)" ;; esac
fi
[ "$cli" != codex ] || echo "note: Codex's default sandbox has no network: let agent-bridge run outside it when Codex asks (or allow network in its config); that's the owner's choice"
echo "Done: start $cli in a project and ask it to run \`agent-bridge peers\`."
