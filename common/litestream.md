# Restore from Litestream

As root, on any host with `my.litestream.databases`:

```sh
litestream-restore <database> [-timestamp <RFC3339> | -txid <id>]
litestream-promote <database> /root/litestream-restore-<database>-XXXXXX
```

Restore touches nothing live. Compare the data before promoting: integrity
checks do not tell right from wrong. Promotion loses all later writes; after
it, check replication with a fresh restore, then delete its `workDir` entries.

Promotion needs, on the database's entry (options in `litestream.nix`):

```nix
promote = {
  units = [ "app.service" ];
  owner = "app:app";
  workDir = "/var/lib/app-promote";
};
```

Every unit needs an `ExecStartPre` that fails while `.fenced` exists beside the
database, and `RequiresMountsFor` its directory (as does Litestream) if that is
a separate mount. Never unset `promote` while fenced.

## When it fails

It prints what to run again. If it prints nothing to run, the new database is
in place: run `sync`, delete `.fenced`, start the units, then Litestream.

## Roll back

1. `litestream-promote <database> -hold` fences the database and stops the
   units and Litestream.
2. List the attempts, oldest first: `ls -dtr <workDir>/<database>-*`. Without
   `old/`: moved nothing, ignore. With `db.sqlite` beside `old/`: stopped
   half-way. Without it: went live.
3. The old files are in `old/` of the attempt to undo, and of any that stopped
   half-way directly before it.
4. If that attempt went live, move the live file, its `-wal`, `-shm`,
   `-journal` and `.<file>-litestream` into a new directory in `workDir`. If
   not, leave the live files: they are part of the old set.
5. Move the old files back with `mv --no-copy -n`, hidden ones too.
6. `sync`, delete `.fenced`, `sync`, start the units, then Litestream.
