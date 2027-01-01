# gigabuilder

Build host and binary cache of the fleet: tsnixcache serves this host's
`/nix/store`. Also the VM host for [garnix](../garnix/README.md) and the
outbound mail relay. [Gradient](gradient.md) replaces garnix in phases.

| Disk    | Pool     | Holds                                                                 |
| ------- | -------- | --------------------------------------------------------------------- |
| nvme1n1 | `rpool`  | OS and `/nix`                                                         |
| nvme0n1 | `vmpool` | VM disks, and under `vmpool/data` build scratch, PostgreSQL, Gradient |

`vmpool` belongs to Incus but holds more than its data. **Never run
`incus storage delete` on it.**

## If disk 1 dies

The store is gone and can be rebuilt. The rest of the fleet falls back to other
caches, but hosts that only build here can not deploy until it is back.

1. Replace the disk and install NixOS on a new `rpool` with `rpool/root` and
   `rpool/nix` (`sync=disabled` on the second). Use an installer whose ZFS can
   import `vmpool`. Leave the other disk alone. Put the new `/boot` UUID into
   [`hardware-configuration.nix`](hardware-configuration.nix) and keep
   `networking.hostId`.
2. The agenix identity was the SSH host key. Put the new public key in place of
   the old one in `secrets/secrets.nix`, `common/rnb-builders.nix` and
   `machines/garnix/default.nix`, then run
   `ragenix --rules secrets/secrets.nix --rekey` with a personal key. Without this no secret decrypts.
3. The tailnet identities are gone too, and spent join keys do not work twice.
   Remove the old nodes, or the new ones get a `-1` name. Make new keys for:
   - the host on the kradalby tailnet (`tailscale-preauthkey`) and on the sfiber
     headscale (`headscale-sfiber-client-preauthkey`, shared, check that it is
     still valid),
   - tsnixcache on the kradalby tailnet (`tsnixcache-tskey`),
   - tsnixcache on the sfiber headscale (`tsnixcache-sfiber-tskey`).
4. `tsnixcache-sign-key` is in agenix. Keep it: every host trusts it.
5. Import the pool with `zpool import -f vmpool`. The datasets survived. Make
   `/var/lib/nix-build` immutable again **before** its dataset is mounted, as in
   [phase 1, step 2](gradient-phase1.md).
6. Incus lost its database, not the VM disks. Recover them with
   `incus admin recover`, before the preseed tries to make a pool on `vmpool`.
7. Gradient's database survived, but the store paths and GC roots it lists are
   gone. Let Gradient start with an empty database: its state is declarative.

## If disk 2 dies

The cache and the host go on. Builds fail, Gradient and the VMs are down. After
a new pool and the datasets of phase 1, restore the PostgreSQL dump from
`/var/backup/postgresql` or restic **before** Gradient starts: with an empty
database it deletes its GC roots.

### If disk 2 hangs

The disk is present but does not answer. Boot waits for it before SSH and
Tailscale start. After stage 1 each step has a time limit (`builder.nix`), so the
host comes up late, after up to about ten minutes. Wait before you use the
console or reset the machine again.

Stage 1 has no time limit. The import of `rpool` there scans every disk, and a
disk that hangs can hold it forever. If the host is still away after that time,
remove the disk and reset the machine.

When the host is up, two things differ from a dead disk:

- **The cache is down too.** Incus opens its storage before it makes the bridge,
  and hangs there. Without the bridge address tsnixcache does not start. The
  cache comes back when the disk is removed and the host rebooted.
  [Phase 3, step 2](gradient-phase3.md#steps) ends this dependency.
- `zpool` and `zfs` can hang for every pool, because the stuck import holds a
  lock in the kernel.

Remove the disk and reboot. If the import was only slow, start what failed:
`systemctl restart zfs-import-vmpool`, then the mounts and services on it, then
`incus` and `tsnixcache`.
