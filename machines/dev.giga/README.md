# dev.giga

Second dev box beside dev.ldn, on core.giga, from `profiles/dev`. dev.ldn
keeps the deploy and triage agents, the subnet routes and the LAN duties.

Its disk is on `scratch`, one disk, no snapshots: work is safe only once
pushed or backed up by restic.

First boot: [Bringing up a guest](../core.giga/README.md#bringing-up-a-guest).
Recipients for `hosts.dev-giga`, besides `global`:
`restic-dev-giga-token.age`.

## Off until provisioned

`default.nix` forces these off; drop the override once provisioned.

- `services.tailscales.sfiber`: add `hosts.dev-giga` to
  `headscale-sfiber-client-preauthkey.age`, with a fresh single-use key.
- `services.tailscales.headscale`: a key in a new
  `secrets/headscale-kradalby-dev-giga-preauthkey.age`.
- `services.syncthings.personal`: run once for the device ID, add
  `"dev.giga"` to `metadata/syncthing.nix`, add `svc:syncthing-dev-giga` in
  infrastructure `tailscale/` (`services.tf`, `policy.hujson`), deploy
  dev.giga, then core.oracldn.

## After first boot

1. `restic-tjoda init`, `restic-ldn init`, `restic-jotta init` as root; the
   jobs do not create the repositories. Run each
   `restic-backups-<site>` once and restore one file from each.
2. `codex login` as kradalby: its probe pages until then.
