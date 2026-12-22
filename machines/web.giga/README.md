# web.giga

VM on core.giga for public web apps (asparges, the kra page, and
`files.kradalby.no`). It has no public port of its own: gw.giga terminates
TLS and proxies plain HTTP here over `internal`, from `10.60.10.1`. Admin,
SSH and metrics stay on the tailnet.

web holds state (SQLite apps, files), so Incus snapshots it daily and
protects it from deletion. Snapshots are an undo on the same pool, not a
backup.

## Off by design

From `common/incus-vm-giga.nix`: no exit node, app connector or subnet
routes; nothing opens on the segment except `appPorts`, from gw only.

## Before first boot

Follow [Bringing up a guest](../core.giga/README.md#bringing-up-a-guest).
web needs only `hosts.web-giga` in `secrets/secrets.nix` (it reads
`tailscale-preauthkey.age`, which goes to every host). No restic, syncthing
or extra tailnets until an app brings them.

## Adding an app

1. Run the app here, listening on this host's `internal` address or on all
   addresses, and add its port to `appPorts` in `default.nix`. The firewall
   admits that port from gw only.
2. If it keeps state, give it a backup with a restore check per
   `docs/conventions/services.md` (litestream for SQLite, restic for files)
   and prove a restore before moving its DNS.
3. Point the name's A record at `185.243.216.95` and AAAA at
   `2a03:94e0:200d:f000::1`, gw's public addresses (infrastructure
   `dns/vars_ips.tf`, `public_giga`). This comes before step 4: gw gets
   certificates by HTTP-01, so ACME fails for a name that does not resolve
   to it yet.
4. On gw, add a vhost in `machines/gw.giga/proxy.nix` with
   `proxyPass = "http://10.60.10.17:<port>"`.
5. Give the app a scrape or probe in `machines/core.oracldn/monitoring.nix`,
   per `docs/conventions/services.md`.
