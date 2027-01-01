# Gradient phase 3: trim

Goal: remove everything only garnix or Incus needed. Then give builds the freed
CPUs and memory.

Design and rules for every phase: [gradient.md](gradient.md).

## Before starting

- [ ] Two clean weeks on Gradient, with one sfiber release.

The fallback to garnix from phase 2 ends with this phase.

## Steps

Run in this order.

1. [ ] Move the remaining clients:
   - `dev.oracfurt` keeps `max-jobs` (set today in its `garnix-builder.nix`;
     without it `buildOnTarget` in [`lib/box.nix`](../../lib/box.nix) gives 0).
   - `dev.oracfurt` pushes to tsnixcache as `tag:garnix-builder`. It moves to
     `tag:cache-pusher`.
   - kratail2's rosetta VM has no tailnet node. If it comes back, it joins as
     a new node with `tag:cache-pusher`.
2. [ ] tsnixcache's listener leaves the bridge and the `incusbr0` wait unit goes
       (the service `requires` it). Deploy, reboot, verify the cache on both
       tailnets.
   - Result:
   - Date:
3. [ ] OpenTofu, **before Incus leaves the host** (or the whole `incus/` root
       stops planning).

   **Never run `incus storage delete` on the pool, and let no OpenTofu plan
   delete it.** It would destroy the pool with PostgreSQL, Gradient and the
   build datasets.

   First:
   - [ ] kradalby's key decrypts every `garnix-*.age`
         (`nix run nixpkgs#age -- -d -i <key> <file> >/dev/null`).
         `secrets/secrets.nix` encrypts them to that key already, so no re-key is
         needed.
     - Result:
     - Date:
   - [ ] The live pool still has `zfs.export` off, or the removal of Incus
         exports it below the running services:
         `incus storage get default zfs.export` prints `false`.
     - Result:
     - Date:
   - [ ] A fresh PostgreSQL dump exists on disk 1 and in restic
         (`postgresqlBackup-gradient.service`, then the restic job).
     - Result:
     - Date:

   Then:
   - `tofu apply`: destroy the garnix instance.
   - Then drop this host's certificates from state (OpenTofu connects with one
     of them).
   - Review the plan so `ldn` and `core-giga` are untouched.

4. [ ] Remove from the host everything in the [removal list](#removal-list).
       Open CPUs 0-3 and the 20 GiB to builds. Then rerun the pressure test
       (phase 1 gate item 5) before the limits are final; phase 1 tested with
       four CPUs nearly free for core.
   - Result:
   - Date:
5. [ ] Keep on purpose:
   - The garnix GitHub App and its secrets, to redeploy garnix from Git
     history. kradalby's key decrypts them (checked in step 3). The VM's host
     key dies with the VM. Dropping it as a recipient is optional.
   - The sfiber `tag:ci` key.
   - `tag:incus` on core-ldn and core-giga.

   `AGENTS.md` and the rest of the deploy skill describe Gradient (its CI-idle
   check changed in phase 2).

6. [ ] A follow-up sfiber change:
   - `release-tag` requires the live Gradient `notify-deployd` job only,
   - the notifiers lose the garnix path.

7. [ ] Last: the explicit GC roots go, with the unit that makes them. First check
       that `gcroots/gradient-server` holds the production and rollback releases
       and what the other sfiber hosts run.
   - Result:
   - Date:

## Removal list

Find what is left with `git grep -i garnix`, here and in infrastructure.

- [ ] [`incus.nix`](incus.nix)
- [ ] `machines/garnix/` and the `garnix` host in `flake.nix`
- [ ] `garnixlogs`, with its module in `flake.nix`, its auth key, tag and grants
      in infrastructure
- [ ] `common/garnix-build-target.nix` with its three imports:
  - [`builder.nix`](builder.nix),
  - `machines/kratail2/default.nix` (the rosetta VM),
  - `machines/dev.oracfurt/garnix-builder.nix`. The second SSH port there goes
    too. `max-jobs` stays (step 1).
- [ ] `CPUAffinity` of nix-daemon in [`builder.nix`](builder.nix), and
      `AllowedCPUs` of `build.slice` in [`slices.nix`](slices.nix)
- [ ] `MemoryMax` of `build.slice` in [`slices.nix`](slices.nix): from 26G to 46G
- [ ] `cores` and `max-jobs` in [`builder.nix`](builder.nix): not removed, but
      sized for the garnix pool and the CPUs it left. Set them again.
- [ ] `my.lan = "incusbr0"` and its `trustedInterfaces`
- [ ] The advertised `10.68.0.0/16` route and its UniFi static routes
      (`ldn_unifi`, `tjoda_unifi`)
- [ ] `tag:incus` on this host only
- [ ] The OOM shield (service and timer) and the OOM settings of
      `incus.service` in [`builder.nix`](builder.nix)
- [ ] The garnix vhost and its DNS record
- [ ] Monitoring jobs and probes for garnix, `garnixlogs` and this host's
      Incus, with their tests in `checks/`
- [ ] Entries in `rc/claude/commands/kra-triage.md`, `profiles/dev/repos.nix`
      and `.envrc`
- [ ] garnix pins (`garnix-ci`, `garnixlogs`)

## Gate

No separate gate. The result lines in steps 2 and 4 are the checks.

## Rollback

Switch to the previous local generation (`nixos-rebuild --rollback switch` or
the boot entry). The Git revert follows. This covers the host config.

**The destroyed VM does not come back that way.** After step 3, the way back to
garnix is a redeploy from Git history, with the kept App and keys.
