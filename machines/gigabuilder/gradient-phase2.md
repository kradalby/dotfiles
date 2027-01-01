# Gradient phase 2: sfiber on Gradient

Goal: Gradient builds and deploys sfiber through deployd, end to end. This is
**the main gate**.

Design and rules for every phase: [gradient.md](gradient.md).

## Before starting

- [ ] `headscale-sfiber-ci-preauthkey.age` has gigabuilder as a recipient.
- [ ] That file holds the `tag:ci` key that phase 0 found valid. Decrypt it and
      compare it with `headscale auth keys list` on the sfiber headscale.
  - Result:
  - Date:
- [ ] It is known whether a new node with this key waits for approval (the key is
      not preapproved), and who approves it. That person is there in step 3.
  - Result:
  - Date:
- Deadline: **no live poke for `main` within 6 hours of stopping garnix means
  fallback.** The arithmetic is in
  [phase 0](gradient-phase0.md#fallback-deadline-for-phase-2).
- Open PRs branched before the sfiber change get no preview until rebased.

## Steps

Run in this order, so the safety tests come before the live identity.

1. [ ] Switch sfiber:
   - Stop the garnix VM through OpenTofu (`running = false`). A manual stop
     does not survive a reboot.
   - Turn the OOM shield off in the configuration, **service and timer**
     (`incus-guest-oom-shield`). The service also starts at boot through
     `multi-user.target`, and it fails and alerts when no VM runs.
   - The VM stays on disk 2 as the fallback.
   - Replace the `IPAddressDeny` of the exec drop-in with the nftables owner
     match for `gradient-exec`. The match does not cover builds that a job
     starts, see [Notes on exec jobs](#notes-on-exec-jobs).
   - Beside it, add the rule for port 1058 on loopback: accept the user
     `gradient-exec`, reject every other user, build users included. The `tag:ci`
     proxy does not exist yet. The rule must be there before it.
   - Update the CI-idle check in the deploy skill. It asks the database on the
     garnix VM, which is off from here. Ask Gradient's database on gigabuilder
     instead. The query for open evaluations is in the metrics script in
     [`gradient.nix`](gradient.nix).
   - `AGENTS.md` tells agents to read CI through `garnixlogs`, which runs on
     the garnix VM. Point it at Gradient in the same change.
   - Install the App on sfiber. Its three tasks are in the configuration since
     the App was set up in phase 1, and get no webhook before this.

   From here the other private repos have no CI until they move.

2. [ ] Safety tests, **with no `tag:ci` identity yet**:
   - [ ] From an exec job, PostgreSQL (port and unix socket, which nftables does
         not cover), port 25 and a tailnet host are refused.
     - Result:
     - Date:
   - [ ] From an exec job, `nix path-info --store http://tsnixcache` works on a
         path that the cache has, `nix` is on `PATH` and `HOME` is writable.
     - Result:
     - Date:
   - [ ] A job reads its own evaluation through the nftables rule. It gets
         `$GRADIENT_API/api/v1/evals/$GRADIENT_EVALUATION` with
         `$GRADIENT_TOKEN`. The address is the VIP that this same host serves,
         so this also proves that the host reaches its own VIP.
     - Result:
     - Date:

   - [ ] Port 1058 is open to an exec job and closed to a fixed-output build.
         Nothing listens there yet, so start a throwaway listener on
         gigabuilder. On a rerun after step 3 the proxy itself is the
         listener: skip the command.

         ```sh
         systemd-run --collect --unit=port-1058-test -p RuntimeMaxSec=1h -p DynamicUser=yes \
           "$(nix build --print-out-paths --no-link nixpkgs#python3^out)/bin/python3" \
           -m http.server 1058 --bind 127.0.0.1 --directory /var/empty
         ```

         From an exec job, `curl http://127.0.0.1:1058/` gets an answer. Without
         this result the next one proves nothing.

         Then run the fixed-output build, as `kradalby` on gigabuilder. The
         build always fails. Its log must show `curl exit: 7` (no connection):

         ```sh
         nix build --impure --no-link -L --expr '
           with (builtins.getFlake "nixpkgs").legacyPackages.x86_64-linux;
           runCommand "port-1058-${toString builtins.currentTime}" {
             nativeBuildInputs = [ curl ];
             outputHash = lib.fakeHash;
           } "curl -sS -m 10 http://127.0.0.1:1058/ || echo curl exit: $?; exit 1"'
         ```

         Stop the listener: `systemctl stop port-1058-test`.
     - Result:
     - Date:

   The next three run on throwaway branches. **A failed poke proves nothing
   here**, because no job can poke without the identity. Each result is the
   reason that the job log or the API shows, and the job ends `failed`.
   - [ ] A red check: the job never starts. Its message in the API is
         `an attribute of dependsOn failed`.
     - Result:
     - Date:
   - [ ] An attribute that throws: the guard refuses. The job log has
         `refusing to poke:` with the evaluation errors and the attribute as
         `not built`.
     - Result:
     - Date:
   - [ ] The same evaluation, retried by a person: the retry has no evaluation
         errors and has lost the attribute. The guard still refuses. The job log
         has `refusing to poke: not built:` with the attribute.
     - Result:
     - Date:

   A check that the commit removes is not tested, because the guard cannot
   notice it. Its list comes from the same commit.

3. [ ] Give exec its live `tag:ci` identity: deploy its own tailscaled instance
       on `127.0.0.1:1058`.
   - [ ] Before step 4, run the fixed-output build of step 2 again, now against
         the proxy. First confirm that the proxy listens
         (`ss -ltn 'sport = :1058'`); else the result proves nothing. Its log
         must show `curl exit: 7`.
     - Result:
     - Date:
4. [ ] Through the real deployd:
   - [ ] A PR push builds, and its preview deploys.
     - Result:
     - Date:
   - [ ] A push to `main` builds and pokes once. beta, preview, monitor and
         headscale deploy (production follows signed tags only).
     - Result:
     - Date:
   - [ ] `release-tag` makes a release of a green `main` commit and production
         deploys. It refuses a red commit.
     - Result:
     - Date:
   - [ ] `release-tag` refuses a commit whose job is `aborted`, and accepts it
         after a person runs the job again.
     - Result:
     - Date:
   - [ ] Stop `gradient-worker`, push two commits to `main` one after the other,
         start it. The first evaluation ends `aborted` and `release-tag` refuses
         its commit, until a person retries that evaluation.
     - Result:
     - Date:
   - [ ] After the release, the explicit GC roots are refreshed and pass the check
         of [phase 1](gradient-phase1.md), step 1.
     - Result:
     - Date:
   - [ ] Rollback: make two releases A and B close together, with no schema
         change between them (`git diff --stat A B -- fiberdb/db/schema.sql` is
         empty; releases that change the schema are roll-forward only). Roll
         back from B to A.
     - Result:
     - Date:
   - [ ] The older rollback release is substituted on a cold host without
         activating it.
     - Result:
     - Date:
5. [ ] Webhook loss: stop the server, push, start it. The redelivery timer gets
       the commit evaluated with no person involved.
   - Result:
   - Date:
6. [ ] The database-heavy sfiber checks finish well under the limit with several
       PRs open.
   - Result:
   - Date:

## Gate

The result lines in steps 2 to 6 are the gate. All of them pass, inside
the deadline above.

## After the gate

- [ ] Move the other private repos from the inventory, one at a time.
- [ ] At each sfiber release until phase 3 ends: refresh the explicit GC roots and
      repeat the check of [phase 1](gradient-phase1.md), step 1.
- [ ] Watch in the first weeks, each with an alert:
  - closure size of `gcroots/gradient-server`,
  - cache limit at 80 %,
  - NARs Blocked,
  - stuck evaluation,
  - `main` wait time against the number from phase 0,
  - disk wear.

## Fallback

Available at any point until phase 3.

1. Turn Gradient off **in the configuration** and deploy: set `enabled = false`
   in [`gradient.nix`](gradient.nix). That one gate stops the server, the worker,
   the redelivery timer, PostgreSQL and the vhosts. A manual stop does not
   survive a reboot. Database, state and GC roots stay. Deploy core.oracldn too,
   or its Gradient alerts fire.
2. Start the garnix VM through OpenTofu (`running = true`), and turn the OOM
   shield on again in the configuration, service and timer. The CI-idle check in
   the deploy skill goes back to garnix.
3. Re-run in garnix every commit pushed since the stop (deployd holds a commit
   without a poke). If garnix has no check suite for a commit it never saw, a
   new push is the backup.

Full exit, also:

1. Refresh the explicit GC roots and run the check of
   [phase 1](gradient-phase1.md), step 1. Do not go on until it passes: after the
   next step only these roots hold the sfiber releases.
2. Remove `gcroots/gradient-server` and the worker's `gcroots/gradient`. Left
   behind, they pin the store and fleet paths are evicted first.
3. Destroy the datasets `vmpool/data/postgresql`, `vmpool/data/gradient` (with
   `logs` below it) and `vmpool/data/gradient-worker`, with their snapshots. They
   hold the database and both state directories. Touch nothing else on the pool: the garnix VM is on
   it.
4. Turn off the App's webhook.
5. Roll back to the generation from before Gradient, recorded in
   [phase 1](gradient-phase1.md), step 3. Once it is pruned, the way is a Git
   revert of the Gradient commits and a deploy. Then revert in Git in any case,
   or the next deploy brings Gradient back.

## Contract with sfiber

sfiber commits carry these values, and old commits keep them. Do not change
one without an sfiber change first.

| What                              | Value                                                                                                 |
| --------------------------------- | ----------------------------------------------------------------------------------------------------- |
| Project and task names            | `sfiber`; `main`, `branch`, `release`                                                                 |
| Exec apps                         | `apps.x86_64-linux.notify-deployd`, `apps.x86_64-linux.notify-deployd-preview`                        |
| `tag:ci` SOCKS5 proxy, from a job | `127.0.0.1:1058`                                                                                      |
| Cache, from a job                 | `http://tsnixcache`                                                                                   |
| API, from a job                   | `$GRADIENT_API`, which is the server's `serveUrl`: `https://gradient.dalby.ts.net`, without `/api/v1` |
| API for `release-tag`             | Tailscale VIP `gradient`, read from `GRADIENT_URL`                                                    |
| API key for `release-tag`         | read-only, `viewProject` on sfiber, in setec, read from `GRADIENT_API_KEY`                            |
| Worker caps for exec jobs         | `retries` 0, `timeout` 1800 s, `maxSilent` 600 s                                                      |

`release-tag` finds the evidence of a commit only while `main` keeps its
evaluation (`keep` of `main` in [`gradient.nix`](gradient.nix)). It refuses older
commits, also for a rollback. Until phase 3 complete garnix evidence for the
commit still counts.

## Notes on exec jobs

- `gradient-phase` needs a phase name (`gradient-phase poke --abort finish`).
  Each retry sets it again. It does not cover Force Abort or a worker stop.
- A Nix build started from a job runs as a build user (`nixbld*`), outside the
  owner match. A fixed-output derivation has the host network, so it reaches
  loopback. The port rule of step 1 keeps it away from the `tag:ci` proxy on
  port 1058, and steps 2 and 3 test that with a fixed-output build. The rest of
  loopback and the host's own proxies stay reachable from builds, as today. What
  limits that: only people who can push to the repo get builds, fork PRs are
  not built, any build of a branch can do the same without a job, and the build
  sandbox does not show the socket files and secrets of the host. See
  [gradient.md](gradient.md#deploy-on-green-sfiber).
- The deny rule still allows name resolution.
- `meta.gradient.network` has no effect without a VM.
- Check in this phase, when exec jobs first run, that the exec drop-in puts
  jobs in `build.slice`.
- The redelivery timer authenticates as the GitHub App, so it reads the App's
  private key. Limit who can read it.
- The redelivery timer runs more than once after a server start, because GitHub
  records a failed delivery with a delay.
