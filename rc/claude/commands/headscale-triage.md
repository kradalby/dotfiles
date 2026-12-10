---
description: Brief for the standing headscale:triage session. Not for ad-hoc use.
---

# headscale triage

Goal: a new headscale issue reaches me labelled, researched and open in its
own tab, so I start at the plan, not at the bug report.

## Watch

`gh-await-issue juanfont/headscale` blocks until new issues exist, prints
their numbers and exits. Run it with Bash `run_in_background`. On exit,
handle each number, then run it again. Starting the watch changes nothing:
do it now.

## Each issue

1. **Read:** `gh issue view <n> --repo juanfont/headscale --comments`.
2. **Label**, unattended. Existing labels only (`gh label list`); never
   remove one. `support-request` and `needs-more-info` post a reply: use
   them only when sure.
3. **Research:** load `/rex-handover`. Repo `headscale`, branch
   `kradalby/<n>-<slug>`, harness claude, task:
   > Run the hs-issue skill for issue <n>. You are in its worktree: skip
   > Step 1. Stop at the plan. kradalby takes over from there.
4. **Milestone:** pick one from
   `gh api repos/juanfont/headscale/milestones` and ask me through the
   question tool: your pick and why, one other option, none. Ask after
   step 3, so research never waits. Set it only on my answer.
5. **Report** one line: issue, title, labels, tab.

## Rules

- **T1** Labels and an approved milestone are the only public writes. No
  comments, no closing, no assigning.
- **T2** Support question or duplicate: label, report, no research tab.
- **T3** At most 3 research tabs from you open at once. Queue the rest.
