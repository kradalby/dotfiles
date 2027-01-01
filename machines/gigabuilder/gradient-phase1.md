# Gradient phase 1: host window

Goal: Gradient runs on the host, with its limits, beside the running garnix VM.
garnix stays the CI.

Design and rules for every phase: [gradient.md](gradient.md).

## Before starting

- One announced, CI-idle window.
- The garnix VM keeps running (idle during the pressure test).
- [ ] The unit that makes the sfiber GC roots is merged and deployed. It is not
      part of this branch: it comes from the garnix cleanup fix (branch
      `garnix-gc-keep`, file `machines/gigabuilder/sfiber-roots.nix`).
- [ ] Nobody uses the local `incus` command on gigabuilder as `kradalby`. The
      deploy takes that user out of `incus-admin`. OpenTofu and remote clients
      use the API and are not affected.
  - Result:
  - Date:
- [x] This runbook holds the exact `zfs create` steps and their order against
      the deploy (step 2).

## Steps

Run in this order.

1. [ ] GC roots under `/nix/var/nix/gcroots/sfiber-releases/<commit>/<host>`
       hold:
   - the sfiber production and rollback releases, pinned by tag,
   - the current closures of beta, preview, monitor and headscale.

   This step only checks them. The guests of open PRs are not rooted: a push
   rebuilds them.

   As root in `bash` on gigabuilder. The `print-dead` run reads the whole store
   and deletes nothing.

   ```sh
   (
     set -euo pipefail
     work=$(mktemp -d)
     trap 'rm -r "$work"' EXIT
     # Each expected commit and host must be in this list.
     find /nix/var/nix/gcroots/sfiber-releases -type l | sort | tee "$work/links"
     while read -r link; do
       target=$(readlink -e "$link")
       nix path-info -r "$target"
     done <"$work/links" | sort -u >"$work/closure"
     test -s "$work/closure"
     nix-store --gc --print-dead | sort -u >"$work/dead"
     comm -12 "$work/closure" "$work/dead" >"$work/both"
     cat "$work/both"
     test ! -s "$work/both"
   ) && echo passed || echo FAILED
   ```

   - Result:
   - Date:

2. [ ] Disk 2. As root in `bash` on gigabuilder, in this order, all of it before
       step 3. The mounts are in the config, so a deploy without the datasets
       fails every build.

   Stop Incus from exporting the pool when it shuts down. The reboot in step 3
   is such a shutdown.

   ```sh
   incus storage set default zfs.export=false
   incus storage get default zfs.export   # false
   ```

   Make the empty build mountpoint immutable. Do it before the dataset exists:
   once that is mounted, `chattr` would change the dataset and not the directory
   below it.

   ```sh
   mkdir -m 0755 /var/lib/nix-build
   nix shell nixpkgs#e2fsprogs -c chattr +i /var/lib/nix-build
   touch /var/lib/nix-build/x   # must fail: Operation not permitted
   ```

   Create the datasets. `canmount=noauto` leaves mounting to systemd, so nothing
   is mounted yet.

   ```sh
   zfs create -o canmount=off -o mountpoint=none vmpool/data
   zfs create -o canmount=noauto -o mountpoint=/var/lib/nix-build \
     -o quota=130G -o sync=disabled vmpool/data/nix-build
   zfs create -o canmount=noauto -o mountpoint=/var/lib/postgresql \
     -o refquota=20G -o refreservation=20G -o quota=40G \
     -o recordsize=16K vmpool/data/postgresql
   zfs create -o canmount=noauto -o mountpoint=/var/lib/gradient \
     -o quota=40G vmpool/data/gradient
   zfs create -o canmount=noauto -o mountpoint=/var/lib/gradient/logs \
     -o refquota=8G -o refreservation=8G -o quota=16G \
     vmpool/data/gradient/logs
   zfs create -o canmount=noauto -o mountpoint=/var/lib/gradient-worker \
     -o quota=25G vmpool/data/gradient-worker
   ```

   `quota` counts snapshots, `refquota` does not. With `refreservation` equal to
   `refquota`, snapshots can use only the other half of the quota. That half
   holds a full copy of the live data, which can be rewritten at any time, and
   everything deleted or rewritten since the oldest snapshot. When it is full,
   ZFS refuses the next snapshot and the service keeps its space.
   `ZfsSnapshotStale` alerts after about a day without a new one.

   The quotas add up to 235 GiB, snapshots included, and `gradient/logs` counts
   against its parent: its quota leaves at least 24 GiB there for staging.
   The VM's thin disk must keep about 100 GiB. If this shows less than 335 GiB
   available for `vmpool` before the first `create`, lower the build quota:

   ```sh
   zfs list -o name,used,avail,quota,refquota,refreservation,canmount,mountpoint -r vmpool
   ```

   **Never run `incus storage delete` on the pool.**

   Then the secrets. Gradient stays off, with a warning at evaluation, until all
   six exist. Add each to `secrets/secrets.nix` with gigabuilder as recipient,
   and `gradient-metrics` with core.oracldn too:

   | Secret                    | Made with                                                            |
   | ------------------------- | -------------------------------------------------------------------- |
   | `gradient-crypt`          | `openssl rand -base64 48`                                            |
   | `gradient-jwt`            | `openssl rand -base64 48`                                            |
   | `gradient-metrics`        | `openssl rand -base64 32`                                            |
   | `gradient-admin-password` | the Argon2id hash that `gradient hash` prints, not the password      |
   | `gradient-cache-sign-key` | `nix key generate-secret`, only the part after `name:`               |
   | `gradient-sfiber-ssh-key` | `ssh-keygen -t ed25519`; required, but unused while the URL is https |

   The App adds `gradient-github-app-pk` and `gradient-github-app-webhook-secret`,
   and its two IDs go into `app` in [`gradient.nix`](gradient.nix). Until then
   there is no connection, no task and no public vhost. Set the App's webhook URL
   by hand to `https://gradient.kradalby.no/api/v1/hooks/github`: Gradient's own
   App setup fills in the tailnet name, which GitHub can not reach.

