# Gradient phase 1: host window

Goal: Gradient runs on the host, with its limits, beside the running garnix VM.
garnix stays the CI.

Design and rules for every phase: [gradient.md](gradient.md).

## Before starting

- One announced, CI-idle window.
- The garnix VM keeps running (idle during the pressure test).
- [x] This runbook holds the exact `zfs create` steps and their order against
      the deploy (step 2).

## Steps

Run in this order.

1. [ ] GC roots under `/nix/var/nix/gcroots/sfiber-releases/<commit>/<host>`
       hold:
   - the sfiber production and rollback releases, pinned by tag,
   - the current closures of beta, preview, monitor and headscale.

   The unit that makes them comes from the garnix cleanup fix (branch
   `garnix-gc-keep`); this step only checks them. The guests of open PRs are
   not rooted: a push rebuilds them.

   Check that `nix-store --gc --print-dead` lists none of them.

2. [ ] Disk 2. As root in `bash` on gigabuilder, in this order, all of it before
       step 3. The mounts are in the config, so a deploy without the datasets
       fails every build.

   Stop Incus from exporting the pool when it shuts down. The reboot in step 3
   is such a shutdown.

   ```sh
   incus storage set default zfs.export=false
   incus storage get default zfs.export   # false
   ```

   Create the datasets. `canmount=noauto` leaves mounting to systemd, so nothing
   is mounted yet.

   ```sh
   zfs create -o canmount=off -o mountpoint=none vmpool/data
   zfs create -o canmount=noauto -o mountpoint=/var/lib/nix-build \
     -o quota=140G -o sync=disabled vmpool/data/nix-build
   zfs create -o canmount=noauto -o mountpoint=/var/lib/postgresql \
     -o quota=30G -o reservation=20G -o recordsize=16K vmpool/data/postgresql
   zfs create -o canmount=noauto -o mountpoint=/var/lib/gradient \
     -o quota=40G vmpool/data/gradient
   zfs create -o canmount=noauto -o mountpoint=/var/lib/gradient/logs \
     vmpool/data/gradient/logs
   zfs create -o canmount=noauto -o mountpoint=/var/lib/gradient-worker \
     -o quota=25G vmpool/data/gradient-worker
   ```

   The quotas add up to 235 GiB, and `gradient/logs` counts against its parent.
   The VM's thin disk must keep about 100 GiB. If this shows less than 335 GiB
   available for `vmpool` before the first `create`, lower the build quota:

   ```sh
   zfs list -o name,used,avail,quota,reservation,canmount,mountpoint -r vmpool
   ```

   Make the empty build mountpoint immutable. Do it now: once the dataset is
   mounted, `chattr` would change the dataset and not the directory below it.

   ```sh
   mkdir -m 0755 /var/lib/nix-build
   nix shell nixpkgs#e2fsprogs -c chattr +i /var/lib/nix-build
   touch /var/lib/nix-build/x   # must fail: Operation not permitted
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

3. [ ] One deploy with `nh os boot`, then one reboot. It brings:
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
   `NIX_REMOTE=daemon`. Without that, root builds directly and misses the
   daemon's CPU limit, and so does `--build-host root@gigabuilder`.

   The worker has one fixed UUID in `services.gradient.worker.id` and, with
   `mkForce`, in `services.gradient.state.workers.local.worker_id`. **They must
   match.**

   For the gate's test build, make a throwaway Gradient project on one small
   private test repo of the owner's, with a trivial derivation. Install the
   GitHub App on that repo only, until phase 2.

4. [x] `machines/gigabuilder/README.md` has a short "disk 1 died" list: agenix
       key, both tsnet identities, reinstall.

## Gate

All items pass before any repo is switched.

1. [ ] Effective cgroup values read from cgroupfs match the config. No global
       OOM in the kernel log.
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
4. [ ] A remote build over Tailscale SSH from a dev box as `kradalby`, and one
       from dev.ldn as root, both run inside `build.slice`.
   - Result:
   - Date:
5. [ ] Pressure: memory, CPU and disk load from builds at once, raised in
       steps, aborted when a tsnixcache probe fails.
   - Server, database, tsnixcache, nginx and the garnix VM stay healthy.
   - One evaluation killed by memory: the worker and its other jobs continue.
   - Result:
   - Date:
6. [ ] One boot with the build dataset not mounted: a build fails, tsnixcache
       serves, an upload lands.
   - Result:
   - Date:
7. [ ] Rollback to the previous generation is rehearsed.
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
- Builds run as root over SSH (`--build-host root@...` in the deploy skill) may
  bypass the daemon and the slice. Check it in this phase.
- Exec jobs take limits only from a unit drop-in, not from the app's own
  request. The drop-in is part of the module config.
- Numbers come from measurement. Every phase reads the effective values back
  from cgroupfs.
- Exec jobs have no network at all in this phase (`IPAddressDeny=any` in the
  drop-in). Phase 2 opens the few addresses a deploy job needs.
- With disk 2 dead, boot waits for the pool import to give up, then goes on.
- Raise `build.defaultMaxSilentSecs` (quiet database tests die at 1 h).
- Set `wait_for_workers = true` on every task (single worker that reboots).
- `"!*"` as "match nothing" has no upstream test. One tag push and one branch
  push prove the task patterns.
- Parallel builds are counted in this phase. `max-jobs` per client is assumed,
  not proven. The design sizes for the sum either way.
