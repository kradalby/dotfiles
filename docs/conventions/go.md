# Go

**Legacy / embedded-tools carve-out.** The rules below are written for
standalone apps and services. The small Go tools embedded in the dotfiles
monorepo (`pkgs/ac-web`, `pkgs/p3-controller`, `pkgs/rustic-wrapper`,
`pkgs/overlays/{authkey,rnb}`, `pkgs/oci-usage-exporter`) predate them and
deliberately keep their shape: they live under `pkgs/` with their own
`go.mod`, use `html/template`/embedded HTML instead of elem-go, and serve no
tsnet listener. Bring one up to the rules when you next rewrite it — not as a
drive-by. They DO follow: slog, backoff, testify, gofumpt, and the repo-root
`.golangci.yaml` (a minimal defaults-plus config, the sanctioned exception to
the copy-headscale's-config rule below — a monorepo of tiny tools doesn't
need a service-grade lint battery).

## Version & syntax

- Pin the **latest** Go release in `go.mod` and the flake. Match across build/lint/test.
- Use current-Go features: generics, range-over-func / iterators (`iter.Seq`), `slices`/`maps`/`cmp` stdlib, `min`/`max`. Don't hand-roll what the stdlib gives you.

## Toolchain (Nix)

nixpkgs lags Go releases, so each project pins its own Go, like tailscale. Plumbing lives in kranix, never in the flake. (ghdl, golinkdiff)

