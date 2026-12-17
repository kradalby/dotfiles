# storage.giga

Storage VM on core-giga. S3 (garage) for apps. Later: the Jottacloud restic proxy.

## Decisions (kradalby)

- **S3 only.** No restic rest-server here. Restic sites stay tjoda, ldn, jotta.
- **Independent garage sites.** `s3-tjoda` and `s3-giga` are separate single-node
  garages with their own buckets, keys and admin token. No cluster.
- **No mirror between sites.** An app that needs two copies writes to both sites.
  Data on this VM has only same-pool Incus snapshots; that is accepted.
- **Disk:** the data volume takes about all of the HDD pool.
- **Jotta proxy** (`rclone serve restic`, VIP `restic-jotta`) moves here from
  core.tjoda as the last step.
- **Forge** is a separate package and VM (`git.giga`, branch `giga-forge`).

## Shape

Owned by giga-vm-layout in `~/git/infrastructure` (`incus/giga_model/main.tf`,
`guest_base.storage`); see `machines/core.giga/layout.md`.

- Incus guest `storage`, segment `internal`, fixed lease.
- Root on pool `fast`. Block volume `storage-data` on pool `storage` (raidz2),
  device `data`, `dependent = false`, own daily snapshots.
- The guest formats the block device and mounts it at `/storage`.
- Garage metadata and data both live under `/storage/garage`: Incus does not
  snapshot the root disk and the volume at the same instant.
- `garage meta snapshot` timer runs before the volume snapshot time. Incus
  snapshots are crash-consistent only.
- Reach: tailnet only. VIP `svc:s3-giga`, tcp:9000 (S3) and tcp:3903 (admin,
  metrics).

## Steps

1. This repo: host config, garage, monitoring. (branch `giga-storage`)
2. Infrastructure: `svc:s3-giga`, grants, device tags; tofu root for giga
   buckets when the first consumer exists.
3. kradalby applies the Incus model; bootstrap as in `machines/hermes/README.md`.
4. Add the host key to `secrets/secrets.nix`; create `secrets/garage-giga.age`
   (RPC secret and admin token); store the admin token in setec at
   `garage/giga/admin-token`.
5. Consumers opt in per app. Existing litestream hosts stay on `s3-tjoda` until
   moved on purpose.
6. Last: move the Jotta proxy.

## Jotta proxy move (step 6)

Jotta rotates the refresh token on every refresh. Two live copies of
`rclone.conf` kill the login. Order:

1. Stop `rclone-jotta` on core.tjoda and remove its VIP.
2. Log in fresh on storage.giga (`/var/lib/rclone-jotta/rclone.conf`); do not
   copy the old file while the old unit can run.
3. Advertise `restic-jotta` from storage.giga. Clients keep the same URL.
4. core.tjoda's own jotta job changes from `127.0.0.1:56900` to the VIP.
