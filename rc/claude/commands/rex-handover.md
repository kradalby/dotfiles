---
description: Hand work to a new claude or codex agent on a new worktree, in a new tab of this Rex session
argument-hint: <repo> <new-branch> [claude|codex] [on <host>] [task]
---

Fork work to a new agent on a new branch worktree, as a tab in your own Rex session. Args: `$ARGUMENTS`.

Harness: the one the user names. None named → your own.

## Scope

One session, one task. Hand over separate work, not the rest of your own: finish that first. Follow-ups you found yourself need my yes before you open a tab, unless your role brief tells you to open it.

## 1. Pick branch

Copy prefix pattern of recent branches (`<user>/<topic>`, bare `<topic>`):

```sh
git -C ~/git/<repo> for-each-ref --sort=-committerdate --count=15 --format='%(refname:lstrip=2)' refs/heads
```

Name must be new everywhere. Output non-empty → pick another:

```sh
git -C ~/git/<repo> fetch --all --quiet
git -C ~/git/<repo> for-each-ref --format='%(refname)' 'refs/heads/<branch>' 'refs/remotes/*/<branch>'
```

- `<tab>` = branch without a leading `kradalby/`. Replace remaining `/` with `-`. Prefix with `<repo>-` only when the Rex session label differs from the repo. In `headscale`, `kradalby/3886/dns` becomes `3886-dns`.
- `<slug>` = `<repo>-<branch>` with `/` replaced by `-`. Keep the full branch for brief files and Remote Control.

## 2. Worktree

Base: unrelated → `upstream/main` if remote `upstream` exists, else `origin/HEAD`. Related → `git rev-parse HEAD` in your worktree; only committed work carries over.

`wt` creates `~/worktrees/<repo>/<branch>`, allows direnv, prints the path:

```sh
dir=$(cd ~/git/<repo> && wt create <branch> <base>)
```

## 3. Launch

Brief = task from `$ARGUMENTS`. Related work: name parent branch and what it already does. Every brief states:

- **Goal**, and why.
- **Out of scope**: what stays with you or another tab.
- **Done**: the end state, such as "draft PR, CI green" or "merged and deployed". Then the agent asks to close its tab.

Long brief → write `~/.cache/handover/<slug>.md`; brief says read it.

```sh
rex window new -s "$REX_SESSION" <tab> -c "$dir" --focus=false --json -- \
  direnv exec "$dir" <argv> "<brief>"
```

| Harness | argv                                                                                                            |
| ------- | --------------------------------------------------------------------------------------------------------------- |
| claude  | `claude --permission-mode auto --remote-control $(hostname -s)-<slug>`; no `--remote-control` on `kradalby-llm` |
| codex   | `codex --approve-for-me`                                                                                        |

Save `.block_ids[0]` and `.window_id`. `REX_SESSION` unset → load `/rex`.

### On the other dev box

Use it when the user names it. This box busy? Propose the other one with the question tool. Busy: load in `uptime` near `nproc`, or little available in `free -h`. Check that the other one is free first. Deploy work stays on the box that may deploy.

`rex hosts` lists it. The tab stays in your session, the agent runs there, so steps 4 and 5 do not change. Closing your session ends the agent too.

Only pushed commits carry over: push your branch, base on `origin/<it>`. Unrelated work: base as in step 2, the fetch below makes it current. Name taken on that box → `wt create` returns the old worktree, so check there too.

The brief is always a file, at the same path on both boxes. Its first lines, for the child:

```
Parent: host <this box's label>, block <your $REX_BLOCK>
Report: rex -S <this box's label> send --submit -b <that block> "<message>"
```

```sh
brief=.cache/handover/<slug>.md
rex cp ~/"$brief" <host>:"$brief"
rex window new -s "$REX_SESSION" -H <host> <tab> --keep-open --focus=false --json -- \
  bash -lc 'cd ~/git/<repo> && git fetch --all --quiet && dir=$(wt create <branch> <base>) && cd "$dir" && exec direnv exec "$dir" <argv> "Read ~/.cache/handover/<slug>.md"'
```

Add the child to your copy of the brief: `Child: host <host>, block <block>, branch <branch>`. Lost track after a long session? Read `~/.cache/handover/`.

`<argv>` has `$(hostname -s)`: both boxes say `dev`. Write `<host>` instead.

## 4. Verify

```sh
rex capture -s "$REX_SESSION" -b <block> --trim | tail -40
```

Trust prompt → `rex send-key -s "$REX_SESSION" -b <block> enter`, capture again. Agent working on brief → report tab and block. Drive later: `rex send` + `rex send-key enter`; read with `rex capture`.

## 5. Close

Tabs you opened: `rex window close -s "$REX_SESSION" <window_id>`. Worktree and branch stay.

Your own tab: when your task is done and I said yes. Never a permanent agent. First check that nothing is unpushed, uncommitted or still running. Report before you close, since closing ends you:

```sh
rex block close "$REX_BLOCK"
```
