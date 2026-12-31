# Gradient phase 2: sfiber on Gradient

Goal: Gradient builds and deploys sfiber through deployd, end to end. This is
**the main gate**.

Design and rules for every phase: [gradient.md](gradient.md).

## Before starting

- `headscale-sfiber-ci-preauthkey.age` has gigabuilder as a recipient.
- Deadline: **no live poke for `main` within 4 hours of stopping garnix means
  fallback.** Phase 0 checks the 4 hours against the measured check durations
  (step 2 needs several full evaluations, run one after another).
- Open PRs branched before the sfiber change get no preview until rebased.

## Steps

Run in this order, so the safety tests come before the live identity.

1. [ ] Switch sfiber:
   - Stop the garnix VM through OpenTofu (`running = false`). A manual stop
     does not survive a reboot.
   - Turn the OOM shield timer off in the configuration (it fails and alerts
     when no VM runs).
   - The VM stays on disk 2 as the fallback.
   - Install the App on sfiber and apply the three tasks.

   From here the other private repos have no CI until they move.

2. [ ] Safety tests, **with no `tag:ci` identity yet**:
   - From an exec job, PostgreSQL (port and unix socket, which nftables does
     not cover), port 25 and a tailnet host are refused.
   - On throwaway branches, a red check, a throwing attribute and a removed
     check each end with the commit red and no poke sent. After a removed check
     the job may start; its own guard must refuse.
   - Result:
   - Date:
3. [ ] Give exec its live `tag:ci` identity. Move the required checks.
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

The result lines in steps 2 and 4 to 6 are the gate. All of them pass, inside
the deadline above.

## After the gate

- [ ] Move the other private repos from the inventory, one at a time.
- [ ] Watch in the first weeks, each with an alert:
  - closure size of `gcroots/gradient-server`,
  - cache limit at 80 %,
  - NARs Blocked,
  - stuck evaluation,
  - `main` wait time against the number from phase 0,
  - disk wear.

## Fallback

Available at any point until phase 3.

1. Stop the Gradient server and worker.
2. Start the garnix VM and the OOM shield timer.
3. Restore the required checks.
4. Re-run in garnix every commit pushed since the stop (deployd holds a commit
   without a poke). If garnix has no check suite for a commit it never saw, a
   new push is the backup.

Full exit, also:

1. Remove `gcroots/gradient-server` and the worker's `gcroots/gradient`. Left
   behind, they pin the store and fleet paths are evicted first.
2. Drop the database.
3. Clear both state directories.
4. Turn off the App's webhook.
5. Roll back the generation.

## Contract with sfiber

sfiber commits carry these values, and old commits keep them. Do not change
one without an sfiber change first.

| What                              | Value                                                                          |
| --------------------------------- | ------------------------------------------------------------------------------ |
| Project and task names            | `sfiber`; `main`, `branch`, `release`                                          |
| Exec apps                         | `apps.x86_64-linux.notify-deployd`, `apps.x86_64-linux.notify-deployd-preview` |
| `tag:ci` SOCKS5 proxy, from a job | `127.0.0.1:1058`                                                               |
| Cache, from a job                 | `http://tsnixcache`                                                            |
| API for `release-tag`             | Tailscale VIP `gradient`, read from `GRADIENT_URL`                             |
| API key for `release-tag`         | read-only, `viewProject` on sfiber, in setec, read from `GRADIENT_API_KEY`     |
| Worker caps for exec jobs         | `retries` 0, `timeout` 1800 s, `maxSilent` 600 s                               |

Add to step 2: from an exec job, `nix path-info --store http://tsnixcache`
works, `nix` is on `PATH` and `HOME` is writable.

Add to step 4: `release-tag` refuses a commit whose job is `aborted`, and
accepts it after a person runs the job again.

## Notes on exec jobs

- `gradient-phase` needs a phase name (`gradient-phase poke --abort finish`).
  Each retry sets it again. It does not cover Force Abort or a worker stop.
- A Nix build started from a job runs as a build user, outside the owner match.
  The deny rule still allows name resolution.
- `meta.gradient.network` has no effect without a VM.
- Check in this phase, when exec jobs first run, that the exec drop-in puts
  jobs in `build.slice`.
- The redelivery timer authenticates as the GitHub App, so it reads the App's
  private key. Limit who can read it.
- The redelivery timer runs more than once after a server start, because GitHub
  records a failed delivery with a delay.
