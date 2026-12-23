# gw.giga

VM on [`core.giga`](../core.giga): IPv4 router for its guests, public nginx
front door (`proxy.nix`, `landing.nix`) and tailnet peer relay.

While it is down, guests have no IPv4, proxied names do not answer and the
relay stops. Guest IPv6 goes through the Incus host and stays up. Rescue
console: `incus console core-giga:gw`.

## Moving a name here

Certificates are HTTP-01, so a name gets one only when its challenge reaches
gw. If the old server proxies `/.well-known/acme-challenge/` here, deploy
first and move DNS after. If not, HTTPS is broken from the DNS move until the
certificate is served:

1. Lower the record's TTL to 300, at least one old TTL ahead.
2. Merge the name, wait for CI, run `nh os dry-activate`. Until step 4, nobody
   else deploys gw.
3. Point A and AAAA at gw. A leftover AAAA fails the challenge.
4. When all the zone's name servers agree, deploy. A failed order retries
   every 15 minutes: `systemctl status acme-order-renew-<name>`.
5. From outside, check the certificate, the HSTS header (never weaker than the
   old server's) and the app.

A deploy that only adds or removes a name has standing approval if
`dry-activate` lists nothing but nginx units, `acme-*` and the nginxlog
exporter. Ask kradalby for anything else. A headscale name also needs the go
from whoever runs its migration: the first write it takes ends the rollback.
