# dev.giga

Second dev box beside dev.ldn, on core.giga, from `profiles/dev`. dev.ldn
keeps the deploy and triage agents, the subnet routes and the LAN duties.

Its disk is on `scratch`, a single-disk pool with no snapshots: work counts
as safe only once pushed or backed up by restic.

## Off by design

- From `common/incus-vm-giga.nix`: no exit node, app connector or subnet
  routes, nothing open on the segment.
- No `tag:gateway`: it routes nothing.

## Off until provisioned

`default.nix` forces these off. Each line says what turns it on; then drop
the override.

| what                                       | provision                                                                                                                                                                                                                                                                                                                    |
| ------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `services.tailscales.sfiber`               | `hosts.dev-giga` in the recipients of `headscale-sfiber-client-preauthkey.age`, and a fresh single-use key from headscale.sandefjordfiber.no in it                                                                                                                                                                           |
| `services.tailscales.headscale`            | a key from headscale.kradalby.no in a new `secrets/headscale-kradalby-dev-giga-preauthkey.age` (`u ++ [ hosts.dev-giga ]`)                                                                                                                                                                                                   |
| `services.syncthings.personal` and its VIP | run it once to get the device ID; add `"dev.giga"` to `metadata/syncthing.nix`; in infrastructure `tailscale/`, add `svc:syncthing-dev-giga` to `services.tf` and to the `tag:monitoring` grant in `policy.hujson` beside `svc:syncthing-dev-ldn`; deploy dev.giga, then core.oracldn, which scrapes the VIP once advertised |

## Before first boot

Follow [Bringing up a guest](../core.giga/README.md#bringing-up-a-guest).
Recipients for `hosts.dev-giga`, besides `global`:

- `restic-dev-giga-token.age`: `u ++ [ hosts.dev-giga ]`.

## After first boot

1. Restic: the three repositories do not exist yet and the jobs do not
   create them. As root: `restic-tjoda init`, `restic-ldn init`,
   `restic-jotta init`. Then start each `restic-backups-<site>` unit once and
   restore a file from each (`restic-<site> restore latest --include <file>
--target /tmp/r`).
2. `codex login` as kradalby: the Codex remote control probe pages until
   then.

Claude runs on the setec token, so no Remote Control. For it, set
`my.dev.claudeLogin = true` as dev.ldn does and `/login` once.
