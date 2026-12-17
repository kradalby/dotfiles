# Incus snapshots: what they are good for

How Incus snapshots work, what they protect against, and the policy that
follows for guests on our Incus hosts. Behaviour is as of Incus 7.7 on ZFS,
which every pool uses. Pool layout and per-guest settings live in
`~/git/infrastructure/incus/`; this file does not repeat them.

## Short answer

A snapshot is an undo button, not a backup. It lives in the same pool, under
the same encryption key, and belongs to the VM it was taken from. Data that
cannot be recreated needs a copy that leaves the host.

| What goes wrong                      | Does a snapshot save you?                                                                              |
| ------------------------------------ | ------------------------------------------------------------------------------------------------------ |
| VM is corrupt, bad upgrade, bad edit | Yes, if a snapshot from before the damage exists. Everything after it is gone.                         |
| A file was deleted inside the VM     | Yes, but clumsy and risky. See "One file".                                                             |
| VM is deleted (`incus delete`)       | No. Incus deletes every snapshot of the VM with it.                                                    |
| One disk breaks                      | Only the pool layout decides. A mirror or raidz keeps VM and snapshots; a single-disk pool loses both. |
| The pool is lost                     | No. A lost host whose pool survives keeps them; see "Rebuilding an IncusOS host".                      |
| Pool encryption key is lost          | No. The pool is unreadable, snapshots included.                                                        |
| Damage is older than the retention   | No. Every snapshot has it.                                                                             |

## Which tool where

- Off-host copy (restic, litestream): data that cannot be recreated.
- Snapshot: a rollback is faster than a rebuild and the guest rewrites little.
- Both: data that cannot be recreated, in a guest where upgrades can go wrong.
- Neither: the guest is rebuilt from Nix and holds nothing else.

"Rebuilt from Nix" still needs a new SSH host key and a new tailnet enrolment.
A guest that is not listed follows these four rules. The table says what a
guest should have; the guest model and the machine configs say what it has.

| Guest              | Off-host copy | Snapshot           | Why                                                                                        |
| ------------------ | ------------- | ------------------ | ------------------------------------------------------------------------------------------ |
| gw.giga            | no            | no                 | No state.                                                                                  |
| headscale.giga     | yes           | yes                | Wherever the service runs, its litestream, restore test and restic dump run with it.       |
| hermes             | yes           | yes                | restic leaves out browser state and credentials on purpose; a rollback brings them back.   |
| mail               | yes           | yes                | Snapshot is for a failed upgrade only. See "Mail".                                         |
| git                | yes           | yes                | Repositories.                                                                              |
| web.giga           | yes           | yes                | SQLite apps and uploaded files.                                                            |
| storage.giga, root | no            | yes                | Costs almost nothing.                                                                      |
| storage.giga, data | yes           | yes, on the volume | Garage data is backed up off-site as standard. Snapshot is the fast restore.               |
| dev.ldn, dev.giga  | yes           | no                 | Builds rewrite much of the disk, so snapshots would pin a lot of space.                    |
| home.ldn           | yes           | yes                | Small. HomeKit pairing keys are painful to lose.                                           |
| proton.ldn         | no            | yes                | Mail is upstream. A lost VM means a new Bridge password, which the login probe also needs. |
| ts1p.ldn           | no            | no                 | A cache. Secrets come from 1Password.                                                      |
| storage.ldn        | yes           | no                 | Data is on a passed-through disk, which Incus cannot snapshot. sanoid runs inside.         |
| garnix             | no            | no                 | Not backed up by decision (`machines/garnix/default.nix`).                                 |

## Space

A snapshot is free when taken. It then keeps every block it references that
the VM later overwrites or frees. Its cost follows how much the guest
rewrites, not the configured disk size.

- VM disks are sparse. A pool can be overcommitted, and snapshots add to what
  is really used. When the pool is full, every guest on it gets write errors.
  Alert on pool free space, not only on disk space inside the guest.
- Space comes back when the last reference is gone: the snapshots have
  expired and no copy made from them remains. TRIM in the guest alone does
  not free it.
- The API reports `size` for each instance snapshot. On ZFS that is the space
  unique to that snapshot, so the sum understates the total. Custom volume
  snapshots report no size. Pool usage is the number to trust.

## What a VM snapshot holds

- Root disk, UEFI variables, TPM state.
- The instance's own config and devices.
- Not memory, unless `--stateful`; we do not use it.
- Not independent custom volumes, and never a raw passed-through disk.

