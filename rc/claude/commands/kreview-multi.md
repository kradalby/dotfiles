---
description: Code review of a branch or PR by Claude and OpenAI models at once, merged into one report
argument-hint: "[N agents] [for 2 hours] [review scope]"
---

Use `$ARGUMENTS` for scope, reviewer count, and duration. Route by the calling model:

| Caller | Upper right pane | Lower right pane | Native subagent                             |
| ------ | ---------------- | ---------------- | ------------------------------------------- |
| Claude | Astra            | Sol              | Opus if calling from Fable, otherwise Fable |
| OpenAI | Fable            | Opus             | Sol if calling from Astra, otherwise Astra  |

Resolve the latest available version of each family at launch. Give every reviewer at least high effort. Match higher caller effort where supported. Run Claude models in Claude Code. Launch Sol in Codex. For Astra's pane, prefer `opencode mini -m <provider/model>#<effort>`. Fall back to Codex if Mini cannot run the selected Astra at the required effort.

Start every pane reviewer auto-approving, since nobody watches the panes and a prompt stalls the review: `claude --permission-mode auto`, `codex --approve-for-me`. Mini has no approval flag; its configured permissions already allow everything not denied.

Use `/rex` in the caller's worktree. Run `rex split` with `-s "$REX_SESSION" -b "$REX_BLOCK" --split=right -c "$PWD" --focus=false --json`. Take the new pane's `.block_ids[0]` as the anchor for `--split=below`. Start one reviewer in each pane and the same-vendor sibling through native fan-out.

Give each reviewer the same diff and scope. Ask for a full, read-only `/kreview` (`$kreview` in Codex) and a report back. With `N agents`, count the two pane reviewers and the sibling toward N. Divide the remaining slots among them before launch so nested `kreview` fan-out stays within budget. Give extra reviewers distinct angles on the full diff.

For a timed review, give everyone the same wall-clock deadline. Until then, track angles already covered and send finished reviewers back through `kreview` with fresh questions. Collect both pane reports by block ID and the subagent results. Verify findings against the diff, merge duplicates, and report any missing coverage.

Each pane holds a full agent and its memory until closed. Open the two panes once per invocation. For a later review round in the same session, reuse open panes: send `/clear` (`/new` in Codex), then the new brief. Once both reports are collected, or the review is aborted or fails, run `rex block close -s "$REX_SESSION" <id>` for each pane you opened. Never leave reviewer panes behind.
