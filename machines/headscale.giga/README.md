# headscale.giga

VM on `core-giga` (see [`../core.giga`](../core.giga)) running several
independent headscale servers. The NixOS headscale module supports one
instance per host, so each server runs in its own declarative NixOS container
(`modules/headscales.nix`, option `services.headscales.<name>`) and reuses the
module unchanged. State, Litestream, restic and the CLI live on the host, in
`/var/lib/headscales/<name>`, which is bind-mounted into the container.

## Instances

| name       | id  | public hostname                | base domain             | host HTTP port | metrics port | container address |
| ---------- | --- | ------------------------------ | ----------------------- | -------------- | ------------ | ----------------- |
| `sfiber`   | 1   | `headscale.sandefjordfiber.no` | `sfiber.headscale.no`   | 8081           | 9091         | `10.250.1.2`      |
| `kradalby` | 2   | `headscale.kradalby.no`        | `kradalby.headscale.no` | 8082           | 9092         | `10.250.2.2`      |
| `hsnet`    | 3   | `vpn.headscale.net`            | `hsnet.headscale.no`    | 8083           | 9093         | `10.250.3.2`      |

The id (1 to 9) picks everything else: HTTP port `8080 + id`, metrics port
`9090 + id`, container addresses `10.250.<id>.1` (host side) and
`10.250.<id>.2`. Ids are explicit, so adding an instance never renumbers
another. One file per instance: `<name>.nix`.

## Add an instance

1. Create `<name>.nix` with `services.headscales.<name>` (copy `hsnet.nix`). Pick
   an unused `id`; the name can be at most 11 characters.
2. Import it in `default.nix`.
3. Litestream, the `headscale-<name>` CLI wrapper, the host ports and the
   Prometheus scrape (`machines/core.oracldn/monitoring.nix` reads this
   config) follow from step 1. Restic already covers `/var/lib/headscales`.
4. Ask for the gw proxy entry (`<hostname>` to `10.60.10.16:<8080 + id>`), the
   DNS records, and a Gigahost zone and API key if the instance serves DNS-01
   certificates.

## Operations

```sh
systemctl status container@<name>
journalctl -M <name> -u headscale          # add -f to follow
machinectl shell <name>                    # shell inside the container
sudo headscale-<name> nodes list           # any headscale CLI command
systemctl restart container@<name>         # restart one instance
systemctl -M <name> restart headscale      # restart the service only
curl -s http://10.250.<id>.2:8080/health   # from the host itself
```

`headscale-<name>` talks to that instance's unix socket,
`/var/lib/headscales/<name>/run/headscale.socket`. The socket is
unauthenticated admin, so it sits in a directory only `headscale` (and root)
can enter: the wrappers need root. They ignore any `HEADSCALE_*` variable and
any headscale config file in `/etc`, your home or the working directory, so
they cannot reach another server.

Any change to a container's config or to nixpkgs restarts that container.
Nodes reconnect; the control plane is down for a few seconds.

A rotated agenix secret reaches a container only when the whole container
restarts (`systemctl restart container@<name>`): each secret is a bind mount
of one file, and agenix replaces the file, so the mount keeps showing the old
one. Restarting only headscale inside is not enough.

## Ingress

The shared proxy on `gw.giga` terminates TLS and forwards each public hostname
to `10.60.10.16:<8080 + id>`, source `10.60.10.1`. headscale.giga serves plain
HTTP. The vhosts, the certificates and the DNS records belong to the gw host
config and the public zones, not to this host. They need HTTP/1.1 upgrade
pass-through (`Upgrade: tailscale-control-protocol`), `proxy_buffering off` and
long read timeouts, as in `machines/core.oracldn/headscale.nix`.

Metrics ports `9091-9099` are forwarded only from `tailscale0`, for
core.oracldn's Prometheus. Scraping them needs a grant in the infra repo's
`tailscale/policy.hujson` from the monitoring tag to this host on `9091-9099`.
Check that the grant is applied before merging the monitoring change.

What reaches a container (`modules/headscales.nix`):

- Its HTTP port: from `10.60.10.1` on the LAN interface, addressed to this
  host. Its metrics port: from `tailscale0`, addressed to this host. Traffic
  on the same ports to any other address is routed, not redirected.
- Nothing else: a filter in the mangle table (before tailscaled's own
  forward rules) drops every other new connection into a container, so a
  routed LAN peer or a sibling container cannot connect. Each container's
  own firewall admits the same sources again.
