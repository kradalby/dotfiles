# ts1p.giga

VM on core.giga that runs [ts1p](https://github.com/kradalby/ts1p). Clients use
`https://setec.dalby.ts.net`, the Tailscale service `svc:setec`. Two hosts serve
it, each also under the name of its own node:

| Host                    | Node         | Role    |
| ----------------------- | ------------ | ------- |
| ts1p.giga               | `setec-giga` | primary |
| [ts1p.ldn](../ts1p.ldn) | `setec-ldn`  | standby |

All clients use one host at a time. We want that to be ts1p.giga, but Tailscale has
no setting for it: the docs say that the node that joined first is primary, and our
tests say otherwise. The host in use keeps the traffic until it fails, and the host
that takes over then keeps it, also after the first one is back. Only a short
absence, like a restart of ts1p in a deploy, gives it back by itself.

See which host serves, by comparing start times:

```sh
for name in setec setec-giga setec-ldn; do
  echo "$name $(curl -s https://$name.dalby.ts.net/metrics | grep ^process_start)"
done
```

To give the traffic back to ts1p.giga, stop ts1p on ts1p.ldn for a minute. That is
one more failover:

```sh
ssh root@ts1p-ldn 'systemctl stop ts1p; sleep 60; systemctl start ts1p'
```

A failover takes:

- ts1p stops or crashes: about 15 seconds.
- the VM or its network is gone: about 35 seconds.

Requests in that time fail, and clients must retry. A ts1p that runs but answers
with errors keeps the traffic. A host that serves `setec` for the first time needs
half a minute more, for its certificate.

## tsjit

[tsjit](https://github.com/kradalby/tsjit) asks a person before a device gets more
access, at `https://tsjit.dalby.ts.net`. It runs here because root on its host can
approve everything. Who may ask and approve is in `tailscale/policy.hujson` in the
infrastructure repo.

Both ts1p hosts and [mcp.giga](../mcp.giga) carry `tag:vault`. An agent on dev.ldn
gets root there only while a person has approved a level: `deploy-hub` for mcp.giga,
`admin` for the ts1p hosts. Approve `admin` for a deploy you expect: root here can also
copy the OAuth client below, and with that open every level later.

tsjit down, or a deploy that broke it: go in from your own Mac or phone, which need no
approval, or with `incus exec core-giga:ts1p`.

It stays off until these exist. Make each one with `ragenix`:

| Secret                | From                                                              |
| --------------------- | ----------------------------------------------------------------- |
| `tsjit-tskey.age`     | infrastructure repo, `tofu output -raw tsjit_authkey`; works once |
| `tsjit-tailscale.age` | infrastructure repo, `tofu output -raw tsjit_oauth_client_secret` |
| `tsjit-discord.age`   | Discord webhook URL                                               |

The id of the OAuth client is in `tsjit.nix`. Whoever holds that client can open
every level, so give it no other scope and use it nowhere else.

Nothing is backed up. After losing `/var/lib/tsjit`, make a new tailnet key.
Requests are lost at a restart; open access is not, because Tailscale holds it.

## Writing a secret

Every `put`, `activate` and `delete` needs the tsjit level `secrets-write`, from your
own devices too. Ask on one device and approve on another: the device that asks
cannot answer. What each box may write is in the policy.

tsjit down: set the attribute yourself, from the infrastructure repo on your own
device. It ends by itself after 30 minutes.

```sh
token=$(curl -s -d "client_id=$TAILSCALE_OAUTH_CLIENT_ID" \
  -d "client_secret=$TAILSCALE_OAUTH_CLIENT_SECRET" \
  https://api.tailscale.com/api/v2/oauth/token | jq -r .access_token)
node=$(curl -s -H "Authorization: Bearer $token" \
  https://api.tailscale.com/api/v2/tailnet/-/devices |
  jq -r '.devices[] | select(.name == "krair.dalby.ts.net") | .nodeId')
curl -sS -H "Authorization: Bearer $token" \
  "https://api.tailscale.com/api/v2/device/$node/attributes/custom:jitSecretsWrite" \
  --json "$(jq -n '{value: true, expiry: (now + 1800 | todate)}')"
```

setec down: the value is in the 1Password vault `ts1p`, to read. An edit there
rotates nothing: ts1p keeps the versions in `ts1p-meta`.

## After you rotate a secret

Each host has its own cache, so the standby can still hold the old value. Flush
both, from your own device under level `secrets-write`. The level on deploy.giga and
the dev boxes has no `delete`, and is refused:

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

5. ts1p.ldn serves the traffic now. Give it back, as above.
