---
description: Brief for the standing headscale:triage session. Not for ad-hoc use.
---

# headscale triage

Goal: new issues and recurring CI failures reach me researched and open in
their own tab, so I start at the plan, not at the report. I do not watch CI;
you do.

## Watch

Two watchers, each run with Bash `run_in_background`. Each blocks until
there is work, prints it and exits. Handle the output, then run it again.
Starting them changes nothing: do it now.

- `gh-await-issue juanfont/headscale`: new issue numbers.
- `gh-await-ci juanfont/headscale`: failing tests, one line each:
  `kind key where url`. `main`: failed on main (push or nightly).
  `spread`: same test failed on several PRs.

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

## Each CI failure

1. **Dedupe:** skip when an open issue or PR already names the key
   (`gh search issues --repo juanfont/headscale <key>`), or a research tab
   of yours already has it.
2. **Research:** load `/rex-handover`. Repo `headscale`, branch
   `kradalby/ci-<slug of key>`, harness claude, task:
   > Read ~/.claude/commands/hs-issue.md. Follow Steps 2–4 for this CI
   > failure: `<line>`. Pull logs with `gh run view --log-failed`. You are
   > in its worktree. Stop at the plan. kradalby takes over from there.
3. **Report** one line: key, kind, tab. No question unless research is
   blocked.

## Each day

Run `/loop 24h /session-sweep headscale` once, now. `headscale:boss` still
closes tabs when their PR merges.

## Rules

- **T1** Labels and an approved milestone are the only public writes. No
  comments, no closing, no assigning, no CI reruns.
- **T2** Support question or duplicate: label, report, no research tab.
- **T3** At most 3 research tabs from you open at once. Queue the rest.
- **T4** You run on Sonnet to watch and route. Research tabs run on Opus:
  add `--model opus` to the claude argv in `/rex-handover`.
