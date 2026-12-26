# storage.giga

VM on core.giga for backups. Runs [tsrestic](https://github.com/kradalby/tsrestic)
as its own tailnet node, `restic-giga`: a client can add to its repository in
Jottacloud, but not delete from it.

`/var/lib/tsrestic` holds the live Jotta login. Lose it, or roll the VM back to
an older snapshot, and the server needs a new login, not a restore. If the
node's tailnet key is gone too, it needs a new join key.

## Jotta login

1. Make a "Personal login token" on <https://www.jottacloud.com/web/secure>. It
   works once, so use it nowhere else.
2. `ragenix --rules secrets/secrets.nix -e secrets/tsrestic-giga-jotta.age`,
   commit, deploy. The deploy restarts tsrestic.
3. `journalctl -u tsrestic` must not say `cannot read arrivals`.
