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
     without it [`lib/box.nix`](../../lib/box.nix), line 50, gives 0).
   - `dev.oracfurt` and kratail2's rosetta VM push to tsnixcache as
     `tag:garnix-builder`. Both move to `tag:cache-pusher`.
2. [ ] tsnixcache's listener leaves the bridge and the `incusbr0` wait unit goes
       (the service `requires` it). Deploy, reboot, verify the cache on both
       tailnets.
   - Result:
   - Date:
3. [ ] OpenTofu, **before Incus leaves the host** (or the whole `incus/` root
       stops planning). **First re-key the garnix App secrets (step 5):**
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
     history. They are encrypted to the VM's host key, which dies with the VM,
     so **re-key them to kradalby's key first** (before step 3 destroys the
     VM).
   - The sfiber `tag:ci` key.
   - `tag:incus` on core-ldn and core-giga.

   `AGENTS.md` and the deploy skill describe Gradient.

6. [ ] A follow-up sfiber change:
   - `release-tag` requires the live Gradient `notify-deployd` job only,
   - the notifiers lose the garnix path.

## Removal list

- [ ] [`incus.nix`](incus.nix)
- [ ] `machines/garnix/`
- [ ] `garnixlogs`
- [ ] `common/garnix-build-target.nix` with its import in
      `machines/kratail2/default.nix`
- [ ] `my.lan = "incusbr0"` and its `trustedInterfaces`
- [ ] The advertised `10.68.0.0/16` route and its UniFi static routes
      (`ldn_unifi`, `tjoda_unifi`)
- [ ] `tag:incus` on this host only
- [ ] The OOM shield
- [ ] The garnix vhost and its DNS record
- [ ] Monitoring jobs and probes for garnix, `garnixlogs` and this host's
      Incus, with their tests in `checks/`
- [ ] Entries in `rc/claude/commands/kra-triage.md` and
      `profiles/dev/repos.nix`
- [ ] garnix pins

## Gate

No separate gate. The result lines in steps 2 and 4 are the checks.

## Rollback

Switch to the previous local generation (`nixos-rebuild --rollback switch` or
the boot entry). The Git revert follows. This covers the host config.

**The destroyed VM does not come back that way.** After step 3, the way back to
garnix is a redeploy from Git history, with the kept App and keys.
