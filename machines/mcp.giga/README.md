# mcp.giga

VM on [core.giga](../core.giga) that runs [MCPHub](mcphub.nix), its upstream MCP
servers and [mcp-gate](mcp-gate.md). It holds every hub secret and runs community
code, so nothing else belongs here.

- Segment `dmz`: internet and tailnet only.
- `tag:vault`: root only for the owner's own devices, or for deploy.giga and
  dev.ldn while the level `deploy-hub` in [tsjit](../ts1p.giga/README.md#tsjit) is open.
- `tag:mcphub`: what the hub may reach. Grants are in `tailscale/policy.hujson` in
  the infrastructure repo.

| Upstream                 | Path                                                                      |
| ------------------------ | ------------------------------------------------------------------------- |
| Grafana, Umami, FreshRSS | Tailscale services from [core.oracldn](../core.oracldn/mcp-upstreams.nix) |
| mail                     | `svc:stalwart` on mail.giga ([mail-mcp.md](mail-mcp.md))                  |
| cook                     | `svc:cook-mcp` on dev.oracfurt                                            |
| KVMs, UniFi              | the devices                                                               |
| the rest                 | units here, or the internet                                               |

## State

Incus snapshots the VM. Nothing is copied off the server. Losing it means:

- new tailnet keys for the host and for mcp-gate, which are single-use;
- the Rex login and a passkey again, in the hub's dashboard;
- Picnic 2FA again, with `picnic_generate_2fa_code`.

Never run two hubs on copies of one database: both refresh the Rex login, and the
second one can lose it.
