# gw.giga

VM on [`core.giga`](../core.giga): IPv4 router, public nginx, tailnet peer relay,
exit node and SMTP relay. While it is down, guests have no IPv4, proxied names
do not answer and mail waits in each host's nullmailer; Grafana and
Alertmanager mail can be lost. Rescue: `incus console core-giga:gw`.

## Moving a name here

1. Lower the TTL to 300, one old TTL ahead.
2. If the old server proxies `/.well-known/acme-challenge/` here, deploy, then
   move A and AAAA. If not, move first: HTTPS is down until the deploy.
3. Check the certificate, HSTS and the app from outside.

Standing approval if `nh os dry-activate . --target-host root@gw-giga` lists only
nginx, `acme-*` and the nginxlog exporter. Headscale names also need their
migration owner's go.
