# ts1p.giga

VM on core.giga that runs a second ts1p, as `setec-giga`. Clients still use
`setec`, which is [`ts1p.ldn`](../ts1p.ldn), until both serve `svc:setec`.

## Bring-up, also after losing the VM

Nothing here is backed up. Follow
[Bringing up a guest](../core.giga/README.md#bringing-up-a-guest), plus:

1. Two nodes join the tailnet, each with its own single-use key: the host with
   `tailscale-preauthkey.age`, and ts1p with `TS_AUTHKEY` in
   `ts1p-giga-env.age`. The second comes from the infrastructure repo:
   `tofu apply -replace='tailscale_tailnet_key.setec["giga"]'`, then
   `tofu output -json setec_authkeys`.
2. `ts1p-giga-env.age` also holds `OP_SERVICE_ACCOUNT_TOKEN`, for a 1Password
   service account that only this host uses.
3. Put both new device ids in `tailscale/device_tags.tf` there.
4. Read a secret from this node. Plain `secret` asks `setec`, and falls back to
   1Password, so name this node and look for `loaded from setec`:

   ```sh
   SETEC_SERVER=https://setec-giga.dalby.ts.net secret -v <name> >/dev/null
   ```
