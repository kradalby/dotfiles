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
- [ ] The `tag:ci` key is confirmed valid.
  - Result:
  - Date:

## Rollback

No host change in this phase. garnix stays the CI.