A custom volume is attached in one of two ways:

- Independent: its own `snapshots.*` keys on the volume, its own restore, and
  it outlives the VM. Use this for data.
- `dependent=true` on the disk device: snapshotted, restored and deleted with
  the VM. The volume cannot have `snapshots.*` keys or snapshots of its own,
  and one that already has snapshots cannot be attached this way.

A dependent disk has sharp edges. Attaching one to a VM that already has
snapshots backfills those snapshot names with the volume's current content,
so an older restore mixes points in time. A restore rolls the dependent disks
back one by one before the root disk; an error on the way leaves a mix. Take a
fresh snapshot after any change of attached disks.

## Snapshots inside the guest

An Incus snapshot is taken from outside and covers a whole disk. A guest
whose root is ZFS (`common/incus-zfs.nix`) can also take its own snapshots
with sanoid, one dataset per service under `rpool/data`. Nothing does this by
itself: each dataset is created by hand, and the guest declares its sanoid
policy. Those can roll back one
service without touching the rest of the VM, and the backup reads from them
instead of from live files. They live inside the VM's disk: an Incus
rollback takes them back too, and losing the VM loses them.

## Consistency

Incus does not freeze filesystems inside the guest. A restored snapshot looks
like the VM after a power cut at that moment.

- SQLite (WAL) and Postgres recover from that when the database and all its
  files are on one disk.
- Root disk and dependent volumes are snapshotted one after the other, not at
  one instant. Independent volumes are snapshotted on their own schedule.
- A root disk rolled back alone can pair old software with data on an
  independent volume that a newer version already migrated.
- A snapshot is never an application-level copy. Keep dumping inside the guest
  (`services.sqlite-backup`, `pg_dump`) for the off-host copy.

### Mail

A database that recovers is not a mail store that is whole. A rollback drops
mail accepted after the snapshot and can bring back a queue of messages that
were already delivered.

- Before an upgrade: stop Stalwart, then snapshot.
- Restore with the VM stopped, and start it with SMTP closed in both
  directions until the queue is checked.
- The off-host backup follows Stalwart's order: data store first, then blobs,
  with no blob purge in between.

## Restore

Stop the VM first with `incus stop <vm>`. A restore of a running VM kills it
without a clean shutdown and starts it again afterwards.

- In place: `incus snapshot restore --diskonly <vm> <snap>`. Without
  `--diskonly` the config and devices from the snapshot also come back, which
  can undo delete protection or a schedule and leaves Terraform drift.
- Only the newest snapshot can be restored in place. A scheduled snapshot
  taken after a manual one therefore blocks the manual one.
  `zfs.remove_snapshots` on the volume lifts that by destroying every newer
  snapshot, but not for a VM with a dependent disk and not past a copy made
  from the VM; do not set it.
- Older snapshot: a recovery copy, see below.
- Independent volume: `incus storage volume snapshot restore`, newest only,
  with every VM that uses it stopped. For an older one,
  `incus storage volume copy <pool>/<vol>/<snap> <pool>/<new-vol>`.

### Recovery copy

`incus copy <vm>/<snap> <new-vm>` makes a new VM from any snapshot. The copy is
the same machine: same tailnet key, same addresses, same device list, same
delete protection and snapshot schedule. A copy that starts
with the original's NIC, data volume, raw disk or USB device reaches
production. Incus refuses some of these, but not all and not always before the
first start, so do not rely on it.

Override at copy time, one `-d` per device that is not the root disk:

    incus copy <vm>/<snap> <new-vm> \
      -d <device>,type=none \
      -d <dependent-disk>,source=<new-volume> \
      -c boot.autostart=false \
      -c security.protection.delete=false \
      -c snapshots.schedule=@never

`type=none` drops a NIC, a raw disk, a USB device or an independent volume.
Keep the TPM device.
A dependent disk holds data that belongs to the snapshot, so it gets a new
volume name instead and Incus copies its content.

A NIC that comes from a profile needs the same `type=none` override. Read
`incus config show --expanded <new-vm>` before the first start. To reach data
from an independent volume, attach a copy of that volume's snapshot, never the
volume itself. Delete the recovery copy and any volume copy when done. A
copy of an independent volume is not deleted with the VM and inherits the
snapshot schedule.
While a copy exists it pins space and can block an in-place restore of the
original.

### One file

