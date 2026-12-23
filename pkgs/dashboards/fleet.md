# Fleet dashboard

One page for every machine: what is wrong now, then one row per machine, then
trends. uid `fleet`, built by `buildFleet` in `fleet.go`. It links into Node
Exporter Full and the Incus dashboard instead of repeating them.

## Decisions

- **Rows are machines with full metrics**: every NixOS host plus the IncusOS
  hypervisors. Rows are driven from `up`, so a machine that is down keeps its
  row. Laptops appear only in the backup panel. Network gear and plugs do not
  appear.
- **Site and kind are scrape-time labels**, set from one Nix map of host to
  `site` and `kind`. The dashboard never guesses them from the host name.
- **"What is wrong now" reads Alertmanager**, through an Infinity datasource
  named `Alertmanager`. Alertmanager already applies inhibition and silences;
  `ALERTS` in Prometheus does not, and repeating the inhibit rules in PromQL
  would be a second copy that drifts. The datasource points at a read-only
  listener on core.oracldn (`machines/core.oracldn/alertmanager-read.nix`):
  any Grafana viewer can send Infinity queries with any method, and
  Alertmanager takes silences and alerts by POST.
- **`host` is the machine label.** `target` names the machine an alert blames
  and differs from `host` on VIP and tsnet jobs. `nodename` collides between
  sites and is never a key.

## Layout

Variables: `datasource`, `alertmanager` (hidden; the Infinity datasource
named `Alertmanager`), `site` (multi, All), `host` (multi, All).

1. **Now.** Stats: machines up and down, hypervisors down, backups overdue,
   with no result and the oldest age, SLO budgets exhausted and all budgets.
   Alert list from Alertmanager, critical and warning. An empty list and a
   failed read both show No data; only the failure carries Grafana's error
   mark. A `noValue` text cannot tell them apart and would also fill blank
   cells, so there is none.
2. **Machines.** One table, a row per machine, down ones first, then by
   name: machine, site, kind, status (scrape and ping combined, so "alive but
   exporter broken" differs from "dead"), down for, then the problem columns
   (failed units, disk and pool health, failing probes backed by this
   machine, late backups), then CPU %, memory %, fullest disk %, uptime,
   nixpkgs drift, hypervisor. A cell is coloured only when it needs
   attention. The machine cell links to Node Exporter Full on that host, the
   hypervisor cell to the Incus dashboard. Oldest backup, the build string and
   the kernel are left out so the problem columns fit a 1920px screen; the
   Backups row has ages, Node Exporter Full has build and kernel.
3. **Backups.** Age per host and repository, laptops included, and whether
   it is overdue or has no result yet.
4. **Trends.** Presence timeline, one track per machine; CPU, memory and disk for the
   five machines highest on average over the range (fixed for the range, so
   the legend holds five names); SLO budget remaining, floored at -100%.

## Query rules

- restic series carry the machine in `instance`, not `host`. Normalise with
  `label_replace` before joining.
- IncusOS hosts have `node_*` inside `job="incus"`; NixOS hosts in
  `job="nodes"`. Join on `host`.
- Machine up, status, down for and last up read the node exporter's `up`
  where a machine has one, and the `incus` job's only where it has none
  (IncusOS). A NixOS hypervisor is in both jobs; either `up` alone would call
  it up while its node exporter is dead.
- Node Exporter Full links need `var-job=incus` and port 8443 for IncusOS.
- Site and kind ride on the status query. It joins ping with
  `on (host) group_left ()`; a one-to-one `on (host)` keeps only `host` and
  would drop them. The presence timeline aggregates them away again: a
  machine whose labels change would otherwise draw two tracks.
- Down for is the time since `up` was last 1, from 30-day subqueries that
  step at each job's scrape interval: 60s for the node exporter, 30s for
  IncusOS's incus job, so a recovery of one scrape counts unless scrape
  jitter slips it between two steps. Ages are to the step, not the scrape.
  The branches keep `job` until the final `max`, so a machine that moved
  between jobs reads its newest answer.
- Problem columns use the alerts' rules. Disk health counts a SMART disk only
  while `smartmon_device_smart_enabled` is 1. Failing probes take every
  probe with a `target`, so dedicated jobs such as `restic-jotta-probe`
  count. SQLite backups count only while `sqlite_backup_expected` says so,
  and an expected job with no result counts as late.

## Open

- Presence signals beyond Prometheus (tailnet online state, uptime-kuma) come
  from the node-presence work. The Machines table gets columns for them when
  their metric names are agreed.
- Not exported today, so not shown: deployed flake revision, time since
  deploy, reboot required. The nixpkgs column reads `node_os_info`
  `build_id`, which names nixpkgs, not the system closure, so it cannot see a
  machine that missed a deploy.
