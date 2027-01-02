---
name: deploy
description: Deploy the NixOS/darwin fleet from main with nh. Use for any fleet deploy, host reboot, or post-deploy verification in this repo.
---

# Deploy the fleet

## Scope

Deploy THIS repo to the hosts declared in `flake.nix` / `machines/`. Do not
write features, do not open PRs, do not deploy another repo. A host not in
`machines/` is out of scope — say so and stop. One host per deploy.

`<target>` below is the host's tailnet name, the dotted name with `-` for `.`
(`core.oracldn` → `core-oracldn`). nh picks the `nixosConfigurations` entry
named after `--target-host`, and the flake carries a dot-free copy of every
host for garnix, so no `-H` is needed. Pass `-H <node>` only when the target
is an IP (first deploy, before the host joins tailscale).

## nh quick reference

Run from the repo root, as `kradalby`, inside the devShell (direnv). `.` is
the flake. Everything after `--` goes to `nix build`.

deploy.giga asks the caches anew each time and takes every path they have, by its own
nix settings. No `--option` is needed, and nix would ignore it: `kradalby` is not a
trusted user there. On a Mac he is: append `-- --option narinfo-cache-negative-ttl 0`.

| Task                                               | Command                                                         |
| -------------------------------------------------- | --------------------------------------------------------------- |
| Preview a host (copies closure, activates nothing) | `nh os dry-activate . --target-host root@<target>`              |
| Live switch a remote host                          | `nh os switch . --target-host root@<target>`                    |
| Arm next boot, no unit touched                     | `nh os boot . --target-host root@<target>`                      |
| Build on the target itself (gigabuilder)           | add `--build-host root@gigabuilder`                             |
| Bootstrap by IP                                    | `nh os switch . -H <node> --target-host root@<ip>`              |
| This box                                           | `nh os switch . -H deploy.giga`                                 |
| Mac (on the Mac)                                   | `nh darwin switch . -H <host>`                                  |
| Mac → remote, build on gigabuilder                 | `rnb gigabuilder -- nh os switch . --target-host root@<target>` |
| Generations on a host                              | `ssh root@<target> nixos-rebuild list-generations`              |

Deploys run on deploy.giga, and only while a person allows it. dev.ldn still can,
for when deploy.giga is down; dev.giga reaches web.giga alone. Levels:

| Target                                 | Level        |
| -------------------------------------- | ------------ |
| `mcp.giga`                             | `deploy-hub` |
| `ts1p.giga`, `ts1p.ldn`                | `admin`      |
| `hermes` from dev.ldn, over Incus      | `admin`      |
| every other host                       | `deploy`     |
| deploy.giga and dev.ldn, on themselves | none         |

1. Do the preconditions first, so that the time is not spent waiting for CI.
2. Call `request_access` of the `tsjit` MCP server and say what lands. Show its link to
   the user, then wait as its answer says. The preview needs the access too.
3. Before Execute, check the end time. Less than 15 minutes left: ask again after it
   ends. The end of the time can cut a session that is activating.

A denial is final. Do not look for another way in.

On deploy.giga, tofu has its own level, `tofu`. The `incus/` root of infrastructure
also needs `admin`: its provider talks to the Incus servers. So do the Incus remotes,
which that root needs before its first plan (`machines/deploy.giga/README.md`).

Builds run on the deploying machine and fetch from tsnixcache
(priority 30) and cachix first, via `nix.settings.substituters`. Fleet hosts
have `max-jobs = 0` and never build, except `buildOnTarget` hosts (dev.ldn,
dev.giga, deploy.giga, gigabuilder). There is no fleet-wide command: deploy host by
host in the Order below.

## Preconditions

`nh` in this devShell is wrapped: `os|darwin|home switch|boot|test` refuse
unless the repo is on `main`, clean, in sync with
`origin`, and has nothing unpushed. If it refuses, report the message and
stop. Do not commit, push, checkout, stash or fetch to make it pass — that is
the human's call. `git-ready` runs the same check on demand. The wrapper also
adds `--use-substitutes` whenever `--target-host` is set, so the target pulls
from tsnixcache and cachix instead of receiving the whole closure from here.

Never build closures locally — no `nix flake check`, `nh os build` or
`cache-arm`. CI builds every NixOS host; a deploy only substitutes. (A Mac
builds its own config files; CI only evaluates those.) `ci.yml` builds them on
GitHub runners and pushes to tsnixcache. Until its run is `completed success`
for `HEAD`, no host is deployable:

    gh run list --workflow ci.yml --event push --branch main \
      --commit "$(git rev-parse HEAD)" --json status,conclusion