- A container connects out only through the LAN interface (the internet),
  never to the tailnet or another container. Only that path is masqueraded.

The host itself can reach `10.250.<id>.2` directly.

## Backups

- Litestream replicates each database to bucket `litestream-giga` on the
  garage S3 (`litestream.nix`, `common/litestream.nix`), under the name
  `headscale-<name>.sqlite`. A weekly restore test checks the replica, and
  core.oracldn scrapes `headscale-giga:54909`.
- Restic backs up `/var/lib/headscales` to tjoda, ldn and Jotta
  (`restic.nix`): the noise keys of instances without an agenix noise key,
  and the other files. It excludes the databases, their `-wal`/`-shm` and
  Litestream's local state (`.db.sqlite-litestream`): Litestream is the
  database backup, and a hot copy of a live database is not consistent.

### Restore a database from Litestream

Run as root in one go: `set -e` stops at the first failure, before anything
starts again. The restore goes to a separate file and replaces the live one
only after its integrity check passes. Add `-timestamp <RFC3339>` to the
restore for a point in time; a time before an instance's migration gives the
empty staging database.

```sh
sudo bash -euo pipefail -s <name> <<'EOF'
name=$1
d=/var/lib/headscales/$name
aside=/root/headscale-$name-$(date +%Y%m%dT%H%M%S)
mkdir -m 0700 "$aside"
# Litestream serves all three instances: the other two stop replicating
# until it starts again.
systemctl stop container@$name litestream
systemd-run --wait --pipe -p EnvironmentFile=/run/agenix/litestream \
  "$(command -v litestream)" restore -config /etc/litestream.yml \
  -integrity-check full -o "$aside/restored.db" "$d/db.sqlite"
sqlite3 -batch -init /dev/null "$aside/restored.db" 'PRAGMA integrity_check;' | grep -qx ok
sqlite3 -batch -init /dev/null "$aside/restored.db" \
  'select count(*) from users; select count(*) from nodes;'
# Keep the old database and Litestream's state for it; stale local state
# would describe a different database.
for f in db.sqlite db.sqlite-wal db.sqlite-shm .db.sqlite-litestream; do
  if [ -e "$d/$f" ]; then mv "$d/$f" "$aside/"; fi
done
install -o headscale -g headscale -m 0660 "$aside/restored.db" "$d/db.sqlite"
systemctl start litestream container@$name
EOF
```

Then check `sudo headscale-<name> nodes list` and that Litestream replicates
again (`journalctl -u litestream`). Remove the set-aside directory once the
instance is healthy.

### Restore files from restic

Restore only what is needed, for the one instance, into a staging directory,
never over `/`. The snapshots hold no databases (see above).

```sh
sudo restic-tjoda snapshots          # or restic-ldn, restic-jotta
sudo restic-tjoda restore <snapshot> --target /root/restic-<name> \
  --include /var/lib/headscales/<name>/noise_private.key
```

Check the file, then copy it into place with `install -o headscale -g
headscale -m 0600` while `container@<name>` is stopped.

## Secrets still to be added

Each feature stays off until its file exists, so the host builds and runs
without them. To add one: uncomment its rule in `secrets/secrets.nix`, then
`ragenix --rules secrets/secrets.nix -e secrets/<name>.age`.

| file                                          | what it unlocks                                                                                                               |
| --------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------- |
| `litestream-giga.age`                         | Litestream replication and its restore test. Same format as `litestream-oracldn.age`. Needs bucket and key `litestream-giga`. |
| `restic-headscale-giga-token.age`             | The three restic jobs. Contents: a new repository password.                                                                   |
| `headscale-sfiber-oidc-secret.age`            | Google login on sfiber; without it the instance has no OIDC. The client secret is the live sfiber server's.                   |
| `headscale-sfiber-gigahost-dns-api-key.age`   | DNS-01 certificates for nodes on sfiber. The live server's key for the `sfiber.headscale.no` zone.                            |
| `headscale-kradalby-gigahost-dns-api-key.age` | Same for `kradalby.headscale.no`. A new Gigahost key scoped to that zone only.                                                |
| `headscale-hsnet-gigahost-dns-api-key.age`    | Same for `hsnet.headscale.no`. A new Gigahost key scoped to that zone only.                                                   |
| `headscale-kradalby-noise-private-key.age`    | At migration only: the live kradalby server's identity (see Migration).                                                       |
| `headscale-sfiber-noise-private-key.age`      | At migration only: the live sfiber server's identity (see Migration).                                                         |

