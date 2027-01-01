# Gradient CI on gigabuilder

Design and rollout of Gradient as the CI for private repos.
One store, one copy.

This file fixes the design, the order and the rules.
Each phase has a runbook with its steps and its gate:

- [Phase 0: prepare](gradient-phase0.md)
- [Phase 1: host window](gradient-phase1.md)
- [Phase 2: sfiber on Gradient](gradient-phase2.md)
- [Phase 3: trim](gradient-phase3.md)
- [Phase 4: rename to `builder.giga`](gradient-phase4.md)

Delete each runbook when its phase passes. First move what is still referenced
into this file. After phase 4 only this file stays, cut down to a description of
the service.

## Context

- Public repos build on GitHub Actions (kranix `flake.yml`) and upload to
  tsnixcache. garnix builds private repos only.
- tsnixcache stays the one cache for every host. It serves gigabuilder's `/nix`
  store.
- garnix (unmaintained fork) shows four faults on sfiber:
  1. The timeout counts queue time.
  2. Evaluations are killed for memory: one sfiber evaluation peaks near
     4 GiB, several run at once in the 16 GiB VM, and earlyoom kills one.
  3. Release builds vanish from the cache.
  4. `main` waits behind PR builds.
- Gradient's source avoids the first and the third (the third with config).
  It bounds the second: one evaluation at a time, and its subprocesses leave
  the pool, largest first, above `eval.maxMemory`. It does not give `main`
  priority.

Outcome:

- Gradient is the CI for private repos and deploys sfiber through deployd.
- It runs on the host beside tsnixcache and stores into the same `/nix` store.
- The box is also a remote Nix builder over Tailscale SSH.
- garnix, its VM and Incus are gone.
- The machine is named `builder.giga`.

## Decisions

- Gradient server and one worker run straight on the host, with storage backend
  `nix-store`. Each build result exists once, in the store tsnixcache serves.
  No VM, no Garage, no second cache for hosts, nothing on core-giga.
- No pilot beside garnix. Cut over directly. The main gate is an sfiber deploy
  through deployd, end to end.
- garnix can come back. Its GitHub App and keys are kept, and its config is in
  Git history. Its build history is not kept.
- gigabuilder stays NixOS. No IncusOS, no reinstall.
- Gradient and tsnixcache keep running whatever builds do. They get very high
  priority, and builds get hard limits.
- Both SSDs are used. Disk 1 keeps the OS and the store. Disk 2 gets the build
  work directory, Gradient's database and its staging folder.
- The box is a remote Nix builder over Tailscale SSH, to take load off other
  builders.
- Trim the host: remove Incus and everything only the garnix VM needed.
- Rename the machine to `builder.giga`.
- Gradient comes from its own flake, as a tack pin on frozen `main` at
  `153112579f2602024f59d4eb513d89e5912929cf`. No release before 2.2 has the
  `nix-store` backend. From 2.2 on the pin follows release tags.
- PostgreSQL 19 (in nixpkgs).
- Deploy on green for sfiber: Gradient exec apps replace garnix actions.
- Public surface: only `POST /api/v1/hooks/github`.

Out of scope:

- ARM and Mac lanes (GitHub Actions has them).
- Any host's cache settings.
- [`mail.nix`](mail.nix) (peer mail-stalwart owns the relay).

## Design

### One store

```
GitHub webhook -> nginx (public, one path) -> gradient-server -> PostgreSQL 19
                                                   | /proto on 127.0.0.1
                                             gradient-worker -> nix-daemon
                                                                    |
GitHub Actions uploads ----------> tsnixcache <---- /nix/store (rpool/nix)
all hosts substitute  <----------- tsnixcache
```

- `services.gradient.storage.backend = "nix-store"`. The server adds a GC root
  per stored path under `/nix/var/nix/gcroots/gradient-server`. It keeps
  signatures in its own database, so it does not touch what tsnixcache signs.
- Worker: the module's `localWorker` (same host, `ws://127.0.0.1/proto`).
- Each new output is still packed, sent over loopback, checked and staged once
  under `baseDir`. Then it is only rooted (the path is already valid). Staging
  is temporary and lives on disk 2.
- More workers on other machines are possible later. They upload each result to
  this server, which imports it into this store. That is a real copy over the
  network, still one copy at rest.
- No host uses Gradient's own cache endpoint: cache `private`.
- Web: `reverseProxy.nginx.enable = false`. The bundled vhost is on by default
  and would publish UI, API and cache on `wan0`.
