Disk full? Run `disk-cleanup -y` (see `--help`). Exit 3 means the rest needs a person, so ask.

`/tmp` shares the root disk. Use one disposable directory per task. For large jobs use `mkdir -p ~/.cache/tmp && mktemp -d ~/.cache/tmp/task.XXXXXXXX`. Set `TMPDIR` to that directory for the job. Remove your scratch when done. Daily cleanup skips open files, Git trees and tasks changed within a week. Preview with `tmp-cleanup --scratch-only`.

Keep Git worktrees in `~/worktrees`. Ask before removing unsaved work. Keep results you need outside scratch.

New repo of mine: add it to `profiles/dev/repos.nix` in dotfiles. Every dev box clones it on its next deploy.

Stop test services when done. Bound background services with `systemd-run --user --collect --property=RuntimeMaxSec=1h --working-directory="$PWD" -- <command>`. Adjust the limit to the task.