3. [ ] Record the generation that runs before Gradient. A full exit in phase 2
       goes back to it.

   ```sh
   nixos-rebuild list-generations | head
   readlink -f /run/current-system
   nixos-version --json
   ```

   - Generation number, store path and Git commit:
   - Date:

   The weekly `prune-system-generations` removes old generations. After that,
   the way back is a Git revert and a deploy.

   Then one deploy with `nh os boot` and one reboot. It brings:
   - the two slices,
   - `build-dir` on disk 2,
   - PostgreSQL 19,
   - Gradient server and local worker,
   - the `nix-store` backend,
   - own vhosts and VIP,
   - webhook path and redelivery timer,
   - remote builder entry,
   - metrics, alerts, backup.

   Deploy core.oracldn after it, for the scrape and the alerts.

   No fleet cache has Gradient, so the first build compiles it, about a thousand
   derivations. Build it before the window, on gigabuilder with
   `NIX_REMOTE=daemon`. Without that, root builds bypass nix-daemon and its CPU
   limit. That includes `--build-host root@gigabuilder`.

   The worker has one fixed UUID in `services.gradient.worker.id` and, with
   `mkForce`, in `services.gradient.state.workers.local.worker_id`. **They must
   match.**

   For the gate's test build, make a throwaway Gradient project on one small
   private test repo of the owner's, with a trivial derivation. Install the
   GitHub App on that repo only, until phase 2.

4. [x] `machines/gigabuilder/README.md` has a short "If disk 1 dies" list: agenix
       key, both tsnet identities, reinstall.

## Gate

All items pass before any repo is switched.

1. [ ] Effective cgroup values read from cgroupfs match the config. No global
       OOM in the kernel log. Also read back with `systemctl show`:
   - `OOMPolicy=continue` on nix-daemon and gradient-worker,
   - `Delegate=yes` on nix-daemon. On gradient-worker record the value: the
     config sets none, and it needs none while `build.metrics` is off,
   - `MemoryMin=0` on `incus.service` (the old reservation is gone).
   - Result:
   - Date:
2. [ ] tsnixcache serves on both tailnets. An upload from GitHub Actions lands.
       One garnix build passes on the new generation.
   - Result:
   - Date:
3. [ ] A test build through Gradient (the throwaway project on the test repo,
       step 3):
   - the path has a root under `gcroots/gradient-server`,
   - staging is empty,
   - tsnixcache serves the path,
   - `--print-dead` does not list it.
   - Result:
   - Date:
4. [ ] Remote builds over Tailscale SSH. Read `/proc/<pid>/cgroup` of a builder
       process in each case:
   - as `kradalby` from a dev box: inside `build.slice`,
   - as root from dev.ldn (`--build-host root@gigabuilder`): expected outside,
     because it bypasses nix-daemon,
   - as root on the host with `NIX_REMOTE=daemon`: inside `build.slice`.
   - Result:
   - Date:
