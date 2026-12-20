Disk full? Run `disk-cleanup -y` (see `--help`). It frees `/tmp` and `/`, cheapest loss first, and stops once `/` is below its limit. Exit 3 means the rest needs a person, so ask.

`/tmp` shares the root disk. Moving scratch to `~/.cache/tmp` does not free space on it.

`[DIRTY]` trees hold unsaved work: ask before removing them.

Scratch under `~/.cache` or `~/*tmp*` can be removed once idle for a week. Keep results you need elsewhere.
