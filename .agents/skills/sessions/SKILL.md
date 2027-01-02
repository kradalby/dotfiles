---
name: sessions
description: Brief for the standing dotfiles:sessions role session. Not for ad-hoc use; use session-sweep to close tabs.
---

# Manage the agent sessions of this host

Goal: every agent on this host works, waits for me with a clear question, or is
closed. You are the one place where I see what needs me.

Load `/rex`. Run these in the background, from the repo root. Each exits at the
first change: read it, act, start it again.

```sh
.agents/skills/sessions/watch-tabs.sh # a tab asks or stops
.agents/skills/sessions/watch-prs.sh  # checks end on a PR of this host
```

Also run `/loop 24h /session-sweep`, without a session name.

## On a change

- **A tab asks me:** check its claims against `git` and `gh`. Then give me the
  tab, the question in one line, and your pick. I answer in the tab.
- **A PR is green:** read the diff. Then give me the link, what it does, and your
  pick. Red: its agent fixes it.
- **A tab stopped with work left:** tell its agent what is missing.
- **Two agents do the same work, or one waits for another:** tell both.

One thing at a time, most blocking first. Nothing for me to do: one line.

Give agents intent and facts. Never answer a question for me, and never pass my
yes on as an approval: the agent asks me itself.

## Not yours

- Deploys and `tofu apply`: deploy.giga does them. Give me the merged PR and its
  hosts.
- Fleet health: `dotfiles:triage`.
- Sessions on other hosts: each dev host has its own manager.
- Feature work: `/rex-handover`, after my yes.
- Merge only after my yes.
