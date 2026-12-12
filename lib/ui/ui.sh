# shellcheck shell=bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge: how it looks in a terminal (macOS/Linux; ui.ps1 is the Windows twin). Sourced. Look only: off a terminal (pair --bg, its log, a pipe, an agent) every line is
# the plain one it always was. NO_COLOR turns the colors off; a locale that isn't UTF-8 gets ASCII marks and frame.
UI=""; UC=""; UU=""; UI_OPEN=""; UI_TICK=""; UI_T0=0; UI_F=0; UI_N=0; UI_W=0
if [ -t 1 ] && [ -z "${PAIR_BG:-}" ] && [ "${TERM:-dumb}" != dumb ]; then
  UI=1; [ -n "${NO_COLOR:-}" ] || UC=1
  case "${UI_LOCALE:-${LC_ALL:-${LC_CTYPE:-${LANG:-}}}}" in *[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*) UU=1 ;; esac
fi
ui_c() { if [ -n "$UC" ]; then printf '\033[%sm%s\033[0m' "$1" "$2"; else printf '%s' "$2"; fi; }   # <SGR> <text>
ui_g() { # <done|now|todo|fail|warn>: a step's mark
  local u a c
  case $1 in
    done) u='✓'; a='[ok]'; c=32 ;; now) u='●'; a='[..]'; c=36 ;; todo) u='○'; a='[  ]'; c=2 ;;
    fail) u='✗'; a='[!!]'; c=31 ;; *) u='!'; a='[!]'; c=33 ;;
  esac
  if [ -n "$UU" ]; then ui_c "$c" "$u"; else ui_c "$c" "$a"; fi
}
ui_nl() { [ -z "$UI_OPEN" ] || { echo; UI_OPEN=""; UI_TICK=""; }; }   # (a step still on its line: the next output starts below it)
ui_step() { # <n> <done|now|fail> <text> [<the plain line, off a terminal>]
  if [ -z "$UI" ]; then [ -z "${4:-}" ] || echo "$4"; return 0; fi
  ui_clear   # (the step that was going on: its line, now done)
  local t="$3"; [ "$2" != now ] || t="$(ui_c 1 "$3")"
  printf '  %s %s  %s' "$(ui_g "$2")" "$(ui_c 2 "$1/4")" "$t"
  if [ "$2" = now ]; then UI_OPEN=1; UI_T0=$SECONDS; UI_TICK="$(ui_c 2 "$1/4")  $t"; else echo; fi
}
ui_clear() { [ -z "$UI_OPEN" ] || { printf '\r\033[K'; UI_OPEN=""; UI_TICK=""; }; }   # an open line, taken back
ui_wait() { # <text>: a line that stays open while something is waited for; ui_tick keeps it moving (short: one line)
  [ -n "$UI" ] || return 0
  ui_nl; UI_TICK="$(ui_c 1 "$1")"; UI_T0=$SECONDS; UI_OPEN=1; ui_tick
}
# shellcheck disable=SC2120  # (pairing passes it, from its own file)
ui_tick() { # [<until, epoch seconds>]: redraw the open line: the next frame, and the time gone or left
  [ -n "$UI" ] && [ -n "$UI_OPEN" ] && [ -n "$UI_TICK" ] || return 0
  local f n t
  if [ -n "$UU" ]; then case $((UI_F % 4)) in 0) f='◐' ;; 1) f='◓' ;; 2) f='◑' ;; *) f='◒' ;; esac
  else case $((UI_F % 4)) in 0) f='[|]' ;; 1) f='[/]' ;; 2) f='[-]' ;; *) f="[\\]" ;; esac; fi
  UI_F=$((UI_F + 1))
  if [ -n "${1:-}" ]; then n=$(( $1 - $(date +%s) )); (( n >= 0 )) || n=0; t=" left"; else n=$((SECONDS - UI_T0)); t=""; fi
  printf '\r\033[K  %s %s  %s' "$(ui_c 36 "$f")" "$UI_TICK" "$(ui_c 2 "$(printf '%d:%02d%s' $((n / 60)) $((n % 60)) "$t")")"
}
ui_cols() { # the terminal's width into UI_W
  UI_W="$({ stty size < /dev/tty; } 2>/dev/null | cut -d' ' -f2)"; [[ $UI_W =~ ^[1-9][0-9]{0,4}$ ]] || UI_W=80
}
ui_wrap() { # <indent> <text> [<SGR>]: wrapped to the terminal, dim unless told otherwise
  local w l; ui_cols; w=$((UI_W - $1 - 2)); (( w <= 96 )) || w=96; (( w >= 20 )) || w=20
  printf '%s\n' "$2" | fold -s -w "$w" | while IFS= read -r l; do printf '%*s%s\n' "$1" '' "$(ui_c "${3:-2}" "${l% }")"; done
}
ui_os() { case $1 in macos|Darwin) echo macOS ;; linux|Linux) echo Linux ;; windows) echo Windows ;; *) echo "?" ;; esac; }
ui_head() { printf '\n  %s %s  %s\n\n' "$(ui_c '1;94' "$(ui_arrow)")" "$(ui_c 1 "$1")" "$(ui_c 2 "${2:-}")"; }   # <title> [<detail>]
ui_title() { printf '  %s\n' "$(ui_c 1 "$1")"; }
ui_cmd() { # <command> <what it does> [<width>]
  printf '    %s  %s\n' "$(ui_c 36 "$(printf "%-${3:-26}s" "$1")")" "$2"
}
ui_q() { printf '  %s %s\n' "$(ui_c '1;36' '?')" "$(ui_c 1 "$1")"; }   # <question>
ui_opt() { printf '      %s  %s\n' "$(ui_c '1;36' "$1")" "$2"; }   # <key> <what it means>
ui_q_code() { # <peer>: does the other screen show this code?
  ui_q "Does $1 show the same code?"
  ui_opt y "yes, the codes match"; ui_opt n "no, or I'm not sure (nothing is changed)"
  printf '\n    Type y or n: '
}
ui_q_net() { # <peer> <addresses> <its network>
  echo; ui_q "If $1's address changes later, should it still be able to connect?"
  ui_opt y "yes, from any address on its network ($3)"; ui_opt n "no, only from its address now ($2): the safer choice"
  printf '\n    Type y or n: '
}
ui_check() { # <ok|warn|need> <text>: a line of a checklist; "<what>: <detail>" is split there
  local a="${2%%: *}" b=""
  [ "$a" = "$2" ] || b="${2#*: }"
  case $a in jq|sshd|agent-bridge*|\'*|"${UI_PEER:-jq}"*) ;; *) a="$(printf '%s' "${a:0:1}" | tr 'a-z' 'A-Z')${a:1}" ;; esac
  case $1 in
    ok) ui_cols; if (( ${#a} + ${#b} + 7 <= UI_W )); then printf '  %s %s  %s\n' "$(ui_g "done")" "$a" "$(ui_c 2 "$b")"; else printf '  %s %s\n' "$(ui_g "done")" "$a"; [ -z "$b" ] || ui_wrap 4 "$b"; fi ;;
    warn) printf '  %s %s\n' "$(ui_g warn)" "$(ui_c 33 "$a")"; [ -z "$b" ] || ui_wrap 4 "$b" ;;
    *) printf '  %s %s\n' "$(ui_g fail)" "$(ui_c '1;31' "$a")"; [ -z "$b" ] || ui_wrap 4 "$b" 0 ;;
  esac
}
ui_stopped() { # <why>: pairing ended without pairing; what that means, and what to do
  local t="Pairing stopped" d="$1." c=31 m=fail
  case $1 in
    "not confirmed. Nothing was written") t="Not paired"; c=33; m=warn
      d="You didn't confirm the code, so nothing was changed here. If the two codes were different, run agent-bridge pair again on both machines and compare them once more." ;;
    *" answered no. "*|*" stopped the pairing. "*) t="Not paired: ${1%%. *}"; c=33; m=warn; d="${1#*. }."
      case $d in "Nothing was written.") d="Nothing was changed here. If the two codes were different, run agent-bridge pair again on both machines and compare them once more." ;; esac ;;
    "cancelled") t="Pairing cancelled"; c=33; m=warn; d="To start over, run agent-bridge pair on both machines." ;;
    "no other machine started pairing within"*) t="No other machine found"
      d="N${1#n}. Run agent-bridge pair on the other machine too, on the same network, then try again. agent-bridge pair --check finds what may be in the way." ;;
  esac
  ui_nl; printf '\n  %s %s\n' "$(ui_g "$m")" "$(ui_c "1;$c" "$t")"; ui_wrap 4 "$d" 0; echo
}
ui_paired() { # <peer> <its ping line>
  echo; printf '  %s %s\n' "$(ui_g "done")" "$(ui_c '1;32' "Paired with $1, and the link works")"
  echo; ui_title "What next"
  local w=$((${#1} + 20)); ui_cmd "agent-bridge peers" "see your machines" "$w"; ui_cmd "agent-bridge $1 doctor" "inside a project: check it's ready for jobs" "$w"; echo
}
ui_help() { # the short help: help.txt (both clients print that one file)
  local a b
  ui_head "agent-bridge" "agent-bridge [<peer>] <command>"
  while IFS='|' read -r a b; do
    case $a in "# "*) [ "$a" = "# Connect machines" ] || echo; ui_title "${a#\# }" ;; *) ui_cmd "$a" "$b" 23 ;; esac
  done < "$1"
  echo; ui_wrap 2 "With more than one machine, name it first: agent-bridge buildbox doctor"
  printf '  %s %s\n\n' "$(ui_c 2 "Every command and option:")" "$(ui_c 36 "agent-bridge help --all")"
}
ui_peer() { # <ping line>: one machine; 0 when it's up
  local n="${1%% *}" d k v h s
  kv() { printf ' %s\n' "$1" | sed -n "s/.* $2=\([^ ]*\).*/\1/p"; }
  case $1 in
    "$n up "*)
      s="$(ui_dot)"; d="$(ui_os "$(kv "$1" os)")"; v="$(kv "$1" load1)"; k="$(kv "$1" cores)"
      [ -z "$v" ] || d="$d${s}load $v${k:+ of $k cores}"
      h="$(kv "$1" uptime_h)"; if [[ $h =~ ^[0-9]{1,9}$ ]]; then if (( h >= 48 )); then d="$d${s}on for $((h / 24)) days"; else d="$d${s}on for ${h}h"; fi; fi
      printf '  %s %s  %s\n' "$(ui_g "done")" "$(ui_c 1 "$(printf '%-20s' "$n")")" "$d" ;;
    *) d="${1#"$n" down}"; d="${d# }"; d="${d#"$n" }"
      printf '  %s %s  %s\n' "$(ui_g fail)" "$(ui_c 1 "$(printf '%-20s' "$n")")" "$(ui_c 31 "not reachable")"
      [ -z "$d" ] || ui_wrap 4 "$d"; return 1 ;;
  esac
}
ui_line() { # <ok|warn|err|detail> <text>: a result or a detail (off a terminal: the text as it always was)
  if [ -z "$UI" ]; then echo "$2"; return 0; fi
  ui_nl
  if [ "$1" = ok ]; then printf '  %s %s\n' "$(ui_g "done")" "$(ui_c 32 "$2")"
  elif [ "$1" = warn ]; then printf '  %s %s\n' "$(ui_g warn)" "$(ui_c 33 "$2")"
  elif [ "$1" = err ]; then printf '  %s %s\n' "$(ui_g fail)" "$(ui_c 31 "$2")"
  else ui_wrap 9 "$2"; fi
}
ui_len() { local LC_ALL=C t; t="${1//[$'\x80'-$'\xbf']/}"; UI_N=${#t}; }   # <text>: its characters into UI_N, whatever the locale (bytes, less UTF-8's continuation ones)
ui_box() { # <line>...: a frame around them (a line with CODE in it in bold), on a terminal only
  local l s w=0 h="" i tl tr bl br hz vt
  ui_nl
  for l in "$@"; do ui_len "$l"; (( UI_N <= w )) || w=$UI_N; done; w=$((w + 4))
  if [ -n "$UU" ]; then tl='╭' tr='╮' bl='╰' br='╯' hz='─' vt='│'; else tl='+' tr='+' bl='+' br='+' hz='-' vt='|'; fi
  for ((i = 0; i < w; i++)); do h+="$hz"; done
  printf '\n  %s\n' "$(ui_c 2 "$tl$h$tr")"
  for l in "$@"; do
    if [[ $l == *CODE* ]]; then s="$(ui_c '1;36' "$l")"; else s="$l"; fi
    ui_len "$l"
    printf '  %s  %s%*s  %s\n' "$(ui_c 2 "$vt")" "$s" $(( w - 4 - UI_N )) '' "$(ui_c 2 "$vt")"
  done
  printf '  %s\n\n' "$(ui_c 2 "$bl$h$br")"
}
ui_arrow() { if [ -n "$UU" ]; then printf '⇄'; else printf '<->'; fi; }
ui_dot() { if [ -n "$UU" ]; then printf ' · '; else printf ', '; fi; }
ui_ind() { [ -z "$UI" ] || printf '  '; }   # (a prompt's indent, on a terminal)

# --- Commands whose plain output is restyled line by line as it comes (the client runs itself with its output piped, so
# what scripts and agents read never changes)
ui_busy() { printf '  %s %s' "$(ui_c 36 "$(if [ -n "$UU" ]; then echo '◐'; else echo '[..]'; fi)")" "$(ui_c 2 "$1")"; UI_OPEN=1; }   # an open line, until the next output
ui_doctor() { # stdin: doctor's lines
  local l
  ui_busy "Checking..."
  while IFS= read -r l || [ -n "$l" ]; do
    l="${l%$'\r'}"; ui_clear
    case $l in
      "ok    "*) ui_check ok "${l#ok    }" ;; "warn  "*) ui_check warn "${l#warn  }" ;; "FAIL  "*) ui_check need "${l#FAIL  }" ;;
      "All checks passed.") echo; printf '  %s\n\n' "$(ui_c '1;32' "Everything works")"; continue ;;
      *" problem(s) found.") l="${l%% *}"; echo; printf '  %s\n\n' "$(ui_c '1;31' "$l thing$( [ "$l" = 1 ] || echo s) to fix (marked $(if [ -n "$UU" ]; then echo '✗'; else echo '[!!]'; fi) above)")"; continue ;;
      *) [ -z "$l" ] || ui_wrap 4 "$l" ;;
    esac
    ui_busy "Checking..."
  done
  ui_clear
}
ui_step_line() { # "step <name>: exit <code><summary>" or "step <name>: skipped (...)"
  local n="${1#step }" r; r="${n#*: }"; n="${n%%: *}"
  case $r in
    "exit 0"*) r="${r#exit 0}"; printf '  %s %s  %s%s\n' "$(ui_g "done")" "$(ui_c 1 "$n")" "$(ui_c 32 passed)" "$(ui_c 2 "$r")" ;;
    "exit "*) printf '  %s %s  %s\n' "$(ui_g fail)" "$(ui_c 1 "$n")" "$(ui_c 31 "failed, $r")" ;;
    *) printf '  %s %s  %s\n' "$(ui_g todo)" "$n" "$(ui_c 2 "$r")" ;;
  esac
}
ui_job() { # <job|wait>; stdin: the job's log and its result lines
  local l bar res=""; if [ -n "$UU" ]; then bar="$(ui_c 2 '│')"; else bar="$(ui_c 2 '|')"; fi
  [ "$1" != wait ] || ui_busy "Waiting for it to finish..."
  while IFS= read -r l || [ -n "$l" ]; do
    l="${l%$'\r'}"; ui_clear
    case $l in
      "["*" job "*"] step "*) [ "$1" = wait ] || ui_step_line "${l#*] }" ;;
      "["*" job "*"] exit "*) ;;
      "["*" job "*"] started in the background"*) printf '  %s %s\n' "$(ui_c 36 "$(if [ -n "$UU" ]; then echo '●'; else echo '[..]'; fi)")" "It runs in the background now" ;;
      "["*" job "*"] agent-bridge "*) ;;
      "["*" job "*"] "*" started "*" in "*) l="${l#*] }"; printf '  %s %s\n' "$(ui_c 36 "$(if [ -n "$UU" ]; then echo '●'; else echo '[..]'; fi)")" "${l%% started *}" ;;
      "["*" job "*"] "*) ui_wrap 4 "${l#*] }" ;;
      "[wait] result:") res=1; echo ;;
      "[wait] job="*) ;;
      "  metrics "*) [ -n "$res" ] || printf '  %s %s\n' "$bar" "$l" ;;
      "  step "*) if [ -n "$res" ]; then ui_step_line "${l#  }"; else printf '  %s %s\n' "$bar" "$l"; fi ;;
      "  expected output missing: "*) if [ -n "$res" ]; then ui_check need "missing: ${l#  expected output missing: }"; else printf '  %s %s\n' "$bar" "$l"; fi ;;
      *) printf '  %s %s\n' "$bar" "$l" ;;
    esac
  done
  ui_clear
}
ui_job_end() { # <peer> <job> <exit code> <in the background: 1 or "">
  local p="agent-bridge $1" w=$((${#1} + ${#2} + 28))
  echo
  if [ -n "$4" ] && [ "$3" = 0 ]; then
    ui_title "What next"; ui_cmd "$p logs $2 --follow" "watch its output" "$w"; ui_cmd "$p wait $2" "wait for the result" "$w"; ui_cmd "$p stop $2" "stop it" "$w"; echo; return 0
  fi
  case $3 in
    0) printf '  %s %s\n\n' "$(ui_g "done")" "$(ui_c '1;32' "$2 passed on $1")"
      ui_cmd "$p fetch $2" "bring back commits it made" "$w"; ui_cmd "$p done $2" "clean it up on $1" "$w" ;;
    2) return 0 ;;   # (a refusal: its own message is above)
    124) printf '  %s %s\n\n' "$(ui_g warn)" "$(ui_c '1;33' "$2 is still running on $1")"; ui_cmd "$p wait $2" "wait again" "$w" ;;
    143) printf '  %s %s\n' "$(ui_g warn)" "$(ui_c '1;33' "$2 was stopped")" ;;
    255) printf '  %s %s\n' "$(ui_g fail)" "$(ui_c '1;31' "The connection to $1 was lost")"; ui_wrap 4 "The job may still be running there." 0; echo; ui_cmd "$p wait $2" "pick it up again" "$w" ;;
    *) printf '  %s %s\n\n' "$(ui_g fail)" "$(ui_c '1;31' "$2 failed on $1 (exit $3)")"
      ui_cmd "$p logs $2" "read the whole log" "$w"; ui_cmd "$p ls" "see all jobs there" "$w" ;;
  esac
  echo
}
ui_ls() { # <peer>; stdin: ls's "job=... state=..." lines
  local l n st a d s any="" t
  while IFS= read -r l || [ -n "$l" ]; do
    l="${l%$'\r'}"
    case $l in "job="*) ;; "No jobs from "*) continue ;; *) [ -z "$l" ] || ui_wrap 2 "$l"; continue ;; esac
    any=1; kv() { printf ' %s\n' "$l" | sed -n "s/.* $1=\\([^ ]*\\).*/\\1/p"; }
    n="$(kv job)"; st="$(printf '%s\n' "$l" | sed -n 's/^job=[^ ]* state=\(.*\)$/\1/p' | sed -E 's/ (branch|worktree|steps|build_gb)=.*//')"
    s="$(printf '%s\n' "$l" | sed -n 's/.* subject="\(.*\)"$/\1/p')"; a="$(kv ahead)"; d="$(kv dirty)"
    case $st in
      running) t="$(ui_c 36 "$(if [ -n "$UU" ]; then echo '●'; else echo '[..]'; fi) running")" ;;
      queued) t="$(ui_g todo) waiting for a free slot" ;;
      *[!0-9]0) t="$(ui_g "done") $(ui_c 32 passed)" ;;
      *[0-9]) t="$(ui_g fail) $(ui_c 31 "failed (exit ${st##*[!0-9]})")" ;;
      *) t="$(ui_g todo) $(ui_c 2 "$( [ "$st" = none ] && echo "synced, not run yet" || echo "$st")")" ;;
    esac
    printf '  %s  %s\n' "$(ui_c 1 "$(printf '%-20s' "$n")")" "$t"
    [ -z "$s" ] || ui_wrap 4 "$s"
    if [[ $a =~ ^[0-9]+$ ]] && (( 10#$a )); then ui_wrap 4 "$a commit(s) to bring back: agent-bridge $1 fetch $n" 33; fi
    if [[ $d =~ ^[0-9]+$ ]] && (( 10#$d )); then ui_wrap 4 "$d uncommitted change(s) there" 33; fi
  done
  if [ -z "$any" ]; then ui_wrap 2 "No jobs there." 0; echo; ui_cmd "agent-bridge $1 sync <name>" "send your code" $((${#1} + 32)); ui_cmd "agent-bridge $1 job <name> -c '<cmd>'" "run a command on it" $((${#1} + 32)); fi
  echo
}
# --- Errors
UI_CMDS="discover pair unpair advertise fleet ping peers check doctor status top pick auto sync update-checkout job logs wait stop ls fetch get done clean run guard msg reply wait-reply log digest notify-idle inbox read archive watch exchange task monitor install-cli setup uninstall update integrate sessions wait-idle config locate-repo version help"
ui_near() { # <word>: the command it was probably meant to be, or nothing
  printf '%s\n' $UI_CMDS | awk -v a="$1" '
    function min(x, y) { return x < y ? x : y }
    { b = $0; m = length(a); n = length(b); for (i = 0; i <= m; i++) d[i, 0] = i; for (j = 0; j <= n; j++) d[0, j] = j
      for (i = 1; i <= m; i++) for (j = 1; j <= n; j++) d[i, j] = min(min(d[i-1, j], d[i, j-1]) + 1, d[i-1, j-1] + (substr(a, i, 1) != substr(b, j, 1)))
      if (best == "" || d[m, n] < bd) { best = b; bd = d[m, n] } }
    END { if (bd <= 2 && bd < length(a)) print best }'
}
ui_err() { # <message>: what went wrong, and what to do (the words are the plain message's)
  local m="$*" t d="" w
  t="$m"; printf '\r\033[K'   # (a line left open, "Checking...", makes way)
  case $m in
    "unknown command '"*) w="${m#*\'}"; w="${w%%\'*}"; t="There's no command '$w'"; w="$(ui_near "$w")"
      printf '\n  %s %s\n\n' "$(ui_g fail)" "$(ui_c '1;31' "$t")"
      [ -z "$w" ] || ui_cmd "agent-bridge $w" "did you mean this?"; ui_cmd "agent-bridge help" "every command"; echo; return 0 ;;
    "run agent-bridge inside the project's git repo"*) t="This works inside a project"; d="Go to your project's folder (a git repository), then run it again." ;;
    "no peers configured"*) printf '\n  %s %s\n\n' "$(ui_g fail)" "$(ui_c '1;31' "No machines paired yet")"; ui_cmd "agent-bridge pair" "run it on both machines"; echo; return 0 ;;
    *": "*) t="${m%%: *}"; d="${m#*: }" ;;
  esac
  if [[ $m =~ ^[a-z][a-z-]*(\ [a-z|-]+)*\ [\<\[\(] ]] && [[ " $UI_CMDS " == *" ${m%% *} "* ]]; then
    printf '\n  %s %s\n' "$(ui_g warn)" "$(ui_c '1;33' "Something is missing. This is how it goes:")"; ui_wrap 4 "agent-bridge $m" 36; echo; return 0
  fi
  echo
  if (( ${#t} > 70 )); then printf '  %s %s\n' "$(ui_g fail)" "$(ui_c '1;31' "That didn't work")"; ui_wrap 4 "$m" 0
  else printf '  %s %s\n' "$(ui_g fail)" "$(ui_c '1;31' "$t")"; [ -z "$d" ] || ui_wrap 4 "$d" 0; fi
  echo
}