5. [ ] Pressure: memory, CPU and disk load from builds at once, raised in
       steps, aborted when a tsnixcache probe fails.
   - Written down **before the test starts**, the limits for the p99 response
     time of tsnixcache, of Gradient and of a database commit, and for the time
     of one upload:
   - Server, database, tsnixcache, nginx and the garnix VM stay healthy.
   - One evaluation killed by memory: the worker and its other jobs continue.
   - One full sfiber evaluation (about 4 GiB at its peak under garnix)
     finishes under `eval.maxMemory`; record its peak and its time.
   - Result:
   - Date:
6. [ ] One boot with the build dataset not mounted: a build fails, tsnixcache
       serves, an upload lands.
   - Result:
   - Date:

   A disk 2 that is present but hangs is another case, and this boot does not
   cover it. Do not provoke it on the host. Read the bounds back instead, none
   may be `infinity`:

   ```sh
   systemctl show -p Id,TimeoutStartUSec,TimeoutStopUSec zfs-import-vmpool.service \
     zfs-mount.service systemd-tmpfiles-setup.service zfs-sync-vmpool.service \
     zfs-sync-rpool.service
   systemctl show -p Id,TimeoutUSec var-lib-nix\\x2dbuild.mount \
     var-lib-postgresql.mount var-lib-gradient.mount var-lib-gradient-logs.mount \
     var-lib-gradient\\x2dworker.mount
   ```

   - Result:
   - Date:

7. [ ] Rollback to the previous generation is rehearsed.
   - Result:
   - Date:
8. [ ] The rendered `/etc/nix/nix.conf` and `nix config show` agree with the
       design:
   - `trusted-users` has `kradalby`, `gradient` and `gradient-worker`,
   - `build-dir` is `/var/lib/nix-build`,
   - `experimental-features`: `common/nix.nix` sets it again through
     `extraOptions` and may drop the `ca-derivations` that Gradient's module
     adds. Record the effective value, and that Gradient evaluates and builds
     with it.
   - Result:
   - Date:
9. [ ] The core count of a build that Gradient starts is known: print
       `NIX_BUILD_CORES` in the test build. Expected is the worker's
       `build.maxCores`, not `nix.settings.cores`. Size `build.maxConcurrent`
       with the value found.
   - Result:
   - Date:
10. [ ] `id kradalby` on gigabuilder does not show `incus-admin`.
    - Result:
    - Date:

## Rollback

Switch to the previous local generation (`nixos-rebuild --rollback switch` or
the boot entry). The Git revert follows.

## Notes

- `IOWeight` is not counted as protection: ZFS writes from its own threads.
  Disk protection is `sync=disabled` on `rpool/nix` plus the build count.
- PostgreSQL and `baseDir` still wait for flushes, now on disk 2. The pressure
  test records database commit latency.
- `CPUAffinity = "4-31"` stays until phase 3 (it keeps builds off the garnix
  VM's CPUs). Then it goes, and builds get all CPUs.
- Root builds bypass nix-daemon and the slice unless `NIX_REMOTE=daemon` is set.
  Gate item 4 checks it. The remote builder entry uses `kradalby` for this
  reason.
- Exec jobs take limits only from a unit drop-in, not from the app's own
  request. The drop-in is part of the module config.
- Numbers come from measurement. Every phase reads the effective values back
  from cgroupfs.
- An exec job opens no connection itself in this phase, not even to loopback
  (`IPAddressDeny=any` in the drop-in). It can still ask nix-daemon for a
  fixed-output derivation, which runs in the daemon's control group on the host
  network, see [gradient.md](gradient.md#deploy-on-green-sfiber). Phase 2 opens
  the few addresses a deploy job needs.
- With disk 2 dead or hanging, stage 2 of the boot waits for the pool import to
  give up or to time out, then goes on. A disk that hangs can also hold stage 1,
  without a limit, and it takes the cache down. See the
  [README](README.md#if-disk-2-dies).
- Raise `build.defaultMaxSilentSecs` (quiet database tests die at 1 h).
- Set `wait_for_workers = true` on every task (single worker that reboots).
- `"!*"` as "match nothing" has no upstream test. One tag push and one branch
  push prove the task patterns.
- Parallel builds are counted in this phase. `max-jobs` per client is assumed,
  not proven. The design sizes for the sum either way.