Restic repositories must exist: run `restic init` once per site, or set
`initialize = true` for the first deploy only.

## Migration

kradalby moves from core.oracldn (`machines/core.oracldn/headscale.nix`) and
sfiber from its own VM (config in the sfiber repo). The settings are already
adopted here, so only the database, the identity and DNS move. Below, `<old>`
is the old host, `<hostname>` the public name and `<id>` the instance's id.

**One writer only.** Two servers with one identity split the tailnet, and a
database copied from a running server can miss its last writes.

### Before the day

1. Lower the DNS TTL of `<hostname>`.
2. Diff the old host's policy and settings against the copy in this repo and
   bring over any drift.
3. Make the instance ready on this host: its secrets (sfiber: OIDC and DNS
   key; kradalby: DNS key), `litestream-giga.age` and the restic token are in
   place, Litestream replicates (`journalctl -u litestream`), one run of each
   `restic-backups-<site>` succeeded, and the monitoring grant is applied.
4. Record the old server's identity and size:

   ```sh
   curl -s 'https://<hostname>/key?v=200'           # its public noise key
   ssh <old> sudo headscale nodes list -o json | jq length
   ssh <old> sudo headscale users list -o json | jq length
   ```

5. Move the identity into agenix. Uncomment the rule for
   `headscale-<name>-noise-private-key.age` in `secrets/secrets.nix` and create
   it with `ragenix --rules secrets/secrets.nix -e
secrets/headscale-<name>-noise-private-key.age`. Its content is the old
   server's key: the `headscale-noise-private-key` agenix secret on both old
   hosts, read with `ssh <old> sudo cat /run/agenix/headscale-noise-private-key`.
   The instance picks it up by itself (`noiseKeyFile` in `<name>.nix`). Deploy
   this host, then check that the identity matches step 4, and stop if not:

   ```sh
   curl -s 'http://10.250.<id>.2:8080/key?v=200'   # on this host
   ```

   The empty instance now has the real identity. It stays unreachable until gw
   serves `<hostname>`, so enrol nothing on it.

### Cutover

6. Fence the old server so that no reboot or deploy can start it again:
   set `services.headscale.enable = false` in its config
   (`machines/core.oracldn/headscale.nix`, or the sfiber repo) and deploy.
   Check that `ssh <old> systemctl is-active headscale` does not print
   `active`, and that `curl -s https://<hostname>/health` fails.
7. Take a consistent copy on the old host. Litestream there is stopped so
   nothing touches the database; this pauses the host's other replicas for
   these few commands. core.oracldn has no `sqlite3`: prefix it with
   `nix shell nixpkgs#sqlite -c`.

   ```sh
   ssh <old> sudo systemctl stop litestream
   ssh <old> sudo sqlite3 /var/lib/headscale/db.sqlite '".backup /root/headscale-<name>.db"'
   ssh <old> sudo sqlite3 /root/headscale-<name>.db '"PRAGMA integrity_check;"'   # ok
   ssh <old> sudo cat /root/headscale-<name>.db | ssh headscale-giga sudo tee /root/headscale-<name>.db >/dev/null
   ssh <old> sudo sha256sum /root/headscale-<name>.db
   ssh headscale-giga sudo sha256sum /root/headscale-<name>.db                  # same
   ssh <old> sudo systemctl start litestream
   ```

   Never copy the bare `db.sqlite`: committed writes can still be in its WAL.

