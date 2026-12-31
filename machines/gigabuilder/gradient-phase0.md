# Gradient phase 0: prepare

Goal: collect the facts and baselines, and make sfiber ready for both CI
systems. garnix is still the CI.

Design and rules for every phase: [gradient.md](gradient.md).

## Steps

- [ ] The design is in [gradient.md](gradient.md), and each phase runbook holds
      its notes.
- [ ] Inventory:
  - which private repos garnix builds,
  - their required checks,
  - GitHub App installs,
  - whether any needs an aarch64 build from garnix (if yes, the ARM lane comes
    back into scope),
  - that the sfiber `tag:ci` key is still valid and reusable.
- [ ] Baseline numbers:
  - check durations,
  - disk wear and write rate, with a stop threshold,
  - the longest acceptable wait for `main`.
- [ ] sfiber: one change, in one PR, is **merged**:
  - the dual notifier,
  - a dual `release-tag`,
  - docs that name who recovers a lost poke.
- [ ] sfiber: one normal production release ships with them under garnix.
  - That release is the rollback target. Older commits have no `meta.gradient`
    and a hard-coded garnix proxy, so Gradient can never run their deploy job.
  - Until phase 3, `release-tag` accepts complete evidence from either system:
    all garnix checks green, or the live Gradient `notify-deployd` job.
- [ ] The Gradient GitHub App is created.

## Gate

- [ ] The inventory is recorded.
  - Result:
  - Date:
- [ ] The baselines are recorded, with the stop threshold for disk wear and the
      wait number for `main`.
  - Result:
  - Date:
- [ ] The sfiber change is merged, and one production release shipped with it
      under garnix.
  - Result:
  - Date:
- [ ] The Gradient GitHub App exists.
  - Result:
  - Date:
- [x] The `tag:ci` key is confirmed valid.
  - Result:
  - Date:

## Inventory, 2026-12-31

Read-only. Durations include queue wait, because garnix stamps the start when
it creates a check.

Private repos garnix builds:

| Repo            | State  | Deploys from CI | Needs aarch64 or darwin |
| --------------- | ------ | --------------- | ----------------------- |
| sfiber          | active | yes, pokes      | no                      |
| infrastructure  | active | no              | no                      |
| tscap           | active | no              | no                      |
| headscale-bench | idle   | no              | no                      |
| betteroako      | idle   | no              | no                      |

- No check is required on any of them. Branch protection is not available on
  these repos. "Move the required checks" in phase 2 is therefore a no-op, and
  `release-tag` is the only gate that reads CI results.
- Only sfiber has a `garnix.yaml`. The others take the instance default.
- The test repo for the phase 1 build is `betteroako`: idle, three checks.
- sfiber has 286 open pull requests, all drafts, 163 of them stacked on another
  branch. Each needs a rebase onto the dual notifier before Gradient gives it a
  preview. GC roots in phase 1 cover only the pull requests that hold a preview
  slot.
- `infrastructure` and `tscap` are active. They have no CI from phase 2 step 1
  until they move, so they move straight after the sfiber gate.

sfiber durations in minutes:

| Run                     | Median | p90 | Max |
| ----------------------- | ------ | --- | --- |
| `main`, start to finish | 21     | 65  | 110 |
| PR, all checks          | 36     | 68  | 782 |

Slowest checks: `go-race-app`, `go-test`, `go-rapid`, `nixosConfig headscale`.

Disks, both KINGSTON SNV3S500G:

| Disk    | Pool   | Wear  | Written | Spare | Media errors |
| ------- | ------ | ----- | ------- | ----- | ------------ |
| nvme1n1 | rpool  | 100 % | 329 TB  | 100 % | 0            |
| nvme0n1 | vmpool | 62 %  | 104 TB  | 100 % | 0            |

Stop threshold: spare below 50 % or one media error on either disk. Then stop
the rollout and ask the owner.

Memory, one snapshot, not a peak: 61 GiB total, no swap. The garnix VM holds
16.5 GiB resident. ARC is at its 8 GiB maximum. tsnixcache uses 0.2 GiB.

Host facts the design relies on, confirmed: nix-daemon has `Delegate=yes` and
`OOMPolicy=continue`; qemu runs in `system.slice/incus.service` with
`oom_score_adj` -500; Nix is 2.36.

Longest acceptable wait for `main`: 15 minutes in the queue, proposed, not yet
confirmed by the owner.

The `tag:ci` key (`headscale auth keys list` on the sfiber headscale): valid,
reusable, not ephemeral, expires 2027-07-10. It is the only `tag:ci` key and
the garnix node joined with it. Not checked: that
`headscale-sfiber-ci-preauthkey.age` holds this key, and whether a new node
waits for approval (the key is not preapproved).

## Rollback

No host change in this phase. garnix stays the CI.
