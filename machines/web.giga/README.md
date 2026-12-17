# web.giga

VM on core.giga for public web apps. It has no public port of its own:
gw.giga terminates TLS and proxies plain HTTP here over `internal`, from
`10.60.10.1`. Admin, SSH and metrics stay on the tailnet.

## Adding an app

1. Run the app here, listening on this host's `internal` address or on all
   addresses, and add its port to `appPorts` in `default.nix`. The firewall
   admits that port from gw only.
2. Point the name's A record at `185.243.216.96` and AAAA at
   `2a03:94e0:200d:10::2`. This comes first: gw gets certificates by
   HTTP-01, so ACME fails for a name that does not resolve to it yet.
3. On gw, add a vhost in `machines/gw.giga/proxy.nix` with
   `proxyPass = "http://10.60.10.17:<port>"` and `acmeHttp01 = true`.
4. Give the app a scrape or probe in `machines/core.oracldn/monitoring.nix`,
   per `docs/conventions/services.md`.
