# KVMs through MCPHub

Enable one or more KVMs per session.

```sh
claude --mcp-config "$(mcp-hub kvm-studio-ldn kvm-core-tjoda)"
```

- **Comet** — `kvm-studio-ldn`, `kvm-black`. Use one agent per device. The input lock cannot distinguish hub callers.
- **NanoKVM** — `kvm-core-ldn`, `kvm-core-tjoda`. Keyboard, mouse and screenshots only.

Keep screenshots at `max_width` 1024 or less for Claude. ChatGPT may omit images.

## Add a KVM

Tag the device `tag:kvm` in `tailscale/device_tags.tf`. Agents reach it through `tag:mcp-gate`, with a `kvm-*` group in their grant.
Only the hub needs device credentials and the `core-oracldn` grant to `tag:kvm`.

In [mcphub.nix](mcphub.nix), add the device to `comets` with a free loopback
port or to `nanokvms`. Declare `mcphub-<type>-<name>.age` in `secrets/secrets.nix`.

- `comet` — admin password only.
- `nanokvm` — firmware 2.5.0+. Enable MCP under Settings > MCP.
  Store the key as `NANOKVM_CORE_LDN_KEY=<key>` for `core-ldn`.

```sh
ragenix --rules secrets/secrets.nix -e "secrets/mcphub-${type:?}-${name:?}.age"
```
