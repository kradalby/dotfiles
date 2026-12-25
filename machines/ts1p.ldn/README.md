# ts1p.ldn

Runs [ts1p](https://github.com/kradalby/ts1p), the server behind `setec`. The
secrets are in the 1Password vault `ts1p`. ts1p reads them with a service
account token, `secrets/ts1p-op-token.age`, and keeps them in memory.

Two tailnet nodes: `ts1p-ldn` is the host, `setec` is the service. The identity
of `setec` is in `/var/lib/ts1p/tsnet`.

## Revoke setec's access to 1Password

When this host, a copy of its disk or the token may be in the wrong hands. The
token reads and writes every secret in the vault, from anywhere, without the
tailnet: no grant or audit log here covers that. A copy of the disk can also
come up as `setec` and collect what the fleet sends it.

It cuts off the whole fleet. What runs keeps running, but nothing gets a secret:
the mail store stays locked after a reboot, and deploys that need a secret fail.
For one lost host, remove its node from the tailnet instead.

1. On 1password.com: Developer, Service accounts, the account of this vault,
   Revoke Token. Its access to the vault
   [ends at once](https://developer.1password.com/docs/service-accounts/manage-service-accounts/).
2. Remove the nodes `setec` and `ts1p-ldn` from the tailnet, also when you still
   have the host. Until ts1p restarts it serves what it has in memory, revoked
   token or not, and this ends that too.
3. Revoke the tailnet auth keys that are still valid. The host's SSH key decrypts
   `tailscale-preauthkey.age`, and the token file may hold one more.
4. See what was read and changed. The account's Item Usage Report in 1Password
   covers the token; `/var/lib/ts1p/audit.log` covers setec's own clients only,
   and whoever had the host could edit it.

Then give access back, and only then replace the secrets: that needs setec.

## Give access back

1. If the host was taken, reinstall it and change its key in
   `secrets/secrets.nix`: the old one decrypts the new token. Else delete
   `/var/lib/ts1p/tsnet`, and log the host in again with `tailscale up`, from the
   Incus console.
2. A new service account, for the vault `ts1p` only, read and write. Its token,
   and `TS_AUTHKEY` with a new single-use key for the node `setec`, go in
   `ragenix --rules secrets/secrets.nix -e secrets/ts1p-op-token.age`:
   `OP_SERVICE_ACCOUNT_TOKEN=...`.
3. Both nodes are new to the tailnet: put their device IDs and tags in
   `tailscale/device_tags.tf` in the infrastructure repo, `tag:secrets` for
   `setec`. Without the tag no grant reaches it.
4. Deploy. `setec -s https://setec.dalby.ts.net list` from dev.ldn must answer.
   What a deploy needs meanwhile, `secret` reads from 1Password with the `op` CLI
   and your own account.

## Replace every secret in the vault

At its source first, then `setec put <name>` and `setec activate <name> <version>`.
Not in the 1Password app: ts1p keeps the versions in `ts1p-meta`, and an edit of
`value` changes nothing. A ZFS key needs a new dataset too:
[mail.giga](../mail.giga/README.md#move-the-store-to-a-new-dataset). Delete the old
versions last. 1Password keeps its own history of an item.
