# Gradient phase 4: rename to `builder.giga`

Goal: rename the machine, as its own step, last (fewest references). The outage
is one reboot.

Design and rules for every phase: [gradient.md](gradient.md).

The cache node name, state and key do not depend on the host name. So no host
and no workflow changes its cache settings.

## Steps

- [ ] Rename:
  - `machines/gigabuilder/` to `machines/builder.giga/`,
  - `hostName = "builder"`, `domain = "giga.fap.no"` like the other giga hosts,
  - Tailscale node on both tailnets (the sfiber node has a hard-coded
    `--hostname`),
  - DNS,
  - monitoring targets,
  - `common/rnb-builders.nix`,
  - infrastructure (`git grep gigabuilder` lists the files).
- [ ] Keep the old DNS name as an alias. It goes last, after the gate.
- [ ] The first deploy names the config explicitly (`-H`), because nh picks it
      by target host name.
- [ ] Check the Jotta relabel rule in `machines/core.oracldn/monitoring.nix`.
- [ ] Check postfix `myhostname` (tell peer mail-stalwart first).
- [ ] Check restic retention by host name.

## Gate

- [ ] Deploy by the new name works.
  - Result:
  - Date:
- [ ] Cache reads work on both tailnets.
  - Result:
  - Date:
- [ ] Remote builds by the new name work.
  - Result:
  - Date:
- [ ] Alerts carry the new name.
  - Result:
  - Date:
- [ ] No reference to the old name is left outside restic history, dated
      runbooks and the DNS alias.
  - Result:
  - Date:

## After the gate

- [ ] Remove the DNS alias. This is the last step.
  - Result:
  - Date:

## Rollback

The previous generation, plus the tailnet name and DNS.