- Two own vhosts, neither through `services.vhost` (it always proxies `/`):
  - A loopback-only one with the static frontend, `/api/` and the metrics path,
    behind a Tailscale VIP.
  - A public one with the single exact location `= /api/v1/hooks/github`, POST
    only.
- `never_copy_to_cache = true` on upstreams (no credentials on them). Upstream
  paths are not uploaded into Gradient's cache. The store still holds them as
  references of rooted paths, see [Who frees disk space](#who-frees-disk-space).

### Lost webhooks

GitHub does not retry a failed delivery. A push sent while Gradient is down, in
a reboot for example, is not evaluated, and nothing alerts. The sign is a commit
without a Gradient check. **A lost `main` push means no deploy until someone
redelivers it.**

Recover by hand, in one of two ways:

- In the GitHub App settings, under Advanced, Recent deliveries, press Redeliver
  on the failed delivery. GitHub offers this for a few days only.
- Push a new commit.

**Deviation from the approved plan:** nothing redelivers automatically, and no
task polls. Webhooks are the only trigger.

### Two disks

| Disk           | Pool           | Holds                                                                          | Synced writes                               |
| -------------- | -------------- | ------------------------------------------------------------------------------ | ------------------------------------------- |
| 1 (100 % worn) | `rpool`        | OS, `/nix` store (tsnixcache serves it)                                        | off on `rpool/nix`, as today                |
| 2 (60 % worn)  | today `vmpool` | Nix `build-dir` (sources, object files, test databases), PostgreSQL, `baseDir` | off on the build dataset; on for PostgreSQL |

- Builds read and write scratch on disk 2 and write results to disk 1. So the
  two stop fighting for one disk, and the throwaway writes leave the worn disk.
- Datasets on disk 2 are made by hand (no disko here). The
  [phase 1 runbook](gradient-phase1.md) must hold the exact `zfs create` steps
  and their order against the deploy, before it runs. Nix checks owner and mode
  of `build-dir` and its parents.
- nix-daemon never depends on a disk 2 mount, because tsnixcache needs the
  daemon.
  - The build mount is `nofail`.
  - The empty mountpoint under it is immutable (`chattr +i`, set before the
    dataset is mounted; mode bits do not stop root).
  - So with disk 2 gone, each build fails while the daemon and the cache run.
- After stage 1, boot does not wait without limit for disk 2. A disk that hangs,
  and is not gone, would hold the pool import, and SSH and Tailscale start after
  it. So each unit in that chain has a timeout ([`builder.nix`](builder.nix)).
- Stage 1 has no such limit. `zfs-import-rpool` in the initrd scans every disk
  and has no start timeout, so a disk 2 that hangs can hold the boot there. The
  NixOS option `boot.zfs.pools.rpool.devNodes` can limit the scan to disk 1. It
  is not set.
- PostgreSQL and Gradient do depend on their mounts.
- A quota on `baseDir` and on the build dataset. PostgreSQL and the logs have
  `refquota` and `refreservation` for their live data, and a larger `quota` that
  bounds their snapshots. So snapshots can not stop the database.
- If disk 2 dies, builds and Gradient stop. Its database is lost (disposable:
  state is declarative, results are in the store). The cache keeps serving.
- If disk 2 hangs, the cache is down too. Incus starts its storage before its
  networks and blocks there, the bridge gets no address, and tsnixcache requires
  that address. This lasts until the disk is removed and the host rebooted.
  [Phase 3](gradient-phase3.md), step 2, drops the dependency on the bridge.
- The pool keeps its name `vmpool`. A rename needs every service on it stopped,
  and nobody asked for it.
- Incus owns that pool until phase 3. A full Incus shutdown (every reboot, and
  its removal) exports the pool. So `zfs.export = false` is set on the pool
  before the datasets are made.
- **Never run `incus storage delete` on that pool.** It would destroy the pool
  with our datasets.
- An empty Gradient database deletes roots older than 24 h as orphans. After a
  database loss, restore the dump first or keep the explicit roots of phase 1.

### Remote builder

Decided: every dev box may offload builds to this box.

- The box keeps `tag:builder` and Tailscale SSH. The policy already lets
  `tag:dev` log in as `kradalby` (rule R4) and `tag:deployer` as `root` (R3).
- `kradalby` becomes a Nix trusted user on this host. Without that the box
  refuses unsigned build inputs.
- The entry in [`common/rnb-builders.nix`](../../common/rnb-builders.nix) uses
  `sshUser = "kradalby"` (Tailscale SSH, no key file).
- **Accepted cost:** a Nix trusted user is close to root. Every dev box, and
  each agent on it, is then effectively root on this host.
  - This host holds the cache signing key, the Gradient App key and the live
    `tag:ci` proxy.
  - A trusted user can put any path into the store tsnixcache serves to all
    hosts.
  - The push policy withholds that right from `tag:dev` today.
- The setting lives in this host's module only, never in `common/`.
- `kradalby` leaves the `incus-admin` group in phase 1
  (that group is root through Incus). First check that nobody uses the local
  `incus` command as that user.
- Builds as `kradalby` go through nix-daemon, so they sit in `build.slice`
  under the same limits.
- Builds as root bypass nix-daemon, because root opens the store directly. They
  run outside the slice and its limits, unless `NIX_REMOTE=daemon` is set for
  them. The phase 1 gate checks both cases.
- So the registry entry uses `kradalby` and there is no root entry (dev.ldn may
  log in as `kradalby` too).
- `--build-host root@...` in the deploy skill stays. What it builds has no
  limits. A normal deploy substitutes what GitHub Actions built.

### Who frees disk space

tsnixcache stays the only collector ([`cache.nix`](cache.nix)). It runs plain
`nix-collect-garbage`, which respects Gradient's roots. So Gradient's rooted
paths are invisible to tsnixcache's pressure rules, and fleet paths would be
evicted first. Therefore Gradient's share is bounded:

- The real budget is the closure size of `gcroots/gradient-server`: rooted
  paths plus everything they reference, upstream paths and intermediates
  included. Gradient's own limits count only its own NARs.
- A timer exports the closure size as a metric, with an alert on it. Pool usage
  gets no alert of its own: tsnixcache lets the store float at its first
  pressure rule, so one below that rule would always fire.
- `keep_evaluations` per task is the main control. Short `gc.narTtlHours`.
- `cache.maxStorageGb` and per-cache `max_storage_gb` are a second line, set
  from measured numbers. At the limit, new evaluations park and running builds
  fail at upload (`CacheFull`). Nothing is evicted.
- Alert on "NARs Blocked". GitHub Actions and Gradient write the same store. A
  path rebuilt with different bytes stops its import until someone acts.
- Fleet reads through tsnixcache do not refresh Gradient's TTL. What must stay
  is kept by a task, not by use.

### Tasks per repo

| Task      | Trigger                                           | Concurrency | Exec app                                                                                                       | Kept                                                                         |
| --------- | ------------------------------------------------- | ----------- | -------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------- |
| `main`    | push, `branches = [ "main" ]`, `tags = [ "!*" ]`  | `all`       | `notify-deployd`                                                                                               | generous                                                                     |
| `branch`  | push, `branches = [ "!main" ]`, `tags = [ "!*" ]` | `auto`      | `notify-deployd-preview`, and `notify-deployd` for the all-green poke of PR heads (garnix `on: success` today) | sized from open PRs times pushes; deployd can pick up an older PR head later |
| `release` | tags, `branches = [ "!*" ]`                       | `all`       | none                                                                                                           | generous                                                                     |

- An empty pattern list matches everything, so every list is explicit.
- Every exec app that a task's wildcard selects gets a job. So `main` excludes
  `notify-deployd-preview`, and `release` excludes both notifiers: an exec app
  in a task without `exec_enabled` fails the whole evaluation.
- garnix patterns do not carry over. `nixosConfigurations.*` selects nothing;
  write `nixosConfigurations.*.config.system.build.toplevel`.
- `wait_for_workers = true` and `report_status = true` on every task.
- `main` is never `auto`. `auto` aborts the older evaluation of a branch.
  - An aborted commit has no green evidence, so `release-tag` then refuses it.
  - A newer push could abort a running deploy.
  - garnix exempts the default branch today for the same reason.
- `all` does not prevent every abort. Under every policy, a trigger for a new
  commit aborts the newest evaluation of the branch while that is `Waiting` for
  a worker or for the cache, for example while the worker restarts.
  - `release-tag` refuses that commit too. A person retries its evaluation, or
    the release uses the next green commit.
- No pull-request trigger on deploy repos. Pushes cover same-repo PRs, and fork
  PRs are not built.
- Repos without deploys may use a pull-request trigger, with `require_approval`
  on.
- Each task has its own `keep_evaluations`. A path stays while any kept
  evaluation references it.
- The count is of finished evaluations, not successes (`eval.maxKeep` raised if
  needed).
- `release-tag` needs the job evidence of a commit, and Gradient deletes that
  with the evaluation. So once a commit is older than the evaluations that
  `main` keeps (`keep` of `main` in [`gradient.nix`](gradient.nix)),
  `release-tag` refuses it, also as a rollback target. Until phase 3 complete
  garnix evidence for that commit still counts.
- Before Gradient starts, what sfiber's hosts run or may roll back to gets
  explicit GC roots (list in [phase 1](gradient-phase1.md)). Gradient's disk
  use can trip tsnixcache's own pressure rule, and outputs garnix builds have no
  other root (see `nix.gc` in [`cache.nix`](cache.nix)).
- **Deviation from the approved plan:** the guests of open PRs are not rooted. A
  push rebuilds them.
- Those roots are refreshed at each sfiber release until phase 3 ends, also when
  the `main` and `release` tasks hold the same paths. A full exit removes
  Gradient's roots, and then only these are left.

### Builds must not take the box down

Control groups (kernel limits per service) replace the VM wall. A memory
reservation works only if every ancestor group has one too. So the groups are
two top-level slices, not settings on single services.

`core.slice`:

- Members: gradient-server, postgresql, tsnixcache, nginx.
- `MemoryMin` on the slice and on each member.
- Top `CPUWeight`.
- `OOMScoreAdjust` strongly negative.
- tailscaled stays in its own unit and gets the negative `OOMScoreAdjust` only.

`build.slice`:

- Members: nix-daemon (all builds), gradient-worker (evaluation, packing),
  `gradient-host-agent@` (exec jobs, own units).
- Hard `MemoryMax` on the slice = RAM minus the ARC maximum (8 GiB) minus the
  larger of 8 GiB and 1.5 times the measured peak of everything outside the
  slice.
- All CPUs, with `CPUWeight=idle`.
- Positive `OOMScoreAdjust`.
- Until phase 3, also minus 20 GiB and without CPUs 0-3, for the garnix VM
  (running in phase 1, startable as fallback in phase 2).

Rules:

- Builds get everything the others do not need. No CPU is set aside.
- Builds may use all 32 threads. `CPUWeight=idle` makes any other task take a
  CPU from a build at once.
- If the pressure test shows slow responses with CPU as the cause, reserve one
  physical core, no more.
- Memory has a floor because the two errors do not cost the same. Too much
  reserve costs one build. Too little takes the host down.
- That gives builds about 46 GiB after phase 3 and about 26 GiB before it.
- Worker limits (`build.maxConcurrent` times `build.maxCores`) are sized to
  fill the machine. Then tune them with a remote build and an upload running.
  Raise until response time moves or the slice's peak memory passes about 85 %
  of `MemoryMax`, whichever comes first. Then step back once.
- The pressure test records p99 response time of tsnixcache, Gradient and a
  database commit, and the time of one upload, against limits written down
  before.
- nix-daemon is a shared dependency, not only "builds". tsnixcache reads the
  Nix database through it. Uploads from GitHub Actions and Gradient's imports go
  through it. It runs the only collector.
- So the limit must kill a build, not throttle the daemon: no `MemoryHigh`
  (it slows every member, the daemon too), and `OOMPolicy=continue` with
  `Delegate=yes` confirmed on the host.
- `OOMPolicy=continue` on gradient-worker too. Its evaluation subprocesses die
  first by design. Without this, systemd stops the whole worker and every
  running job with it.
- Phase 1 reads both settings back for both units.
- The real work is done by the hard limit on `build.slice` and the OOM scores.
  `MemoryMin` protects reclaimable memory (file cache) only. The host has no
  swap.
- Worker limits are explicit: `build.maxConcurrent`, `build.maxCores`,
  `eval.maxConcurrent = 1`, `eval.forkWorkers`, `eval.maxMemory`,
  `nar.maxConcurrentUploads`. Defaults (32 builds, all cores) are wrong here.
- The worker sends its core count (`build.maxCores`) with each build. By its
  source that overrides the host's `nix.settings.cores`. Phase 1 checks it.
- If `build.metrics` is enabled, `build.cgroup` follows the new slice.

The garnix VM until phase 3 (stopped from phase 2, fallback only):

- `incus.service` stays where it is. Incus puts qemu in no scope of its own,
  and a moved unit would not move a running VM.
- The `build.slice` limit and the VM's OOM score protect it. The shield script
  stays, or `limits.memory.oom_priority` is set in infrastructure.
- Today's `MemoryMin = "20G"` on `incus.service` has the ancestor defect. It is
  removed, not repaired.

### `main` priority

Gradient does not solve it.

- `auto` on the `branch` task aborts superseded evaluations. That removes most
  stale PR load.
- If `main` still waits too long in daily use, add a second project for `main`
  with its own worker.
- Phase 0 sets the number that triggers it.

### Trust

- `gradient` and `gradient-worker` become Nix trusted users on a host whose
  store the fleet trusts.
- Same exposure as today: garnix builds private-repo PRs into this store
  through `nix-ssh`.
- Tasks use push and same-repo PR triggers only. `require_approval` stays on,
  and **nobody approves a fork PR**.
- Upstream advises a dedicated host. Accepted.
- `kradalby` is trusted too, for remote builds from dev boxes (see
  [Remote builder](#remote-builder)).

### Deploy on green (sfiber)

This is its own workstream in `~/git/sfiber`, with its own review. Same
authority as today: deployd, not CI, decides what a host may run.

- Exec apps run on the local worker with `exec.runWithoutVm`. Both set
  `meta.gradient.network = true`.
- `notify-deployd` depends on the full build patterns of the repo.
  It excludes the preview app, and names no pattern without a match (such a
  pattern fails the job).
- Its guards before the poke:
  - zero evaluation errors,
  - every attribute of its own list complete. The list is written into the
    script by Nix: a retried evaluation forgets attributes that failed to
    evaluate, so Gradient cannot supply it. The list comes from the same commit,
    so a check that the commit removes is not noticed. garnix does not notice it
    either,
  - full closure present on tsnixcache (the cache deployd uses).
- The poke runs under `gradient-phase poke --abort finish`, called once.
- The job fails when sfiber's `main` host did not take the poke.
- **A green GitHub check on `notify-deployd` proves nothing.** The program
  build and the exec job share one check run, and it is green before the job
  starts. `release-tag` asks the Gradient API for a `completed` job instead.
- A job that finishes after an abort request ends `aborted` although the pokes
  went out. A person runs the job again; `release-tag` refuses until then.
- From phase 3 `release-tag` requires the finished **live** `notify-deployd`
  job for the exact commit.
  Until then either system's complete evidence counts (see
  [phase 0](gradient-phase0.md)). Ancestry and signed-tag checks stay.
- Notifiers work under both CI systems until phase 3, so the fallback to garnix
  needs no sfiber change.
- **Agents get no retry or manual-run right on deploy repos in Gradient.**
  Today `garnixlogs` retry is open to them, and `docs/DEPLOY.md` tells people
  to use it for a lost poke. The sfiber docs name who recovers a lost poke
  instead.

Host execution is weaker than the garnix VM. Without a VM, exec jobs use the
host network and the network rules of `exec.allow` do not apply. Its caps for
`retries`, `timeout` and `maxSilent` do. Branch code would reach
loopback (PostgreSQL, postfix, Gradient, tsnixcache) and the host's own tailnet
identities. Therefore:

- An nftables owner match for the `gradient-exec` user denies all egress except
  the `tag:ci` SOCKS port, the Gradient API and tsnixcache.
- A second rule covers the `tag:ci` SOCKS port itself: it accepts the user
  `gradient-exec` and rejects every other user, build users included.
- **The owner match has a hole.** A job can ask nix-daemon for a fixed-output
  derivation (`NIX_REMOTE=daemon`). That runs as `nixbld*` in the daemon's
  control group, on the host network. Neither this match nor the
  `IPAddressDeny` of phase 1 covers it. It reaches loopback, the SOCKS ports of
  the host's own two tailscaled nodes (no password) and the tailnet as this host.
  It does not reach the `tag:ci` proxy, because of the port rule.
  What limits it today:
  - A job gains nothing over a build. Each branch can put such a derivation into
    its own packages, as on garnix.
  - Only people who can push to the repo get builds. Fork PRs are not built.
  - The build sandbox has its own file system, without the socket files and secrets
    of the host.
- The `tag:ci` proxy is its own tailscaled instance on `127.0.0.1:1058`. It
  exists from phase 2, step 3, and the port rule is there before it. The host's
  main node uses 1055 and its sfiber node 1056.
- `headscale-sfiber-ci-preauthkey.age` gains gigabuilder as recipient before
  phase 2 and stays after phase 3.
- The [phase 2 runbook](gradient-phase2.md) tests that an exec job is refused,
  and that a fixed-output build does not reach port 1058.
- A host exec worker runs one job at a time, so the closure-check retry in
  `notify-deployd` is bounded.

## Services conventions

- Reach: Tailscale VIP for UI and API. Only the webhook path is public.
- Observe: authenticated scrape of Gradient's metrics. Alerts with promtool
  tests for:
  - server and database down,
  - cache at 80 % of its limit,
  - evaluation stuck,
  - worker missing,
  - failed deploy job,
  - backup age.
- Backup: PostgreSQL and `baseDir` on their own datasets on disk 2. Sanoid
  snapshots of PostgreSQL and the build logs, not of the rest of `baseDir`: a
  snapshot would keep every staged upload on disk. Fresh dump, then restic.
  - `services.md` asks for `rpool/data/<svc>`. The other pool is a stated
    deviation.
  - Store paths are rebuildable and not backed up.
  - The `baseDir` dataset is also where staging writes are tuned.
  - A quota on `baseDir` and reserved space for PostgreSQL. Growth there must
    neither starve `/nix` nor stop the database on a full disk (garnix's one
    documented outage).

## Rules for every phase

- Each phase gets its own `/kreview-multi` of its runbook before it runs.
- Rollback is the previous local generation (`nixos-rebuild --rollback switch`
  or the boot entry), rehearsed once in phase 1. The Git revert follows. A
  revert-and-deploy alone is circular: a deploy needs green CI, CI uploads to
  tsnixcache on this box, and the box builds on itself.
- Slice membership changes only when a unit restarts. So slice changes ship
  with `nh os boot` and one approved reboot in a CI-idle window.
- While the box is down:
  - Hosts fall back after 5 s.
  - Hosts with `max-jobs = 0` cannot build, so fleet and sfiber deploys and
    uncached rollbacks stop.
  - GitHub Actions uploads fail.
  - Mail queues.
  - Running systems are not affected.
- Every reboot has a time limit and the CI-idle check of the deploy skill.
- Every change passes `nix flake check`, `nix fmt` and
  `prek run --all-files`.
- Infrastructure changes also pass `tofu fmt`, `validate` and a reviewed
  `plan`, in their own worktree.
- Every gate item is a test with a recorded result in the runbook.
- Re-pin of Gradient: dump first. Never run an older server on a migrated
  database. What to rerun depends on the phase:
  - Before phase 3: the phase 1 gate and phase 2 steps 2 and 4.
  - From phase 3 on, the parts that name garnix do not apply. Rerun the
    phase 1 gate without the garnix build and the garnix VM, with the pressure
    test on all CPUs as in phase 3 step 4, and phase 2 step 4 (the deploy path
    through deployd).

## Phases

| Phase                   | Content                                            | Passes when                                   |
| ----------------------- | -------------------------------------------------- | --------------------------------------------- |
| [0](gradient-phase0.md) | Prepare, while garnix is still the CI              | Its gate                                      |
| [1](gradient-phase1.md) | Host window: Gradient runs beside garnix's VM      | Its gate, before any repo is switched         |
| [2](gradient-phase2.md) | sfiber on Gradient: **the main gate**              | An sfiber deploy works through deployd        |
| [3](gradient-phase3.md) | Trim garnix and Incus from the host                | Its checks, then a rerun of the pressure test |
| [4](gradient-phase4.md) | Rename to `builder.giga`, last (fewest references) | Its gate                                      |

## Risks

- The `nix-store` backend is weeks old, unreleased, and upstream tests it only
  with a separate worker machine. Phase 1 step 1 and gate item 3
  (`--print-dead`) exist for this.
- One developer upstream. Hang #1349 is open. Mitigation: frozen pin,
  stuck-evaluation alert, the stopped garnix VM kept until phase 3, the App and
  keys kept after it.
- No pilot: the `nix-store` risks show up on the live box. Accepted.
  - What limits the damage: the fallback, the roots made in phase 1, and the
    alerts deployed in phase 1.
  - **Not tested before cutover:** the collector running during a build, a
    force-deleted path, a full cache, a restore.
- Disk 1 is at 100 % of its rated wear and holds the OS and the fleet cache.
  - The scratch and database writes move to disk 2.
  - Wear is tracked from phase 0 with a stop threshold.
  - Phase 1 creates the host README with a short "If disk 1 dies" list: agenix key, both tsnet
    identities, reinstall.
- Evaluation uses Gradient's Nix fork (linked into the worker). Builds use the
  host's nix-daemon. [`common/nix.nix`](../../common/nix.nix) sets
  `experimental-features` through `extraOptions` and may override what
  Gradient's module adds. Phase 1 checks the rendered `nix.conf`.