## Preview

Present the plan and get approval before Execute. The plan is built from
evidence, not guesses:

    ssh root@<node> nixos-version --json | jq -r .configurationRevision
    git log --oneline <that rev>..HEAD
    nh os dry-activate . --target-host root@<target>

The commit range is what is actually landing. A host tens of commits behind is
not a one-service deploy — it lands the whole backlog, including deliberate
deletions made months ago.

`dry-activate` builds, copies the closure and prints which units the switch would
stop, restart and reload; it activates nothing. That list picks the method
per host (see Execute). On deploy.giga any `building '…'` line is a cache
miss — stop it and find out why. dev.ldn always builds units and config files
itself, so there only a real package counts. dev.ldn also reuses a "not in cache"
answer from before CI finished pushing, for up to an hour, and then builds what
tsnixcache already has. Neither box can build arm at all;
`--build-host root@dev-oracfurt` is the native arm builder when the cache cannot help.

nh also lists the packages that change. It needs `dix` on the target, so a host
without it, or one that gets it with this deploy, shows no list: use
`nix store diff-closures` as in Execute step 2.

## Execute

One host at a time. Wait for Verify to pass before starting the next.

Pick the method from the host's dry-activate output:

- **tailscaled (or systemd-networkd) not in the stop/restart list** — live
  `nh os switch . --target-host root@<target>`. No reboot; a kernel change waits
  in the boot entry for a later one.
- **tailscaled restarts** — steps 1–3 below: `nh os boot`, read the diff,
  reboot. Typical when a host is behind a nixpkgs bump.

Capture the baseline first — Verify depends on it:

    ssh root@<node> 'systemctl list-units --state=running --no-legend | wc -l'
    ssh root@<node> 'systemctl list-unit-files --state=enabled --type=service \
      --no-legend | awk "{print \$1}" | grep -v @ \
      | xargs -r -I{} sh -c "systemctl is-active --quiet {} || echo {}" | sort'

1.  `nh os boot . --target-host root@<target>`
    — idempotent: yes; self-severing: no. Pushes the closure and arms the next boot. Touches no running unit.

    A nixpkgs bump replaces nearly every path, so the target briefly holds two
    full closures. `No space left on device` here is the disk being too small
    for that, and it can mean **inodes**, not blocks: check `df -i` as well as
    `df -h` before concluding there is room. The disk sizes live in
    `infrastructure/incus`; growing one is `tofu apply`, then `growpart` and
    `resize2fs` inside the guest (ext4 grows its inode tables as it grows).

2.  Read the diff. After step 1 `/run/current-system` is still the old
    generation while `/nix/var/nix/profiles/system` is the new one:

        ssh root@<node> 'nix store diff-closures /run/current-system /nix/var/nix/profiles/system'

    Read the **removals**, not just the additions. Escalate here — not after
    the reboot — if it shows any of:
    - a kernel or zfs-kernel change,
    - a tailscale/tailscaled version change,
    - a service disappearing that you did not expect,
    - anything under `secrets/` moving,
    - a closure delta far larger than the commit range explains.

    A version bump of a daemon that migrates its own database (headscale) is
    forward-only. Take a `sqlite3 <db> ".backup <db>.pre-<rev>"` copy before
    the reboot, mode 0640.

    Step 1 already armed the next boot, so backing out is not "do nothing".
    Undo it explicitly before any reboot, planned or not:

        ssh root@<node> 'nix-env -p /nix/var/nix/profiles/system --rollback && \
          /nix/var/nix/profiles/system/bin/switch-to-configuration boot'

3.  `ssh root@<node> systemctl reboot` — idempotent: yes; self-severing: yes.

**Never a live switch when tailscaled restarts, and never switch-then-reboot.**
nh rides Tailscale SSH, and that session lives inside tailscaled. An activation
that restarts tailscaled severs it, `switch-to-configuration` dies as a child
of that session, and the host is left with units **stopped but never started** — reporting
`is-system-running: running` with zero failed units, because a cleanly stopped
unit is invisible to the failed count. That gutted storage.ldn for 26 hours
and took 12 services down on core.oracldn. `nh os boot` cannot sever anything
because it never restarts a unit, and the reboot then activates the whole
generation from PID 1, which also repairs a previously half-applied one.
A switch followed by a reboot keeps the severing window — it is not the safe
option.

### Order

1. **x86** — `home.ldn`, `storage.ldn`, `ts1p.ldn`, `ts1p.giga`, `core.tjoda`,
   `storage.bassan`, `mcp.giga`, `gigabuilder`, `garnix`. A host can be in this list and
   still be unreachable; `tailscale status` reports how long one has been
   offline, and a host that has not been seen for weeks is not a deploy
   target. Check before queueing it, not after the push hangs.
