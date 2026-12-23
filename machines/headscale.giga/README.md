# headscale.giga

VM on [`core.giga`](../core.giga) running several headscale servers, each in
its own NixOS container (`modules/headscales.nix`). State, Litestream, restic
and the CLIs are on the host, in `/var/lib/headscales/<name>`.

| name       | id  | public hostname                | base domain             |
| ---------- | --- | ------------------------------ | ----------------------- |
| `sfiber`   | 1   | `headscale.sandefjordfiber.no` | `sfiber.headscale.no`   |
| `kradalby` | 2   | `headscale.kradalby.no`        | `kradalby.headscale.no` |
| `hsnet`    | 3   | `vpn.headscale.net`            | `hsnet.headscale.no`    |

HTTP is on host port `8080 + id` (from gw only), metrics on `9090 + id` (from
the tailnet only), the container on `10.250.<id>.2`.

- `sfiber` and `kradalby` carry the live servers' noise keys. Enrol nothing
  and keep them out of `headscaleCutover` (`machines/gw.giga/proxy.nix`) while
  the old server runs: two servers would answer as one.
- Deploy this host before core.oracldn, which scrapes what is configured here.
- A rotated secret needs `systemctl restart container@<name>`: the container
  keeps the old file mounted.
- After removing the last instance, delete this host's restic groups from the
  Pushgateway and `litestream-restore-test.prom`, or their staleness alerts fire.

## Operations

As root (`ssh root@headscale-giga`):

```sh
headscale-<name> nodes list          # any headscale command
journalctl -M <name> -u headscale
systemctl restart container@<name>
iptables -t mangle -S headscales-fwd # what may reach a container
```

If the guard failed, containers stay down. Fix it, then:

```sh
systemctl reload-or-restart headscales-guard
systemctl reset-failed container@<name>
systemctl start container@<name>
```

## State dataset

Without `rpool/data/headscales` the host boots, but no container, Litestream
or restic job starts. On a new host:

```sh
zfs create -o mountpoint=/var/lib/headscales rpool/data/headscales
systemctl start container@sfiber container@kradalby container@hsnet litestream
restic-tjoda init; restic-ldn init; restic-jotta init
```

If it was only not mounted, `zfs mount` it and start the same units.

## Recovery

While `/var/lib/headscales/<name>/.fenced` exists, neither that container nor
Litestream starts. Lost state: fence before anything starts, or the server
comes up empty and hsnet with a new identity.

```sh
# Dataset lost: create it and hold all three in one go.
zfs create -o mountpoint=/var/lib/headscales rpool/data/headscales &&
  headscales-state-sfiber hold && headscales-state-kradalby hold && headscales-state-hsnet hold
# One state dir lost:
headscales-state-<name> hold
```

hsnet's noise key is only in its state dir and restic. The `grep` stops if
someone else holds the instance:

```sh
restic-tjoda restore latest --target /root/restic-hsnet --include /var/lib/headscales/hsnet/noise_private.key
grep -qx lost-state /var/lib/headscales/hsnet/.fenced &&
  install -o headscale -g headscale -m 0600 {/root/restic-hsnet,}/var/lib/headscales/hsnet/noise_private.key
```

Then each database ([`common/litestream.md`](../../common/litestream.md)):

```sh
litestream-restore headscale-<name>.sqlite
litestream-promote headscale-<name>.sqlite /root/litestream-restore-headscale-<name>.sqlite-XXXXXX -takeover lost-state
```

Leave out `-takeover` when the instance is not held. Before promoting, stop
the container and compare node keys, not counts, with
`headscale-<name> nodes list -o json` from before the stop: an old recovery
point brings back deleted nodes and revoked keys.