8. Install it here. Do not deploy or reboot this host until step 9 starts
   the instance again. The empty instance's files and Litestream state are set
   aside, not deleted:

   ```sh
   ssh headscale-giga sudo bash -euo pipefail -s <name> <<'EOF'
   name=$1
   d=/var/lib/headscales/$name
   aside=/root/headscale-$name-empty
   mkdir -m 0700 "$aside"
   systemctl stop container@$name litestream
   sqlite3 -batch -init /dev/null /root/headscale-$name.db 'PRAGMA integrity_check;' | grep -qx ok
   for f in db.sqlite db.sqlite-wal db.sqlite-shm .db.sqlite-litestream noise_private.key; do
     if [ -e "$d/$f" ]; then mv "$d/$f" "$aside/"; fi
   done
   install -o headscale -g headscale -m 0660 /root/headscale-$name.db "$d/db.sqlite"
   EOF
   ```

   Litestream 0.5 finds the database behind its replica (the empty
   database's history) and snapshots it afresh. A point-in-time restore to
   before this moment gives the empty database.

9. Start it and check, on this host, that it is the old server:

   ```sh
   sudo systemctl start litestream container@<name>
   sudo headscale-<name> nodes list -o json | jq length   # as in step 4
   sudo headscale-<name> users list -o json | jq length   # as in step 4
   curl -s 'http://10.250.<id>.2:8080/key?v=200'          # as in step 4
   ```

   Then prove a fresh Litestream restore holds it (give Litestream a minute
   to snapshot first):

   ```sh
   sudo systemd-run --wait --pipe -p EnvironmentFile=/run/agenix/litestream \
     "$(command -v litestream)" restore -config /etc/litestream.yml \
     -integrity-check full -o /root/verify-<name>.db /var/lib/headscales/<name>/db.sqlite
   sudo sqlite3 /root/verify-<name>.db 'select count(*) from nodes;'
   ```

10. Enable `<hostname>` on gw (the per-hostname switch in
    `machines/gw.giga/proxy.nix`, branch `giga-vm-layout`, PR 182), point
    the public DNS name at gw and deploy gw once the name resolves there: the
    certificate is HTTP-01, so until then the name has no valid certificate.
11. Before calling it live: `curl -sf https://<hostname>/health` passes with a
    valid certificate, `curl -s 'https://<hostname>/key?v=200'` matches step
    4, a real client reconnects (its last seen in
    `sudo headscale-<name> nodes list` moves), and for sfiber a Google login
    with a `sandefjordfiber.no` account works.
12. Monitoring, in one change:
    - add the name to `headscaleGigaLive` in
      `machines/core.oracldn/monitoring.nix`, and in
      `checks/prometheus-rules/tests.yaml` (the `HeadscaleNodestoreEmpty` case)
      move `live="true"` to the instance's `headscale-giga` series and its
      expected labels;
    - probe `https://<hostname>/health` in `https-probes` with
      `target = "headscale-giga"` (kradalby: move it out of the
      `core-oracldn` group);
    - retire the old targets: kradalby's `core-oracldn:54910` entry in
      `headscaleTargets`; sfiber's `headscale` and Litestream targets in the
      sfiber repo's `nix/monitor/monitoring.nix`.
13. Once nothing needs a rollback, delete the adopted copy of the settings in
    the old repo and the old host's headscale state.

### Rollback

Until the new instance has accepted a write (a registration, a node change, a
key, a CLI change), rolling back loses nothing. After that, it is a decision:
the old database does not have those writes, so registrations disappear and
deleted or expired nodes come back. Make the decision explicitly before
anything below. Schema migrations are forward-only: never start an older
headscale on a database a newer one has opened.

Whichever way, fence the losing side persistently before starting the other,
and check it stays down:

- Fence this instance: disable `<hostname>` on gw, remove `./<name>.nix` from
  the imports in `default.nix` and deploy (the state directory stays).
  `systemctl is-active container@<name>` must not print `active`.
- Fence the old server: step 6.

To go back, fence this instance, set `services.headscale.enable = true` on the
old host (start its Litestream too) and point DNS back. Keep the set-aside
directories and `/root/headscale-<name>.db` on both hosts until the outcome is
settled.

### kradalby only

- The base domain changes from `fap` to `kradalby.headscale.no`. Node names
  change with it. `grep` the dotfiles for `.fap` MagicDNS names first.
- Embedded DERP is off here. core.oracldn runs it, so decide at migration:
  keep it off and rely on other DERP servers, or turn it on in `kradalby.nix`.
  Its key moves like the noise key: core.oracldn's agenix secret
  `headscale-private-key` into a new `headscale-kradalby-derp-private-key.age`,
  listed in the instance's `secrets` and named by
  `settings.derp.server.private_key_path`. The module forwards TCP only, so
  UDP 3478 needs a forward on gw and on this host.

### sfiber only

Until cutover the empty instance shares the Google OIDC client and the
`sfiber.headscale.no` DNS zone with the live server. Enrol no nodes on it.

### hsnet

New, so nothing moves. Its noise key is the one it generated in its state
directory, backed up by restic.

## Known limits

- Rolling the host back after a headscale schema migration needs a Litestream
  restore.
- Nothing is reachable from outside until gw proxies the hostnames and public
  DNS points at gw.
- The VM test (`checks/headscales.nix`) uses a plain interface named
  `tailscale0`, without tailscaled: tailscaled's own firewall rules and its
  masquerading of forwarded traffic are not exercised there.
