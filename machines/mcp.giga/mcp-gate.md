# mcp-gate: limit MCPHub access per group

mcp-gate is a small proxy in front of MCPHub. The tailnet policy names the hub
groups a caller may use, and the gate does what the policy says. Without it,
whoever reaches the hub reaches every group, `github-write` and the KVMs
included.

```
agent ──────────────> mcp-gate ──> MCPHub
  │                      ^ rights of this device, right now
  │                      │
  │                  Tailscale policy
  │                      ^ marker on the device, with an end time
  └──ask──> tsjit ───────┘
              ^── people approve, on a phone
```

Temporary access needs nothing extra in the gate. A second grant in the policy
counts only while the device carries a posture attribute. tsjit, a separate app,
sets that attribute when a person approves, and Tailscale removes it when the
time is up. The two apps never talk to each other.

| What                | Where                                                |
| ------------------- | ---------------------------------------------------- |
| Program and service | <https://github.com/kradalby/mcp-gate>               |
| Hub groups          | `machines/mcp.giga/mcphub.nix`                       |
| Grants              | `tailscale/policy.hujson` in the infrastructure repo |
| Scrape and alerts   | `machines/core.oracldn/monitoring.nix`               |

## Who gets what

| Caller            | Always                                         | After approval: `elevated`            |
| ----------------- | ---------------------------------------------- | ------------------------------------- |
| krair             | `dev`, `research`, `personal`, `infra`, `mail` | every group, and the hub's dashboard  |
| dev.ldn, dev.giga | `dev`, `research`, `personal`, `infra`         | `picnic-write`, `cook-write`          |
| Hermes            | `dev`, `research`, `personal`, `mail`          | `picnic-write`, `cook-write`, `infra` |

The dev boxes and Hermes ask for the rest one kind at a time:

| Level          | Opens          | Who                |
| -------------- | -------------- | ------------------ |
| `github-write` | `github-write` | dev boxes, Hermes  |
| `kvm`          | `kvm-*`        | dev boxes, Hermes  |
| `mail-send`    | `mail-write`   | Hermes, 30 minutes |

`mail-write` can send mail. For Hermes it must only ever stand in a grant with a
posture condition.

Clients load `picnic-write` and `cook-write` like the groups that are always open,
so that an agent finds the tool, is refused, and knows what to ask for. `github-write`,
`mail-write` and `kvm-*` are opt-in per session, with `mcp-hub`; Hermes loads them too.

tsjit down, and you need the dashboard: `ssh -L 63481:127.0.0.1:63481 root@mcp-giga`
from krair, then <http://127.0.0.1:63481>.

## Changing it

- Grants and their fields, and the rules of the gate: the README of
  [mcp-gate](https://github.com/kradalby/mcp-gate).
- A value that does not parse refuses its caller everything and raises
  `MCPGateRightsUnknown`.
- The gate knows groups, not tools. To limit tools, give the hub a smaller group in
  `mcphub.nix`. A tool limit does not limit prompts and resources, so the helper there
  closes those too.

## Limits

- It does not stop anyone with root on mcp.giga, or an edit of the recipe files
  on the hosts that hold them.
- It is a plain tailnet device and not a Tailscale Service, because it must know who
  calls. There is one instance.
- A rebuild of mcp.giga needs a new tailnet key, since the state directory is not
  backed up.