`incus file` refuses snapshots, and IncusOS has no shell to mount one. Make a
recovery copy with no NIC, start it, and pull the file with
`incus file pull`. restic is the easier path.

## Schedule and retention

- Keys: `snapshots.schedule`, `snapshots.expiry`, `snapshots.pattern`, on an
  instance, a profile or an independent volume.
- Several schedules are separated by `", "`. The list is then split on every
  comma, so a cron field with a comma list cannot be used with it.
- One expiry covers all of them. Tiers such as "7 daily + 2 weekly" cannot be
  expressed.
- `@daily` is a fixed random time per instance, not midnight. A cron line is
  read in the host's local time.
- Expiry is stamped when the snapshot is taken.
- A manual snapshot expires too: it uses `snapshots.expiry.manual`, or
  `snapshots.expiry` when that is unset. Pass `--no-expiry` or `--expiry`.
- A schedule is an attempt. A stopped VM is skipped unless
  `snapshots.schedule.stopped` is set, and a run missed while Incus was down is
  not made up. Pruning continues either way, so a VM that stays stopped, or a
  schedule that keeps failing, ends with no scheduled snapshots.

## Getting data off the host

- `incus export` writes a full archive every time, with the instance's
  snapshots and dependent volumes. Independent volumes are exported
  separately. Backups that the server stores, and some exports, are staged
  in the server's backups directory. On the IncusOS hosts that is
  `storage.backups_volume`, in the system pool.
- `incus copy --refresh` to a second Incus host is a mirror, not history. It
  first deletes target snapshots that the source no longer has, then
  transfers. With no snapshot common to both sides it replaces the target, or
  fails after it has already removed part of the target's history. An independent volume
  needs its own refresh.

## Rebuilding an IncusOS host

`~/git/infrastructure/incus/giga.md` has the procedure. A mirrored pool
survives a lost boot disk, but the host is reinstalled, and the surviving
pool is imported with its old key. What must exist outside the host:

- The IncusOS system backup: OS state and pool keys.
  `incus admin os system backup <host>: <file>`.
- The Incus application backup: the Incus database and certificates.
  `incus admin os application backup <host>:incus <file>`. Without it,
  projects, profiles and networks are recreated first, then
  `incus admin recover` finds instances and volumes on the pool. Volume
  schedules and snapshot expiry are then set again.
- A way to reach the pool keys that does not run on that host.

Both files are secrets. Take them again after a pool or key change.

## Rules

1. Every guest marked "yes" under off-host copy has one, with a restore that
   was verified.
2. Guests marked "yes" under snapshot get a daily schedule and a 14 day
   expiry. Every guest with snapshots also has
   `security.protection.delete=true`; core-giga sets it on all guests. The
   guard stops `incus delete` of the VM. It does not stop deleting a single
   snapshot, and `incus move` and `incus project delete --force` pass it. A
   Terraform destroy or replace stops the VM before Incus refuses, so read
   every plan for a replace.
3. Data goes on an independent volume with its own schedule.
4. A database and all its files stay on one disk.
5. Before a risky change, stop the service that writes, then snapshot the VM
   and each of its independent volumes:
   `incus snapshot create --no-expiry <vm> pre-<change>` and
   `incus storage volume snapshot create --no-expiry <pool> <vol> pre-<change>`.
   Roll back all of them together, before the next scheduled snapshot, or by
   recovery copy after it. Delete them when the change has settled.
6. Each pool has a free-space alert.

## Metric

Nothing watches snapshots: the Incus metrics endpoint has nothing about
them. This is the contract for an exporter of ours that is not built. It
reads the Incus API with a read-only identity.

- `incus_snapshot_last_created_timestamp_seconds{host,project,pool,kind,name}`
- `incus_snapshots{host,project,pool,kind,name}`
- `incus_snapshot_next_expiry_timestamp_seconds{host,project,pool,kind,name}`,
  absent when no snapshot has an expiry.

`host` and, for `kind="instance"`, `name` and `project` match the
`job="incus"` series. `kind` is `instance` or `volume`.

Age alone can stay green. A guest or volume with no snapshot has no series,
and a manual snapshot hides a failed schedule. So:

- Scheduled snapshots get their own `snapshots.pattern`, and the age series
  counts only those. A manual snapshot always gets an explicit name outside
  that pattern; an unnamed one uses the pattern too.
- The alert compares against the list of guests and independent volumes that
  should have a schedule.
- A failed collection is its own alert.
- A stopped VM is exempt; its independent volumes are not.
