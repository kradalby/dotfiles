# KVMs through MCPHub

Every KVM is one hub-only group, `kvm-<name>`, at
`https://mcp.dalby.ts.net/mcp/kvm-<name>`. These groups are not in
`metadata/mcp.nix`, so no client loads them. A session opts in:

```sh
claude --mcp-config "$(mcp-hub kvm-core-ldn)"
claude --mcp-config "$(mcp-hub kvm-studio-ldn kvm-core-tjoda)"
```

| Group            | Device                        | Server                        |
| ---------------- | ----------------------------- | ----------------------------- |
| `kvm-studio-ldn` | GL.iNet Comet, studio-ldn-kvm | comet-kvm, `mcp-comet-*` unit |
| `kvm-black`      | GL.iNet Comet, black-kvm      | comet-kvm, `mcp-comet-*` unit |
| `kvm-core-ldn`   | NanoKVM, core-ldn-kvm         | the device's own `/api/mcp`   |
| `kvm-core-tjoda` | NanoKVM, core-tjoda-kvm       | the device's own `/api/mcp`   |

Access is the tailnet: `svc:mcp` for agents, and the `core-oracldn -> tag:kvm`
grant for the hub. Agents never see a KVM credential.

## Add a GL.iNet Comet

1. Tag it `tag:kvm` (infrastructure `tailscale/device_tags.tf`).
2. Add it to `comets` in `mcphub.nix` with a free loopback port.
3. Add `mcphub-comet-<name>.age` to `secrets/secrets.nix`, then put the
   device's admin password in it, with no trailing text:
   `ragenix --rules secrets/secrets.nix -e secrets/mcphub-comet-<name>.age`.

comet-kvm logs in itself and logs in again when the session expires. Each
device has its own process, so one group cannot drive another device.

## Add a NanoKVM

Needs firmware 2.5.0 or later.

1. Tag it `tag:kvm`.
2. On the device: Settings > MCP, set the AI control mode to MCP, and copy
   the API key.
3. Add the device to `nanokvms` in `mcphub.nix`, and
   `mcphub-nanokvm-<name>.age` to `secrets/secrets.nix`. Put one line in it,
   `NANOKVM_<NAME>_KEY=<key>`:
   `ragenix --rules secrets/secrets.nix -e secrets/mcphub-nanokvm-<name>.age`.

## Limits

- comet-kvm has no Comet X port switch, no OCR, no drag and no virtual media.
- comet-kvm's lock stops two processes from typing at once. All hub callers
  share one process, so it cannot tell two agents apart.
- A full-size screenshot (`max_width` 1600) can pass claude.ai's limit for
  one tool result. Ask for `max_width` 1024 or less.
- NanoKVM tools: type, keys, mouse move, click, scroll, screenshot. No power.
- ChatGPT may not show image results to the model.
