# ts1p.ldn

Runs [ts1p](https://github.com/kradalby/ts1p), the standby behind `setec`. How it
shares that name with the primary: [ts1p.giga](../ts1p.giga). The secrets are in
the 1Password vault `ts1p`. ts1p reads them with a service account token,
`secrets/ts1p-op-token.age`, and keeps them in memory.

Two tailnet nodes: `ts1p-ldn` is the host, `setec-ldn` is ts1p. The identity of
`setec-ldn` is in `/var/lib/ts1p/tsnet`.

ts1p.giga has its own token for the same vault, in `secrets/ts1p-giga-env.age`,
and the nodes `ts1p-giga` and `setec-giga`.

## Join setec-ldn again

This makes `setec-ldn` the younger node, so ts1p.giga is primary again. ts1p.giga
must serve `setec` first.

1. A new key, in the infrastructure repo:
   `tofu apply -replace='tailscale_tailnet_key.setec["ldn"]'`, then
   `tofu output -json setec_authkeys`. Put it in `ts1p-op-token.age` as
   `TS_AUTHKEY`.
2. Remove the node `setec-ldn` from the tailnet, else the new one gets another
   name.
3. On this host, `systemctl stop ts1p` and move `/var/lib/ts1p/tsnet` away.
4. Deploy. Put the new device id in `tailscale/device_tags.tf` in the
   infrastructure repo.

## Revoke setec's access to 1Password

When this host, a copy of its disk or the token may be in the wrong hands. The
token reads and writes every secret in the vault, from anywhere, without the
tailnet: no grant or audit log here covers that. A copy of the disk can also
come up as `setec-ldn`, serve `setec`, and collect what the fleet sends it.

The steps are for ts1p.ldn. If ts1p.giga leaked, do them for its token and nodes.
If you cannot tell which, do them for both. A leak at either one means every
secret in the vault is out.

Revoked for both hosts, it cuts off the whole fleet. What runs keeps running, but
nothing gets a secret: the mail store stays locked after a reboot, and deploys
that need a secret fail. Revoked for the primary only, stop ts1p there too: it
keeps the traffic while it runs, also without a working token.
For one lost host, remove its node from the tailnet instead.

1. On 1password.com: Developer, Service accounts. Look at every account that can
   read the vault `ts1p`: there should be one per host. Revoke Token on the one
   that leaked; if both hosts share one, that stops both. Its access to the vault
   [ends at once](https://developer.1password.com/docs/service-accounts/manage-service-accounts/).
2. Remove the nodes `setec-ldn` and `ts1p-ldn` from the tailnet, also when you still
   have the host. Until ts1p restarts it serves what it has in memory, revoked
   token or not, and this ends that too. If you cannot get into the tailnet admin,
   stop `ts1p` or the whole VM on the Incus console, and get the admin back: a
   copied identity stays online until then.
3. In the Tailscale admin, revoke the OAuth clients whose secrets are in the
   vault, since they can make new keys, and every auth key that is still valid.
   The host's SSH key decrypts `tailscale-preauthkey.age`, and the token file may
   hold one more. That does not remove devices that already joined with them: go
   through the machines, users and the configuration audit log, and remove what
   is not yours. Do this before setec comes back.
4. See what was read and changed. The account's Item Usage Report in 1Password
   covers the token; `journalctl -u ts1p` on each host covers setec's own clients
   only, and whoever had the host could edit it.

Then give access back, and only then replace the secrets: that needs setec.
Meanwhile `secret` reads from 1Password with the `op` CLI and your own account.

## Give access back

The order matters: this repo is public, and the old host key decrypts every new
secret made for it.

1. Unless only the token leaked, a new host key first. Reinstall the host if
   someone was on it. Else, on the Incus console, stop `ts1p`, delete
   `/var/lib/ts1p/tsnet`, and replace `/etc/ssh/ssh_host_ed25519_key`.
2. Put the new public key in `secrets/secrets.nix`, and run
   `ragenix --rules secrets/secrets.nix -r`. Nothing new may be encrypted before
   this.
3. Log the host in with `tailscale up`, from the console, and give the node
   `tag:server` in the Tailscale admin. By hand, because `tofu` used the OAuth
   client you revoked.
4. A new service account, for the vault `ts1p` only, read and write. Its token,
   and a new single-use auth key for the node `setec-ldn`, go in
   `ragenix --rules secrets/secrets.nix -e secrets/ts1p-op-token.age`:
   `OP_SERVICE_ACCOUNT_TOKEN=...` and `TS_AUTHKEY=...`.
5. Deploy, and `systemctl restart ts1p` on the host. Now the node `setec-ldn` exists:
   give it `tag:secrets`. Without the tag no grant reaches it.
6. From dev.ldn this must answer:

   ```sh
   export SETEC_SERVER=https://setec-ldn.dalby.ts.net
   setec list
   ```

7. A new OAuth client, its ID and secret in setec. Then the new device IDs of both
   nodes in `tailscale/device_tags.tf` in the infrastructure repo, and apply.

## Replace every secret in the vault

- At its source first, then `setec put <name>` and
  `setec activate <name> <version>`. Not in the 1Password app: ts1p keeps the
  versions in `ts1p-meta`, and an edit of `value` changes nothing.
- Not so for a ZFS key: activated too early, it locks the store at the next
  reboot. It needs a new dataset first:
  [mail.giga](../mail.giga/README.md#move-the-store-to-a-new-dataset).
- Delete the old versions last. 1Password keeps its own history of an item.
