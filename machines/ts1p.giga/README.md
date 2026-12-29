# ts1p.giga

VM on core.giga that runs [ts1p](https://github.com/kradalby/ts1p). Clients use
`https://setec.dalby.ts.net`, the Tailscale service `svc:setec`. Two hosts serve
it, each also under the name of its own node:

| Host                    | Node         | Role    |
| ----------------------- | ------------ | ------- |
| ts1p.giga               | `setec-giga` | primary |
| [ts1p.ldn](../ts1p.ldn) | `setec-ldn`  | standby |

The primary is the host whose node joined the tailnet first. Tailscale has no
other setting for it. All clients use the primary while it is up. When its node
goes offline or ts1p stops, the other host takes over, and open connections break.
A ts1p that runs but answers with errors keeps the traffic.

## tsjit

[tsjit](https://github.com/kradalby/tsjit) asks a person before a device gets more
access, at `https://tsjit.dalby.ts.net`. It runs here because root on its host can
approve everything, and no agent gets root here. Who may ask and approve is in
`tailscale/policy.hujson` in the infrastructure repo.

It stays off until these exist. Uncomment their lines in `secrets/secrets.nix`, then
make each one with `ragenix`:

| Secret                | From                                                              |
| --------------------- | ----------------------------------------------------------------- |
| `tsjit-tskey.age`     | infrastructure repo, `tofu output -raw tsjit_authkey`; works once |
| `tsjit-tailscale.age` | secret of an OAuth client, scope `devices:posture_attributes`     |
| `tsjit-discord.age`   | Discord webhook URL                                               |

Put the id of the OAuth client in `tsjit.nix`. Whoever holds that client can open
every level, so give it no other scope and use it nowhere else.

Nothing is backed up. After losing `/var/lib/tsjit`, make a new tailnet key.
Requests are lost at a restart; open access is not, because Tailscale holds it.

## After you rotate a secret

Each host has its own cache, so the standby can still hold the old value. Flush
both, with an account that has the `delete` grant:

```sh
for node in setec-giga setec-ldn; do
  curl -sS -o /dev/null -w "$node %{http_code}\n" -X POST \
    -H 'Sec-X-Tailscale-No-Browsers: setec' \
    "https://$node.dalby.ts.net/debug/flush-cache"
done
```

Only 204 means flushed. On 202, wait a minute and try again.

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

5. ts1p.ldn is now the older node, so it is primary.
   [Join it again](../ts1p.ldn/README.md#join-setec-ldn-again) to make this host
   primary.
