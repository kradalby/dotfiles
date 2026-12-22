# web.giga

VM on core.giga for public web apps. No public port of its own: gw.giga
terminates TLS and proxies plain HTTP here from `10.60.10.1`. Stateful, so
Incus snapshots it daily; a snapshot is an undo, not a backup.

First boot: [Bringing up a guest](../core.giga/README.md#bringing-up-a-guest).
Needs only `hosts.web-giga` in `secrets/secrets.nix`.

## Adding an app

1. Run it here and add its port to `appPorts` in `default.nix`; the
   firewall admits that port from gw only.
2. State gets a backup with a proven restore
   (`docs/conventions/services.md`).
3. Point the name's DNS at gw (infrastructure `dns/vars_ips.tf`,
   `public_giga`). Before step 4: gw's certificates are HTTP-01.
4. Add a vhost in `machines/gw.giga/proxy.nix` with
   `proxyPass = "http://10.60.10.17:<port>"`.
5. Add a scrape or probe in `machines/core.oracldn/monitoring.nix`.
