# Alerts ship with the service

## Intent

Dashboards already travel with the app (`cmd/dashboard` → `grafanaDashboards`).
Alerts lived in `machines/core.oracldn/monitoring.nix`, far from the metrics
they read, so a metric rename in an app could not fail that app's CI. Each
owned service now generates its alerts in Go beside its dashboard, tests them
there, and dotfiles loads the generated file.

## Goals

- Rules, their promtool tests, and checks against the exported metrics live
  beside the code that emits the metrics.
- A renamed metric, an unscoped selector or an untested alert fails the
  service's own checks. So does an alert no panel charts, where the service
  ships its own dashboard; the `pkgs/` ones do not.
- Dotfiles consumes a built rules file, the way it consumes dashboards.

## Non-goals

- New alerts. Services without alerts today stay without.
- Fleet alerts (node, systemd, zfs, smartctl, network, incus, backups) and
  third-party apps (mcphub, litestream, syncthing, postgres) stay in dotfiles.
- SLOs stay in `slo-spec.nix`.

## Approaches

| Approach                                         | Verdict                                                                                                            |
| ------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------ |
| Plain YAML rules + promtool tests                | Rejected after a side-by-side build of ghdl: promtool tests feed made-up series, so a renamed metric still passes. |
| **Go generator, shared code in `kra/promrules`** | **Picked by kradalby.** Same metric selectors as the dashboard; `go test` reads the app's source.                  |
| Nix attrset rules (srvos shape)                  | Rejected: rules far from the Go code.                                                                              |
| Jsonnet mixin                                    | Rejected: second language, mixtool stale.                                                                          |

No Nix RFC or nixpkgs convention exists for packages that ship rules.

## The contract

- `github.com/kradalby/kra/promrules`, its own Go module (only a YAML
  dependency): `Rule`, `Bind(name, job, rules)`, `Write`, `Rose` (counter rose,
  restart-safe), and test helpers `Declared`, `Check` (metric exported, every
  selector carries the job), `Charted` (metric on a dashboard panel).
- Every selector is written with `promrules.Job` (`job="$job"`); the fleet's
  scrape job replaces it, so one host's series never answer for another's.
- Flake (service repos): `lib.prometheusRules { pkgs, job, ... }` returns the
  rules file. In-repo packages: `passthru.prometheusRules { job }`.
- Check: kranix `lib.prometheusRules { pkgs, name, src }` runs `promtool check
rules`, `promtool test rules`, and fails on an alert with no test case.

## Headscale

Upstream project: it must not import kra. Its alerts are built in headscale's
own style beside its dashboard (`hscontrol/grafana`, `headscale generate
prometheus-rules`, a servertest against a live server), with the same flake
interface. Dotfiles keeps its inline headscale rules until that lands upstream,
and keeps `HeadscaleNodestoreEmpty` afterwards (dropped upstream).

## Status

| Service                                       | Where     | State                                                   |
| --------------------------------------------- | --------- | ------------------------------------------------------- |
| asparges                                      | own repo  | on kra/promrules; pin unchanged until its branch merges |
| ghdl, tsnixcache, ts1p                        | own repos | converted; tsnixcache and ts1p gained their first tests |
| energyd, oci-usage-exporter, github-star-feed | `pkgs/`   | converted                                               |
| headscale                                     | upstream  | built by the dashboard agent, PR by kradalby            |

## Needs kradalby

- Merge kra `promrules` and kranix `prometheus-rules`, then move pins back to main.
- Merge the service branches and move their pins back, along with
  `kra/promrules` in the `pkgs/*/go.mod` files; open the headscale PR.
- Conventions are stale: `services.md` says every rule's test lives in
  `checks/prometheus-rules`, `nix.md` has no alerts counterpart to the
  dashboard section, and `README.md` says shared helpers go in kra while
  promrules is a nested module there.