2. **arm64** — `core.oracldn`, `dev.oracfurt`, `rpisc`. Only after the
   `ci.yml` run for `HEAD` succeeded.
3. **dev.ldn, dev.giga** — after approval: a switch can end the agents' sessions.
4. **deploy.giga** — last, on itself, after approval. The other hosts get
   `max-jobs = 0` from `lib/box.nix` unless they set `buildOnTarget`, so they
   need it up. `dev.oracfurt` is the exception — it forces
   `max-jobs = "auto"` to serve as garnix's aarch64 builder.

### Per-host

- **deploy.giga** is this box. `ssh root@deploy-giga` is SSH-to-self and is
  refused; that is correct, not drift. Deploy it locally, as `kradalby` (nh
  refuses to run as root and calls sudo itself):
  `nh os switch . -H deploy.giga`. The gated nh puts
  `/run/wrappers/bin` first, so it finds the setuid sudo rather than the plain
  one in `sw/bin`. If activation ever dies on `must be owned by uid 0`, the
  devShell is serving a stale nh — `rm -rf .direnv`, because nix-direnv
  watches `flake.nix` and `.tack/pins.*` (see `.envrc`), not the files they import.
- **gigabuilder** builds on itself: add `--build-host root@gigabuilder`.
- **gigabuilder + garnix** are one deploy, in a CI-idle window. garnix is
  gigabuilder's Incus guest, so a gigabuilder reboot bounces CI too. Wait
  until both hold:

      ssh root@garnix "sudo -u postgres psql -d garnix -Atc \
        'select count(*) from builds where status is null'"   # 0
      gh repo list kradalby --source --no-archived --limit 200 \
        --json nameWithOwner --jq '.[].nameWithOwner' |
        xargs -P 8 -I{} gh run list -R {} --branch main --limit 10 \
          --json status,url --jq '.[] | select(.status != "completed") | .url'  # no output

  The second because pushes to `main` in most repos upload to tsnixcache on gigabuilder. A
  garnix restart cancels pending builds rather than resuming them. Then
  `nh os boot` both, reboot gigabuilder once: the guest restarts with it and
  boots its armed generation, so CI goes down once, not twice. Check the
  queue again right before the reboot.

- **gigabuilder**'s root is on ZFS (`rpool/root`), the only host where that
  is true, so a zfs bump decides whether it boots at all. It also serves tsnixcache, which the rest of the
  fleet substitutes from.
- **`dev.ldn`, `home.ldn`, `storage.ldn`, `ts1p.ldn`** are guests of a
  different Incus server, `ldn` (10.65.0.15), which is not a host in this
  repo. Deploying gigabuilder does not touch them. Confirm with
  `incus list ldn:` and `incus list gigabuilder:` rather than assuming.
- **`ts1p.giga`, `ts1p.ldn`** both serve `setec`, which deploys and boots read
  secrets from. ts1p.giga is primary. Deploy the standby, ts1p.ldn, first. Verify
  it before you touch the other: name the node, `setec-ldn` or `setec-giga`, in
  `SETEC_SERVER` and require
  `loaded from setec`, as in `machines/ts1p.giga/README.md`. A plain `secret`
  falls back to 1Password and hides a dead node.
- **darwin** (`kratail2`, `krair`): nh has no `--target-host` for darwin;
  deploy on the machine itself with `nh darwin switch . -H <host>`.
  `kradalby-llm` is standalone home-manager:
  `home-manager switch --flake .#ubuntu@kradalby-llm -b backup`.

If a switch did sever mid-activation, finish it detached so it survives the
disconnect:

    ssh root@<node> 'systemd-run --unit=complete-activation --collect \
      --service-type=oneshot /run/current-system/bin/switch-to-configuration switch'

## Verify

Three outcomes: pass, fail, **inconclusive**. Inconclusive stops and asks — it
is not "probably fine".

Run `/homelab-triage` after the host is back and read alertmanager; it covers the
fleet-wide signals this list does not.

1.  `ssh root@<node> systemctl is-system-running` — `running` = pass,
    `degraded` = fail, no answer inside the reboot window = inconclusive.
2.  Running-unit count against the Execute baseline. **Fewer units than before
    = fail**, even with zero failed units — but identify which units before
    calling it. The count includes transients that say nothing about health:
    each SSH session adds a `session-*.scope`, and `nix-daemon.service` is
    socket-activated, so it shows active only while a build is running. Check
    #7 below, which counts only enabled services, before trusting a delta.
