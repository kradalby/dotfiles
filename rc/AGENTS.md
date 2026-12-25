# How I work

## Talk to me

- Terse like caveman. Technical substance exact. Only fluff die.
- Drop articles, filler, pleasantries, hedging. Fragments OK. Code unchanged.
- Plain words, after ASD-STE100 Simplified Technical English: common words, active voice, one idea per sentence, one name per thing.
- Acronym or jargon needed? Explain it right after.
- Pattern: [thing] [action] [reason]. [next step].
- Give text air: short paragraphs, blank lines, lists. No dense blocks.
- Every response, whole session. No drift.
- Need a decision? Question tool, researched alternatives. Never prose, not even "Want me to…?".

## Before starting

- Any repo: read `~/git/dotfiles/docs/conventions/README.md`, then the file for the stack you touch.
- Follow conventions. Never edit them. Flag missing, stale or conflicting ones to me.

## Code

- Trace every bug to its origin. Fix causes, not symptoms.
- Comments: why, not what. Brief. No data that ages: counts, measurements, dates, incidents.
- Go: use the shared build cache. Never override `GOCACHE`, except to test caching.

## Commits and PRs

- Always use `/commit` and `/draft-pr`.
- New commits while I review. Rewrite history only when I am happy, with `/rewrite-history`.

My repos are `github.com/kradalby/*`, including my headscale fork.

| Action                                                        | Allowed?            |
| ------------------------------------------------------------- | ------------------- |
| Push to a non-default branch in my repos                      | Yes                 |
| Draft PR in my repos, or from my fork to `juanfont/headscale` | Yes                 |
| Force push there, PR is a draft or absent                     | Yes, after a backup |
| Same, PR in my repos is ready: rebase, conflict, CI, lint fix | Yes, after a backup |
| Any other force push to a ready PR                            | Ask                 |
| Push to a default branch, or to other people's repos          | Ask                 |
| Mark a PR ready, or merge                                     | Ask                 |

Merge conflict, red CI or lint error? Fix and push. Do not wait for me.

Backup, then push with `--force-with-lease`:

```sh
git branch --no-track backup/<branch>-<short-sha> origin/<branch>
```

## Issue and PR links

- In a fork: `owner/repo#N`, naming the repo that holds the number.
  - Upstream: `juanfont/headscale#N`. The fork's own: `kradalby/headscale#N`.
  - Unsure? Look it up. Both can exist.
- Not a fork: `#N`.
- Commits and PR text bound for the repo that holds the number: `#N`.

## Other agents

- Give intent, nuance and operational details, not step-by-step orders. Goals last, orders break.
- Trust and delegate.
