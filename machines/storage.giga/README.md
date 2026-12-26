# storage.giga

VM on core.giga for backups. Runs [tsrestic](https://github.com/kradalby/tsrestic)
as its own tailnet node, `restic-giga`: a client can add to its repository in
Jottacloud, but not delete from it. The relay on core.tjoda serves the same
folders and stays until every client has moved.

`/var/lib/tsrestic` holds the live Jotta login. Lose it, or roll the VM back to
an older snapshot, and the server needs a [new login](#jotta-login), not a
restore. If the node's tailnet key is gone too, it needs a new join key.

## First boot

Follow [Bringing up a guest](../core.giga/README.md#bringing-up-a-guest), with
these steps before the first closure:

1. Infrastructure: `tag:tsrestic`, and grants on `kradalby.no/cap/tsrestic`.
   `tag:monitoring` needs `read` on `jotta/probe` and metrics on
   `kradalby.no/cap/ops`. The test machine needs `read`, `append` and `prune` on
   `jotta/probe`, over `tcp:80` and `tcp:443`.
2. Two join keys, single-use and valid for a day. No rekey: a secret that is written
   anew is readable by this host too.

   ```sh
   authkey kradalby -rotate -commit
   authkey kradalby -tags tag:tsrestic -secret tsrestic-giga-tskey.age -rotate -commit
   ```

3. The Jotta token, as below. The secret holds a placeholder until then.

After boot, `journalctl -u tsrestic` shows the node join as `restic-giga`. The
login happens on the first request to Jotta, at the start.

Do the acceptance test before the merge: until `probe` exists, its alert fires.

## Jotta login

1. Make a "Personal login token" on <https://www.jottacloud.com/web/secure>. It
   works once, so use it nowhere else.
2. `ragenix --rules secrets/secrets.nix -e secrets/tsrestic-giga-jotta.age`,
   commit, deploy. The deploy restarts tsrestic.
3. `journalctl -u tsrestic` must not say `cannot read arrivals`.

## Acceptance test

From the test machine, in the repo root, in one `bash` shell:

```sh
export RESTIC_REPOSITORY=rest:http://restic-giga.dalby.ts.net/jotta/probe/
export RESTIC_PASSWORD_FILE=~/.config/tsrestic-probe # keep it for the next test
[ -e "$RESTIC_PASSWORD_FILE" ] || (umask 077 && openssl rand -hex 32 >"$RESTIC_PASSWORD_FILE")
t=$(mktemp -d) && mkdir "$t/src" && head -c 100M /dev/urandom >"$t/src/data"

restic init # only the first time
restic backup "$t/src"
restic restore latest --target "$t/out" && diff -r "$t/src" "$t/out$t/src" && echo same
restic forget latest                # must fail with 403
restic snapshots latest             # must still show it
nix run .#nixosConfigurations.storage-giga.config.services.tsrestic.package -- \
  prune --password-file "$RESTIC_PASSWORD_FILE" https://restic-giga.dalby.ts.net/jotta/probe
restic check --read-data
rm -r "$t"
```

The prune must end with `tsrestic: prune done`. Its first call may fail while
the certificate is made: run it again.

## Moving a client

Needs a grant of `read` and `append` on `jotta/<folder>` for that client, where
`<folder>` is the `targetHost` of its Jotta job. The password and the snapshots
stay the same.

1. On the client, in its module:

   ```nix
   services.restic.jobs.jotta = {
     repository = "rest:http://restic-giga.dalby.ts.net/jotta/<folder>/";
     pruneOpts = [ ]; # tsrestic refuses a forget from a client
   };
   ```

2. Deploy it. Then on the client:

   ```sh
   restic-jotta snapshots # the old ones too
   systemctl start restic-backups-jotta && restic-jotta snapshots latest
   ```

3. While `tag:backup-client` still opens `svc:restic-jotta` to the client,
   whoever breaks in can delete through the relay. It is protected only without.

To move it back, remove both lines and deploy, with the grant for the relay in
place. Not while `tsrestic prune` runs on the repository: the relay does not know
its hold.
