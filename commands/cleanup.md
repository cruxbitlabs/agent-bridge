---
description: End-of-session cleanup for agent-bridge jobs, build folders, messages and status
argument-hint: "[peer]"
---

Use the agent-bridge skill (workflow W7). Peer: `$ARGUMENTS` (or every peer in `agent-bridge config`, one by one).

1. `agent-bridge <peer> ls`. For each job you made in this session that is merged or abandoned: `agent-bridge <peer>
   done <job>`. If `done` refuses because of commits you haven't fetched, `fetch` them first; never use `--force`
   without telling the user what would be lost and getting their OK.
2. `agent-bridge <peer> clean` (a dry run): show the user what it would remove. Run `clean --apply` only for what is
   clearly finished. Jobs active in the last 2 hours are kept: another agent may be using them.
3. `agent-bridge archive` (read messages) and `agent-bridge status --clear`.
4. Report what was removed and what was kept, with the reason for each kept item.