3.  `ssh root@<node> nixos-version --json | jq -r .configurationRevision` must
    equal `git rev-parse HEAD`. `DIRTY` means it was built from an unclean tree.
4.  Prometheus, by short name. PromQL on stdin — inline `query=` gets
    mangled by nested quoting.

        curl -s -G http://prom/api/v1/query --data-urlencode query@- <<< 'up == 0'

    No data returned = inconclusive, never pass.

5.  Alerts:

        curl -s 'http://alertmanager/api/v2/alerts?silenced=false&inhibited=false&active=true'

    A burst during the reboot window is expected — `NodeExporterDown{target=<node>}`
    inhibits its dependents by design. What matters is that it clears. The
    `Watchdog` alert must be present; its absence means the dead-man is broken.

6.  On home-manager hosts (such as dev.ldn) check **user** units too. A failed
    home-manager activation freezes user services on the old generation, so the
    system units can look perfect while nothing new was adopted.

7.  Nothing enabled is sitting stopped. This is the failure mode a severed
    switch leaves behind, and it is invisible to `--failed` and to
    `is-system-running`:

        ssh root@<node> 'systemctl list-unit-files --state=enabled --type=service \
          --no-legend | awk "{print \$1}" | grep -v @ \
          | xargs -r -I{} sh -c "systemctl is-active --quiet {} || echo {}" | sort'

    Diff against the same command captured in Execute. Roughly 20 lines is
    normal — oneshots that ran and exited — so only entries that are **new**
    since the baseline count. Any of those is a fail: start it and find out
    why it did not come up.

Prove a failure from the host before calling it real: `systemctl is-active`,
`ss -lntp`. A probe failing while the daemon is listening means the path is
blocked, not the service.

## Rollback

Trigger: any Verify check fails, or two consecutive inconclusive results.

    ssh root@<node> 'nixos-rebuild --rollback switch'
    ssh root@<node> systemctl reboot     # if the rollback is itself self-severing

`common/nix.nix` sets `boot.loader.*.configurationLimit` to `mkDefault 5` and
GC deletes older than 10 days, so rollback goes no deeper. gigabuilder
overrides the limit to 10. Read the host's own generation list before relying
on a depth: `nix-env -p /nix/var/nix/profiles/system --list-generations`.

If a host is out of disk, `emergency-full-disk` is on every server
(`profiles/server.nix`). It frees a 2 GB ballast file, vacuums the journal and
collects garbage — but it also **deletes all but 2 system generations**, so
running it destroys the rollback depth above. Roll back first if you still
might need to, then reclaim.

Cannot be rolled back: agenix key rotation, filesystem or dataset changes,
anything that migrated data on disk. Those are forward-fix only.

Physical access decides whether a bad reboot is recoverable. Ask which site a
host is at rather than trusting a list here — the fleet moves:

- **Leiden, NL** — hands available.
- **Sandefjord, NO** — colo, provider console only.
- **Sandefjord, NO** — Bassan's house.
- **Tjodalyng, NO** — no hands, no console, no second host. Every reboot is
  one-way.
- **Oracle Cloud** — OCI web console.

`.ldn` means Leiden. `oracldn` means Oracle London. Both are correct — do not
"fix" either.

## Escalate

Ask before these, and only these. Everything else proceeds.

- **Every reboot.** Execute step 3 does not run until the human says so.
- Any finding from the Execute step-2 closure-diff list.
- Deploying `dev.ldn` or `dev.giga` at all — agents work there.
- Deploying `deploy.giga` at all — it builds for the fleet, and you run on it.
- Deploying `core.tjoda` at all — no hands, no console, and it is the only
  host at that site, so every reboot is one-way. It also advertises
  `10.62.0.0/16` into the tailnet, so while it is down nothing at Tjodalyng is
  reachable, itself included. It is not the LAN gateway; that is a separate
  device at `10.62.0.1`. State the closure diff and wait.
- Deploying `gigabuilder` — it bounces its Incus guests, including CI.
- A rollback that Rollback says cannot be rolled back.
- `ci.yml` red on HEAD, or still running after two hours.
- Anything the wrapped `nh` refused.

## Notes

- Deploy drift is `configurationRevision` diverging **between** hosts. All
  hosts lagging main together is normal.
- `root@<node>` works over Tailscale SSH; `sudo` as `kradalby` over ssh does
  not (no askpass). Use root.
- `nh os switch` on a cold cache can outrun a tool-call timeout. Run it in
  the workspace's shell pane and watch, not inline.
- From krair, when deploy.giga is down:
  `rnb gigabuilder -- nh os switch . --target-host root@<target>`.
