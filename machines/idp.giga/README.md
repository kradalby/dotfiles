# idp.giga

VM on core.giga that runs [tsidp](https://github.com/tailscale/tsidp) at
`https://idp.dalby.ts.net`. It signs who you are for the apps below, from your
tailnet login. Root here can log in to them as anyone, so nothing else runs here.

| Client                | Login                     |
| --------------------- | ------------------------- |
| [`hermes`](../hermes) | Webapp, `hermes-oidc.age` |

Two tailnet nodes: the host `idp-giga` (`tag:vault`, `tag:bk-idp-giga`) and tsidp
itself, `idp` (`tag:idp`). The owner registers clients on its page; the policy
refuses anyone else.

Ways in: root over SSH from the owner's devices; level `admin` for a deploy;
`incus exec core-giga:idp`, which does not depend on tsidp. tsidp down stops new
logins to the clients above and nothing else.

## State

`/var/lib/private/tsidp`, on its own dataset. It holds the signing key
(`oidc-key.json`), the clients with their secrets (`oidc-funnel-clients.json`) and
the node key (`tailscaled.state`). A copy of it can sign logins and can be the node
`idp`. tsidp does not start without it. Logins in progress are only in memory: a
restart ends them.

Never run tsidp on two hosts with the same state.

## Bring-up, also after losing the VM

Follow [Bringing up a guest](../core.giga/README.md#bringing-up-a-guest), but keep
the host key out of `hosts` in `secrets/secrets.nix`, and use the join key from the
infrastructure repo, `tofu output -raw idp_giga_authkey`. It works once.

1. The dataset, before the first closure:

   ```sh
   zfs create -o mountpoint=/var/lib/private/tsidp rpool/data/tsidp
   ```

2. Put the state back before tsidp starts. The owner of the files does not matter,
   systemd sets it:

   ```sh
   restic-jotta restore latest:/run/backup/jotta/tsidp --target /var/lib/private/tsidp
   systemctl restart tsidp
   ```

3. Check that the signing key is the old one: `kid` from
   `https://idp.dalby.ts.net/.well-known/jwks.json` before and after.

Without a backup: write `{}` to `tailscaled.state`, give tsidp a single-use key with
`tag:idp` once as `TS_AUTH_KEY`, delete the old node, and register every client again.
