# dev.giga

Second dev box beside dev.ldn, on core.giga, from `profiles/dev`: same tools,
tokens and repositories. dev.ldn keeps the standing agents of the pool, the subnet
routes and the LAN duties. The fleet is deployed from [deploy.giga](../deploy.giga).
dev.giga deploys only web.giga, and only after an approval in tsjit. No Syncthing
here, by choice.

Its disk is on `scratch`, one disk, no snapshots: work is safe only once
pushed or backed up by restic.

## Rebuild

First boot: [Bringing up a guest](../core.giga/README.md#bringing-up-a-guest).
Recipients for `hosts.dev-giga`, besides `global`: `restic-dev-giga-token.age`,
`headscale-kradalby-dev-giga-preauthkey.age` and
`headscale-sfiber-dev-giga-preauthkey.age`.

1. Before the first closure, a fresh single-use key for each headscale network.
   From the repo root on dev.ldn, then commit. ragenix accepts empty input, so
   `put` refuses an empty key:

   ```sh
   put() { [ -n "$2" ] && printf %s "$2" | ragenix --rules secrets/secrets.nix --editor - --edit "secrets/headscale-$1-dev-giga-preauthkey.age"; }
   put kradalby "$(ssh root@core-oracldn headscale auth keys create kristoffer --expiry 48h)"
   put sfiber "$(cd ~/git/sfiber && nix develop --command sf-ssh -l root headscale 'headscale auth keys create kd@sandefjordfiber.no --expiry 48h')"
   ```

2. After the first closure, the tailnet: the shared join key carries only
   `tag:server`, and a key must carry every tag the node asks for. From dev.ldn:

   ```sh
   authkey kradalby -tags tag:server,tag:backup-client,tag:dev | incus exec core-giga:dev --env PATH=/run/current-system/sw/bin -- sh -c 'umask 077; cat > /run/agenix/tailscale-preauthkey; systemctl restart tailscaled-autoconnect'
   ```

3. Only if the restic repositories are gone: `restic-tjoda init`,
   `restic-ldn init`, `restic-jotta init` as root. Run each
   `restic-backups-<site>` once and restore one file from each.
4. As kradalby: `codex login --device-auth`, and `opencode auth login`. Both
   renew themselves, so one login per box, never a copy of another box's file.
