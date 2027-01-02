## Dev box

- Disk full? Run `disk-cleanup -y` (see `--help`). Exit 3 means the rest needs a person, so ask.
- Git worktrees live in `~/worktrees`. Ask before removing unsaved work.
- New repo of mine: add it to `profiles/dev/repos.nix` in dotfiles. Every dev box clones it on its next deploy.

### GitHub

- `gh` and `git` use this box's token: listed `kradalby` repos, no settings, no secrets.
- No token here opens a pull request in another owner's repo, `juanfont/headscale` included. Push the branch to the fork, then give me `https://github.com/<owner>/<repo>/compare/main...kradalby:<branch>?expand=1`.
- `gh pr checks` fails on a private repo: the token cannot read checks. Use `garnixlogs`, or `gh run list --commit <sha>`.

### Other dev box

- `rex hosts` lists it. `rex -S <host> ls`, `capture` and `send` read and drive its sessions. New work there: `/rex-handover`.
- Same user, same work. Sync code through git, not `rex cp`.
- Its rights are not yours. Refused here? Ask me, never go through the other box.

### Scratch

- `/tmp` shares the root disk. One disposable directory per task. Remove it when done.
- Large jobs: `mkdir -p ~/.cache/tmp && mktemp -d ~/.cache/tmp/task.XXXXXXXX`. Set `TMPDIR` to it.
- Keep results you need outside scratch.
- Daily cleanup skips open files, Git trees and tasks changed within a week. Preview: `tmp-cleanup --scratch-only`.

### Services

Stop test services when done. Bound background services, with a limit that fits the task:

```sh
systemd-run --user --collect --property=RuntimeMaxSec=1h --working-directory="$PWD" -- <command>
```
