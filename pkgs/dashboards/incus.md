# Incus dashboard

Replaces grafana.com 19727, which file provisioning never made work: its
queries point at the unresolved import input `${DS_INCUS}`, and it sums every
hypervisor into one "project".

One dashboard, built by `buildIncus` in `incus.go`. Metrics only. Its uid,
`bGY-LSB7k`, is 19727's: provisioning runs with `disableDeletion`, so a
dashboard dropped from the provider stays; taking its uid replaces it in place
and keeps bookmarks.

## Decisions

- Own design for a fleet of a few hypervisors running VMs, not a port of 19727.
- Host hardware stays in Node Exporter Full; this dashboard shows only what
  bears on guests, and links out.
- No log panels: nothing ships Incus logs to Loki.
- Guest OOM kills, swap, and link errors and drops are shown, and alerted on,
  though Incus does not report them truly for Linux VMs: its agent leaves OOM
  kills, errors and drops at 0, and `incus_memory_Swap_bytes` is only cached
  swap, so it under-reads. They stay because they are meant to work and will
  once the agent fills them. Until then a 0 proves nothing: the `OOMKill`,
  `SwapThrash` and `NetworkInterfaceErrors` alerts and Node Exporter Full read
  the guest's own node exporter. OOM kills and swap in a VM without one are
  seen nowhere.
- No snapshot row yet. Incus exports no snapshot metric. Names agreed with the
  snapshot work, for when something exports them:
  `incus_snapshot_last_created_timestamp_seconds`, `incus_snapshots` and
  `incus_snapshot_next_expiry_timestamp_seconds`, labelled
  `host, project, pool, kind, name`.

## Layout

Variables: `datasource`, `host` (multi, All), `name` (multi, All, filtered by
host). No `job`, `project` or `top`. `name` lists the VMs table's set: VMs
with CPU series in the time range, and on a hypervisor that is down, those it
ran at its last scrape within the last 30 days, so a long outage does not hide
them.

Annotations: VM boots, daemon restarts, both off by default. Grafana cannot
scope an annotation to a repeated row, so on they mark every row with every
host's and VM's events. Turn them on with one host or VM selected.

Tables colour a cell only when it needs a look, sort problems first, and leave
a cell blank when nothing is known (a down hypervisor, a stopped VM), never 0.

1. **Fleet.** Stats: hypervisors up and down, VMs running and not reporting
   (defined but silent on a live hypervisor, plus those a down one ran at its
   last scrape), VMs without agent, OOM kills in range, active warnings,
   firing Incus alerts. They ignore the `name` picker. The alert count
   reads `ALERTS`, before inhibition, so a down hypervisor adds its guests'
   alerts; the fleet dashboard reads Alertmanager for what pages. Then one
   table with a row per hypervisor: daemon up or down, CPU %, memory %, vCPU and
   memory overcommit, pool used %, zpool health, VM count, daemon uptime. The
   host cell links to this dashboard filtered to it and to Node Exporter Full
   for that host (`var-job`/`var-node` from a hidden column: `nodes` and
   `:9100` on NixOS, `incus` and `:8443` on IncusOS). There is no header link
   to Node Exporter Full; it would open on that dashboard's default host.
2. **Hypervisor** (collapsed, repeats per `host`). Host CPU and memory with the
   sum of guest memory overlaid, storage pool use, daemon health (uptime,
   warnings, running operations, goroutines, heap, scrape duration).
3. **VMs.** One table with a row per VM, from the set `name` lists:
   hypervisor, project, state (running, no agent, not reporting, hypervisor
   down), vCPUs, CPU %, steal %, memory, root filesystem %, uptime, reboots,
   OOM kills. Not reporting is all Incus tells: stopped, deleted, or running
   while its metrics fail. Clicking a VM sets `host` and `name`; there is no
   `project` variable, so a VM of the same name in another project of that
   hypervisor shows too. Below it a state timeline of presence per VM,
   labelled with name, hypervisor and project.
4. **VM** (collapsed, repeats per `name`). CPU by mode (user, system, iowait,
   steal, and irq, softirq and nice summed as other), memory, filesystem % per
   mountpoint, disk bytes and IOPS, network bits per interface, packets and
   errors and drops summed per direction, processes.

