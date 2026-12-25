# web.giga

VM on core.giga for public web apps. No public port of its own: gw.giga
terminates TLS and proxies plain HTTP here from `10.60.10.1`. Stateful, so
Incus snapshots it daily; a snapshot is an undo, not a backup.

First boot: [Bringing up a guest](../core.giga/README.md#bringing-up-a-guest).
Needs only `hosts.web-giga` in `secrets/secrets.nix`. An app refuses to start on
an empty dataset: rebuilding this host, restore first (below).

## Adding an app

1. Run it here and add its port to `appPorts` in `default.nix`; the
   firewall admits that port from gw only.
2. State? Create its dataset before the first deploy, then add the name to
   `my.web.stateful` with the files it cannot live without (`state.nix`:
   snapshots and backups):

   ```sh
   zfs create -o mountpoint=/var/lib/<app> rpool/data/<app>
   ```

   The app needs `AssertPathIsMountPoint = "/var/lib/<app>"`, or it starts
   with no data when the dataset is missing. A failed assert alerts nobody:
   step 5 does. Prove a restore (`docs/conventions/services.md`).

3. Get gw its certificate, in the order of
   [gw's README](../gw.giga/README.md).
4. Add the port to `webPorts` in `machines/gw.giga/proxy.nix`.
5. Add a probe of the public name in `machines/core.oracldn/monitoring.nix`,
   and a scrape if the app has metrics.

## Restoring an app

Stop the app, litestream, `sanoid.timer` and `restic-backups-*.timer`, and wait for
their running jobs, or a half-restored state is backed up. Then, as root in `bash`, with the dataset mounted:

```sh
app=<app> site=<site> from=/run/backup/$site/$app out=$(mktemp -d /root/restore.XXXXXX)
restic-$site snapshots --path $from
restic-$site restore <id> --include $from --target $out && ls -la $out$from
```

Take a snapshot from a backup that succeeded: a failed job leaves a broken app
out, or saves what it could read. Only when `ls` shows the app's files, replace the
old state. All of it goes: a left-over `-wal` or litestream directory belongs to
another database.

```sh
test -d "${out:?}${from:?}" && zfs snapshot rpool/data/$app@before-restore &&
  find /var/lib/$app -mindepth 1 -delete && cp -a $out$from/. /var/lib/$app/ &&
  zfs snapshot rpool/data/$app@restored # or the next backup takes @before-restore
```

Take everything from one snapshot: a database with its `-wal`, and asparges'
database with its photos. Ownership comes back by number; if the app's uid
changed, `chown -R` to its user before the start.

Start the app, litestream and the timers. After asparges, reload every open admin
tab: an old one can overwrite a new event. When all is good, remove `$out` and
`@before-restore`; `@restored` only after sanoid's next snapshot, or the backup falls
back to an older one. Sanoid prunes only its own.

## asparges

`asparges.nix` is the production node of aspargesgaarden.no; the beta is on
core.oracldn. They share no data: real edits go to this node, the beta is for
trying things.
