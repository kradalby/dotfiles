# ts1p.ldn

Runs [ts1p](https://github.com/kradalby/ts1p), the server behind `setec`. The
secrets are in the 1Password vault `ts1p`. ts1p reads them with a service
account token, `secrets/ts1p-op-token.age`, and keeps them in memory.

Two tailnet nodes: `ts1p-ldn` is the host, `setec` is the service.

## Revoke setec's access to 1Password

When this host, a copy of its disk or the token may be in the wrong hands. The
token reads every secret in the vault, from anywhere, without the tailnet: no
grant or audit log here covers that.

It cuts off the whole fleet. What runs keeps running, but nothing gets a secret:
the mail store stays locked after a reboot, and deploys that need a secret fail.
For one lost host, remove its node from the tailnet instead.

1. On 1password.com: Developer, Service accounts, the account of this vault,
   Revoke Token. Its access to the vault
   [ends at once](https://developer.1password.com/docs/service-accounts/manage-service-accounts/).
2. Stop the server. Until it restarts it serves what it has in memory, revoked
   or not:

   ```sh
   ssh root@ts1p-ldn systemctl stop ts1p
   ```

   No access to the host any more: remove the nodes `setec` and `ts1p-ldn` from
   the tailnet.

3. See what was read. The account's Item Usage Report in 1Password covers the
   token; `/var/lib/ts1p/audit.log` covers setec's own clients only, and whoever
   had the host could edit it.
4. Replace every secret in the vault, at its source. Read them with the `op` CLI
   and your own account; `secret` does that by itself while setec is down. A ZFS
   key needs a new dataset too:
   [mail.giga](../mail.giga/README.md#move-the-store-to-a-new-dataset).
   1Password keeps old versions of an item.

## Give access back

1. A new service account, for the vault `ts1p` only, read and write.
2. `ragenix --rules secrets/secrets.nix -e secrets/ts1p-op-token.age`, as
   `OP_SERVICE_ACCOUNT_TOKEN=...`. If the host was taken, reinstall it first and
   change its key in `secrets/secrets.nix`: the old one decrypts the new token.
3. Deploy, then `setec list` from dev.ldn.