No clock skew column. `incus_time_seconds` comes from the daemon's metrics
cache, so its distance from the scrape timestamp is the cache's age: the same
for every VM on a host. Nothing Incus exports gives the guest clock against a
reference; NixOS guests' own `node_timex_offset_seconds` does, in Node
Exporter Full and the clock alerts.

## Query rules

These are the traps the surveyed dashboards fell into.

- Scope by `host`. One scrape job covers every hypervisor.
- vCPU count is
  `count by (host, project, name) (incus_cpu_seconds_total{type="virtual-machine",mode="user"})`.
  `incus_cpu_effective_total` reads 0 for our VMs.
- Used memory is `MemTotal - MemAvailable`, matching the alerts.
- Every `rate()` of `incus_cpu_seconds_total` keeps only per-vCPU rates of at
  most 1. While a VM boots without its agent, Incus reports QEMU's vCPU thread
  time as `system`, counted since QEMU started; the jump to it from the guest's
  counter is not a reset, so `rate()` reads it as CPU time. A VM that boots
  soon after QEMU starts jumps only a little, to just above 1 per vCPU, which
  is also where jitter on a pegged vCPU lands. Dropping both is kept over
  clamping to 1: a dip at saturation misleads less than a VM drawn pegged at
  every boot.
- A VM is `host`, `project` and `name`, with `type="virtual-machine"`:
  names repeat across projects and hypervisors, and containers export the
  same series.
- VM rows come from `last_over_time` of one CPU series per VM (`cpu="0"`,
  `mode="user"`, which the agent and QEMU both report): over `$__range`, and
  for a hypervisor that is down, which reports nothing since it went, the VMs
  it ran at its last scrape within 30 days. Only a good scrape writes the
  daemon's `incus_uptime_seconds`, and a VM's series come in the same
  scrapes, so a VM still running then shares that sample's time; one
  stopped, deleted or migrated away earlier has an older one and is left
  out. The subquery steps every 5m, so a VM started in the last 5m before
  the outage can be missing, and one stopped in them can still be listed.
  A recovery shorter than a step can fall between two: the roster then dates
  from the last step before it, however long ago, until the host is back.
  The `name` variable lists the same set.
- Down state and the not-reporting count take only that last-scrape set, not
  the range: a VM migrated away within the range is not reporting on its old
  host, not down with it.
- Without the agent, memory is a host estimate (total minus QEMU's RSS,
  near zero available). The VM memory cell and chart and the hypervisor's
  guests used take agent samples only.
- Running VMs are counted from `incus_cpu_seconds_total`, which exists without
  the agent. Defined VMs come from `incus_project_resources_total`. There is no
  state metric: a VM not reporting is the gap between the two.
- Agent up is `incus_time_seconds > 0`. Without the agent Incus falls back to
  QEMU and still exports the guest clock, as 0, and zeros for other
  agent-only series, so a series being there proves nothing.
- OOM kills drop the fallback's samples before `increase`: its counter reads
  0, and the agent's return would read as a reset and every kill since boot.
  A count that rose before a VM's first agent sample in the range is missed;
  for the alert, whose range is 5m, that is a kill during a longer agent gap.
- The VM row repeats on `name` alone: Grafana repeats a row over one variable,
  so VMs sharing a name share one row. Every aggregate there groups by `host`
  and `project`, so their vCPU counts and rates never mix; their series share
  legend names and differ by label in the tooltip.
- `incus_operations_total` and `incus_warnings_total` are gauges. Never `rate()`.
- Packet rates are not multiplied by 8. Network panels exclude `lo`, veths,
  docker bridges and `br-*`: their traffic also crosses the main interface,
  and a docker host has dozens of them.
- Host `node_*` series live in `job="incus"` on IncusOS and in `job="nodes"` on
  NixOS hypervisors. Join on `host`, not on `job`.

## Tests

Incus is upstream, so metric names cannot be checked against local source as
leiden does. `incus_test.go` holds an allowlist of the names Incus exports and
fails on any query that uses another `incus_*` name.

Where a query's point is what it returns, tests evaluate it with promtool
against fixtures (`evalPromQL` in `main_test.go`): VM identity, agent and OOM
handling, a hypervisor down longer than the range. They skip without promtool;
the Nix build provides it.
