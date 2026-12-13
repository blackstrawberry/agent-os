---
name: harvest
description: List Claude Code feedback memories about THIS repository that the repository's own agent-os records do not cover yet, and promote only the ones the user picks. Read-only on memory; never moves, edits or deletes a memory file.
---

Harvest **Claude Code auto-memory** into this repository's agent-os records. Claude-only:
the core scripts never read `~/.claude` (ADR-0004), so this runs in the session, not in a script.

0. If `.agent-os/` is absent, stop and run initialization first. Refresh the index:
   `sh .agent-os/scripts/reindex.sh` (a stale index makes a recorded trap look `missing`).
1. **Find the memory folder.** Take the repository root (`git rev-parse --show-toplevel`) and
   replace every character that is not an ASCII letter or digit (`A-Z a-z 0-9`) with `-`
   (`C:\work\my.repo` -> `C--work-my-repo`, `/Users/me/repo` -> `-Users-me-repo`).
   The folder is `~/.claude/projects/<that>/memory/` (under `$CLAUDE_CONFIG_DIR` instead of
   `~/.claude` when that is set). Also look for `<that>.*/memory/` there (some folders carry a suffix). None found -> say "no auto-memory for this repository" and stop.
   Several found -> list them and ask which to use.
2. **Candidates** = `*.md` files there (not `MEMORY.md`) whose frontmatter `type` is `feedback`,
   at top level or under `metadata:`. Drop the ones that are not about this repository
   (chat tone, language, how to address the user, other projects) -- list their names once as
   "skipped: not repo-specific". No candidate left -> say "no feedback memory about this
   repository" and stop.
3. **Is it already recorded?** For each candidate run
   `sh .agent-os/scripts/rank.sh -q "<key words of the rule, any language>" -n 3` and open the
   top hit only if it looks related; also search `.agent-os/docs/07_known-risks.md` for the
   rule's key command, file or term. Judge: `covered` (the rule is there), `partial`
   (the incident is there but not the rule), `missing`.
4. **Show one table of `missing` and `partial` only** (list the `covered` file names on one line
   below it): memory file, the rule in one line, status, the proposed destination --
   a rule only -> one line in `07_known-risks.md`; same root cause as an existing error doc ->
   bump its `recurrence` / `last_seen` and add a history row (reaching 3 -> promote it to
   `07_known-risks.md` or a mechanical gate, not just the bump); a costly incident with no doc ->
   a new error doc (`error-log` skill). Then ask which to promote. Stop there if none.
5. **Promote only what the user picked**, following the Recording rules in `CLAUDE.md`.
   Never copy secrets, account ids or personal details from the memory text. Do not edit,
   move or delete the memory file -- the user prunes host memory.
6. Report what was written (paths) and what was left as is.
