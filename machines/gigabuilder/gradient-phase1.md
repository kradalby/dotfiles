# Gradient phase 1: host window

Goal: Gradient runs on the host, with its limits, beside the running garnix VM.
garnix stays the CI.

Design and rules for every phase: [gradient.md](gradient.md).

## Before starting

- One announced, CI-idle window.
- The garnix VM keeps running (idle during the pressure test).
- [ ] This runbook holds the exact `zfs create` steps and their order against
      the deploy.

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

2. [ ] Disk 2:
   - Set `zfs.export = false` on the pool (and in the Incus preseed).
   - Then create the datasets on disk 2, with quotas that leave about 100 GiB
     free for the VM's thin disk until phase 3.
   - Set `chattr +i` on the empty build mountpoint before the dataset is
     mounted.
   - **Never run `incus storage delete` on the pool.**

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

   The worker has one fixed UUID in `services.gradient.worker.id` and, with
   `mkForce`, in `services.gradient.state.workers.local.worker_id`. **They must
   match.**

   For the gate's test build, make a throwaway Gradient project on one small
   private test repo of the owner's, with a trivial derivation. Install the
   GitHub App on that repo only, until phase 2.

4. [ ] Create `machines/gigabuilder/README.md` with a short "disk 1 died" list:
       agenix key, both tsnet identities, reinstall.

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
- Raise `build.defaultMaxSilentSecs` (quiet database tests die at 1 h).
- Set `wait_for_workers = true` on every task (single worker that reboots).
- `"!*"` as "match nothing" has no upstream test. One tag push and one branch
  push prove the task patterns.
- Parallel builds are counted in this phase. `max-jobs` per client is assumed,
  not proven. The design sizes for the sum either way.