- Input `go`: go.dev's source tarball. tack: `url = "https://go.dev/dl/go{version}.src.tar.gz"`, `type = "fixed"`, `unpack = "tarball"`, `tag = "go{version}"`, `tags_from = "gh:golang/go"`.
- Exactly `go`: dotfiles' `[all_follow] go` swaps in its pin, so the fleet compiles Go once.
- Placeholders (see nix.md) in every repo another flake imports, so a plain flake can `inputs.<repo>.inputs.go.follows`; tack consumers override via `tackOverrides`. Repos nothing imports (dotfiles, sfiber) skip them.
- `common.goSource = inputs.go`. kranix builds Go with nixpkgs' recipe for that major and uses it for build, test, lint and format.
- devShell: `kn.goDevTools common` (go, gopls, golangci-lint, gofumpt, … on that Go).
- Never `pkgs.go`/`go_latest`/`go_1_NN` directly.
- App in a callPackage-style `package.nix` taking `buildGoModule`, so `.override { buildGoModule = …; }` swaps the Go.
- One builder: `callApp = pkgs: kn.callGoApp pkgs inputs.go ./package.nix { };`. Every output uses it with the pkgs it is given, so all are one derivation on the consumer's nixpkgs:
  - `overlays.default = final: _: { app = callApp final; };` exports only the app.
  - `packages.default = callApp nixpkgs.legacyPackages.${system};` never `import nixpkgs`/`pkgs.extend`.
  - Module package option `default = callApp pkgs;` never `self.packages`, never `mkPackageOption` (silently falls back on nixpkgs' same-named package), never set `nixpkgs.overlays`.
  - `checks.build = callApp pkgs;` and `common.package` so test/lint reuse it.
- Library: no overlay/packages/module; checks + devShell only.
- Only our packages use the pin; nixpkgs' Go packages keep Hydra's cache.

## Layout

- Packages at repo root, named by function (`state/`, `db/`, `web/`, `config/`, `mapper/`).
- **Never `internal/`, `pkg/`, `pkgs/`** or generic container dirs (generated code excepted). (headscale)
- `main` packages under `cmd/<name>/`, thin → one `Run()`/`Execute()`; logic lives in packages. (headscale, kra)
- Generated code in `gen/`, marked `// Code generated …`, lint-excluded.
- Every app serves on **both** a tsnet listener and a local listener, unless explicitly opted out.

## Dependencies

stdlib → `tailscale.com/*` → `kra/*` → blessed dep (below) → your own. Stop at the first that works.

| Need                                       | Use                                                                                                                                             |
| ------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------- |
| Networking / mesh / debug                  | `tailscale.com/*` — tsnet, tsweb, envknob, net/netip, util/eventbus                                                                             |
| Shared HTTP+Tailscale server, HTML helpers | `kra/web`, `kra/html`                                                                                                                           |
| Logging                                    | `log/slog` (zerolog only in headscale — tailscale heritage)                                                                                     |
| Config                                     | `github.com/knadh/koanf/v2` (env-only light; add `file` provider when a config file exists). `Netflix/go-env` is legacy.                        |
| CLI / flags                                | `github.com/peterbourgon/ff/v4` (the `ff.Command` tree) — **never cobra**. Prefer v4; `ff/v3/ffcli` is the older pattern, migrate when touched. |
| Internal decoupling                        | `tailscale.com/util/eventbus`                                                                                                                   |
| All HTML                                   | `github.com/chasefleming/elem-go` + htmx + SSE (server-rendered, no SPA)                                                                        |
| Tests                                      | `testify/require` + `google/go-cmp`                                                                                                             |
| Metrics                                    | `prometheus/client_golang` (exposition → Debug & metrics)                                                                                       |
| Backoff (never `time.Sleep`)               | `cenkalti/backoff/v5`                                                                                                                           |
| SQLite (embedded store)                    | `modernc.org/sqlite` (pure Go, `CGO_ENABLED=0`), opened via headscale `hscontrol/db/sqliteconfig` (WAL, busy_timeout, immediate txlock)         |
| SQLite migrations                          | `github.com/tailscale/squibble` — embedded `schema.sql` + hash-chained `UpdateRule`s, `schema.Apply` at open                                    |
| Typed SQL                                  | `sqlc` (engine sqlite): `db/queries/*.sql` + schema → generated package; `sqlc generate` in the dev shell                                       |
| Grafana dashboards                         | generate from Go with `github.com/grafana/grafana-foundation-sdk/go`; ship via the nix generated-artifact pattern (→ [nix.md](nix.md))          |

Specifics:

- **ff/v4:** root `*ff.Command` + `Subcommands`, each a `newXxxCmd()` owning its `ff.FlagSet`; `cmd.ParseAndRun(ctx, os.Args[1:])`; `signal.NotifyContext` for shutdown. (gigahost-go — v4 reference). `ff/v3/ffcli` (`*ffcli.Command` + stdlib `flag.FlagSet`) is the older form still in tsnixcache.
- **koanf:** env-only by default (light config, no file needed); add the `file` provider only when a config file exists. `Netflix/go-env` is legacy — don't use for new code.
- **elem-go** for every HTML surface, never string templates.
- **slog** constructed once, passed via constructor; no `fmt.Println`, no `log.Fatal`.
- `net/netip` not `net.IP`; `envknob` for toggles; `errgroup` + `context` threaded top-down (no bare `go`).
- **Twelve-factor:** config from env, log to stdout, stateless where possible.
- **SQLite persistence:** `modernc.org/sqlite` (no cgo) opened via `sqliteconfig.Default(path).ToURL()`; migrate with `squibble` (`//go:embed schema.sql` → `squibble.Schema{Current}`, `schema.Apply` at open, changes append hash-chained `UpdateRule`s that must match `schema.sql` byte-for-byte); typed queries via `sqlc` into a `db/dbsqlc` package. WAL mode makes the file litestream-replicable (→ [services.md](services.md)). (sfiber, ghdl)
- **Database access is always sqlc**, never hand-written SQL in Go: every query lives in `db/queries/*.sql` and runs through the generated package. `database/sql` only opens the database, applies the schema and starts transactions. One exception: a test that reads the schema catalog (`sqlite_master`), which sqlc cannot parse.
- **Grafana dashboards are generated from Go**, never hand-edited JSON: build them with the Grafana Foundation SDK in `cmd/dashboard`, and **put a legend on every panel**. Ship them with the ship-tool-and-output pattern (→ [nix.md](nix.md)) so the dashboard tracks the metrics/endpoints it charts. (tsnixcache, ghdl)

## Debug & metrics

- **Internal apps** (personal use): build on `kra/web`. It wraps tsnet + a local loopback listener and mounts `tsweb.Debugger` on both — one gated `/debug/` surface: varz, expvar (`/debug/vars`), pprof, `/debug/gc`, statsviz — plus `/metrics` (promhttp) linked from `/debug`. All gated to tailnet peers + loopback. Free; don't hand-roll.
- **Open-source / standalone apps** that can't depend on `kra` (ts1p, headscale): wire `tsweb.Debugger(mux)` yourself — on the local listener always, on tsnet when present — register statsviz, expose `/metrics` (promhttp), and link it from the `/debug` index (`debugHandler.URL("/metrics", "Metrics (Prometheus)")`). Import `_ "tailscale.com/tsweb/promvarz"` so `/debug/varz` carries the Prometheus registry too.
- Never a bare `/metrics` on an ad-hoc port with no `/debug`. Prometheus scrapes `/metrics`; access is `tsweb.AllowDebugAccess` (tailnet peers + loopback), no separate auth.

## Errors

- Package-scope sentinels: `var ErrX = errors.New(...)`.
- Wrap once at the source: `fmt.Errorf("doing thing: %w", err)`; callers decide. Test with `errors.Is`/`errors.As`.
- Constructors return `(*T, error)`, never panic. Optional config via `type Option func(*T) error`. (gigahost-go/client/options.go)

## Tests

- Table-driven; `testify/require` (fail-fast), `google/go-cmp` for diffs.
- Async: `require.EventuallyWithT`, never `time.Sleep`. Helpers take `testing.TB`, call `t.Helper()`.
- Test override hooks: `SetXForTesting`. Race detector on by default.
- One test file per source file: `map_request.go` → `map_request_test.go`. No `map_request_helpers_test.go`,
  no `map_request_edge_cases_test.go` — a reader looks in exactly one place.
- Benchmarks in `bench_test.go` per package. (tsnixcache)
- Run via flake apps (→ [git.md](git.md)), not bespoke scripts.

## Style / lint

- `golangci-lint` via `.golangci.yaml`: **enable all, disable a few** — copy the disable list from headscale (cyclop, funlen, lll, wsl, varnamelen, wrapcheck, mnd, exhaustruct, …). Don't curate from scratch.
- Formatting via treefmt: gofumpt → `goimports -local github.com/kradalby/<repo>`, nixfmt-rfc-style for the flake. (tsnixcache). Custom forbidigo bans (`time.Sleep`, inline log-field strings).
- Comments **terse, explain why not what**; package doc comment mandatory; short names in tight scopes.

## Copy from

- `headscale/hscontrol/app.go` — layout, errors, constructors, eventbus wiring
- `tsnixcache` — freshest full repo: ff/v3 ffcli subcommands, slog, package layout, bench tests
- `gigahost-go` — **ff/v4** (`ff.Command` tree) + koanf config, Option pattern (`client/options.go`)
- `headscale/.golangci.yaml` — enable-all / disable-few lint config
- `kra/web` — tsnet + local listener, `tsweb.Debugger` on both, statsviz, `/metrics`
- `sfiber/fiberdb/db` — squibble + sqlc + `sqliteconfig` SQLite persistence
- `ghdl` — scraper → SQLite (squibble/sqlc) → JSON API for Grafana; generated dashboards (`cmd/dashboard`)

## Stay current

Before building, verify against upstream — don't assume this guide is current:

- Latest Go release + notes (`go.dev/doc/devel/release`, `go.dev/blog`); bump `go.mod`, adopt new stdlib/syntax.
- Check `golang.org/x/*` and `tailscale.com/*` for a helper before hand-rolling.
- Search proposals/issues (`github.com/golang/go`) and `r/golang` / golang-nuts for anything non-trivial you'd write custom.
