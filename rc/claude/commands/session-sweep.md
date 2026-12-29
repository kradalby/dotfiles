---
description: Find finished agent tabs in Rex sessions and ask kradalby which to close
argument-hint: "[rex-session]"
---

Goal: finished agents get closed, so open tabs are open work. Rex
session to sweep: `$ARGUMENTS`.

None named: sweep your own session and every other one in `rex ls`, except
those where `~/.config/ac/standing.json` has another `triage` agent. Read both
lists on each run, since sessions come and go.

## Permanent, never propose

- Every tab in `~/.config/ac/standing.json`.
- Tabs with `alerts` in the name.
- Your own tab.

## Judge each other tab

Load `/rex`. Read the last messages, not only the screen, and check the claims
against `git` and `gh`.

| Verdict  | When                                                            | Do                          |
| -------- | --------------------------------------------------------------- | --------------------------- |
| Finished | Merged, or the question is answered. Nothing is left to do      | Propose close               |
| Parked   | Only my PR review is left, all work pushed                      | Propose close; you track it |
| Stuck    | Waits for my answer for more than a day                         | List it with its question   |
| Shell    | Prompt only, no program, beside an agent                        | Propose close               |
| Working  | Busy, has a background job, or has unpushed or uncommitted work | Leave it, say nothing       |

Not sure? It is working.

## Ask

One question tool call a day, multi-select, one option per verdict. Name each
tab and what stays with me after it closes. Nothing to propose: no question.

## After my yes

1. Append session, tab, PR, open points and the resume command to
   `~/.cache/handover/closed-sessions.md`.
2. Check again that the tab is idle. Changed since you asked: skip it.
3. Close by full block ID: `rex block close <block>`. Worktree and branch stay.
4. Report what you closed and what you skipped.

Close only what I ticked. No merge, push or deploy.
