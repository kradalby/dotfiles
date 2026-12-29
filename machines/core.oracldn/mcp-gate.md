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

| What              | Where                                                |
| ----------------- | ---------------------------------------------------- |
| Program           | `pkgs/mcp-gate`                                      |
| Service           | `modules/mcp-gate.nix`                               |
| Hub groups        | `machines/core.oracldn/mcphub.nix`                   |
| Grants            | `tailscale/policy.hujson` in the infrastructure repo |
| Scrape and alerts | `machines/core.oracldn/monitoring.nix`               |

## Who gets what

| Caller                                 | Always                                 | After approval: elevated              | After approval: critical              |
| -------------------------------------- | -------------------------------------- | ------------------------------------- | ------------------------------------- |
| kradalby on a phone, Mac or Windows PC | everything, also the hub's dashboard   |                                       |                                       |
| dev.ldn, dev.giga                      | `dev`, `research`, `personal`, `infra` | `picnic-write`, `cook-write`          | `github-write`, `kvm-*`               |
| Hermes                                 | `dev`, `research`, `personal`, `mail`  | `picnic-write`, `cook-write`, `infra` | `mail-write`, `github-write`, `kvm-*` |

`mail-write` can send mail. For Hermes it must only ever stand in a grant with a
posture condition.

Until tsjit runs, the dev boxes have their approval columns always open and
Hermes does without.

## The grants

The capability is `kradalby.no/cap/mcphub`, on `tag:mcp-gate`:

| Field    | Meaning                                                                                                  |
| -------- | -------------------------------------------------------------------------------------------------------- |
| `groups` | hub groups this caller may use, by exact name                                                            |
| `ask`    | closed groups this caller can ask for, by level. Gives no right; the gate uses it to say what to ask for |
| `admin`  | `true` gives every group, the dashboard and the hub's own API                                            |

Grants add up: a caller has the `groups` of all grants that count at that moment.

```json
{
  "src": ["tag:assistant"],
  "dst": ["tag:mcp-gate"],
  "ip": ["tcp:443"],
  "app": {
    "kradalby.no/cap/mcphub": [
      {
        "groups": ["dev", "research"],
        "ask": { "elevated": ["picnic-write"], "critical": ["mail-write"] }
      }
    ]
  }
}
```

Open only while `elevated` is approved:

```json
{
  "src": ["tag:assistant"],
  "srcPosture": ["posture:jit-elevated"],
  "dst": ["tag:mcp-gate"],
  "ip": ["tcp:443"],
  "app": {
    "kradalby.no/cap/mcphub": [{ "groups": ["picnic-write"] }]
  }
}
```

A mistake never opens anything. A misspelled group matches nothing. A value that
does not parse, such as `"group"` for `"groups"`, refuses that caller everything
and raises `MCPGateRightsUnknown`.

The gate knows groups, not tools. To limit tools, give the hub a smaller group in
`mcphub.nix`. A tool limit does not limit prompts and resources, so the helper
there closes those too.

## The rules

The gate asks Tailscale who calls on every request and keeps no state, so a right
that ends stops the next call, also in a session that is already open. A call that
already runs may finish.

1. `/mcp/<group>`, with the group in `groups`: forward.
2. The group is only in `ask`: connecting and listing still work, so no client
   needs a restart after an approval. A tool call gets the refusal below, as a tool
   error. Everything else gets an MCP error.
3. The group is in neither: 403.
4. Every other path, such as the dashboard, needs `admin`. Only `/healthz` is
   open. `/debug` and `/metrics` belong to `kra/web` and need its own capability.
5. Any doubt or failure is a refusal.

```
NOT RUN: picnic-write is closed for this device.
Ask tsjit for "elevated" with its tool request_access, and give your reason.
Then call this tool again.
```

The gate reads a request body only in rule 2. It then forwards its own copy of what
it checked, never the caller's bytes or method headers, so the hub cannot read the
request differently. It logs device, group and outcome, never arguments.

## Limits

- It does not stop anyone with root on core.oracldn, or an edit of the recipe files
  on the hosts that hold them.
- It is a plain tailnet device and not a Tailscale Service, because it must know who
  calls. There is one instance.
- A rebuild of core.oracldn needs a new tailnet key, since the state directory is not
  backed up.
