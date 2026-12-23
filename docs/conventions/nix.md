# Nix

## kranix (the rule)

App and library repos route all checks through [`kradalby/kranix`](https://github.com/kradalby/kranix). Extend it; don't hand-roll checks. CI just calls the resulting `checks.*`. The dotfiles monorepo is the exception: its checks (monitoring, secrets-sync, per-package Go builds, formatting) are bespoke `checks.*` outputs in-flake — same CI contract; it takes only kranix' Go toolchain.

```nix
# Pins live in .tack/pins.toml (`recomposable = true`); flake.nix only declares
# placeholders so plain flakes can `follows` them (manic-systems/tack#260).
inputs = {
  empty = { url = "file+https://raw.githubusercontent.com/NixOS/nixpkgs/619c39f6eac5d1ed6b8f073a9414baf7034b2356/nixos/tests/empty-file"; flake = false; };   # an empty file; garnix rejects file:///dev/null
  nixpkgs.follows = "empty";
  go.follows = "empty";
  flake-utils.follows = "empty";
};
outputs = { self, ... }@args:
let
  inputs = (import ./.tack) { overrides = args.tackOverrides or { }; flakeInputs = args; };
  kn = inputs.kranix.lib;
  callApp = pkgs: kn.callGoApp pkgs inputs.go ./package.nix { };   # see go.md
  common = pkgs: {
    inherit pkgs;
    root = ./.;
    pname = "myapp";
    vendorHash = "sha256-…";
    goSource = inputs.go;
    package = callApp pkgs;
  };
in {
  packages.default = callApp pkgs;
  formatter        = kn.formatter (common pkgs);
  checks = {
    build         = callApp pkgs;
    gotest        = kn.goTest (common pkgs);
    golangci-lint = kn.goLint (common pkgs);
    formatting    = kn.goFormat (common pkgs);                # gofumpt + goimports + nixfmt
  };
}
```

- Each check's src is fileset-filtered → unrelated edits hit cache.
- `goTest` opts: `goRace`, `goSkip`, `goTags`, `testEnv`, `testPackages`, `proxyVendor`.

## Structure

- Explicit systems list (`x86_64-linux aarch64-linux aarch64-darwin`; nixpkgs dropped x86_64-darwin); dedup nested inputs with tack `[all_follow]`, not per-input `follows`.
- **Placeholders** ([tack#260](https://github.com/manic-systems/tack/pull/260)): every repo another flake imports declares `empty` (the https empty file above; garnix rejects `file:///dev/null`), one `<pin>.follows = "empty"` per pin a consumer may swap (`nixpkgs`, `go`, `flake-utils`), and passes `flakeInputs = args`. Without them a plain flake cannot override a tack pin. Repos nothing imports (dotfiles, sfiber) keep `flake.nix` free of inputs.
- `.gitattributes` marks generated files `linguist-generated` (`.tack/default.nix`, `.tack/pins.lock.json`, `flake.lock`, `go.sum`, `flakehashes.json`, JS lock files), so GitHub collapses them in PR diffs.
- Name the numtide input `flake-utils` — always, every repo. Match upstream's name so overrides line up; never alias it to `utils`.
- Override a dep by its **real** input name: `inputs.foo.inputs.flake-utils.follows = "…"`. A wrong name silently warns `override for a non-existent input` and the dedup never happens. (headscale, homewizard-p1-exporter)
- Expose `overlays.default`, and for services `nixosModules.default`.
- Flake apps for ergonomics: `nix run .#test` / `.#test-race` / `.#lint` / `.#coverage`. (z2m-homekit)

## Generated artifacts (ship the tool _and_ its output)

A binary whose job is to emit an artifact (dashboard JSON, config, schema,
codegen, docs) exposes **two** flake outputs: the CLI, and a derivation that
runs it and captures only the output.

```nix
# 1. the tool — for humans / non-Nix consumers (`nix run .#dashboard`)
dashboard = kn.goBuild (common // {
  pname       = "myapp-dashboard";
  subPackages = [ "cmd/dashboard" ];              # own build; keeps SDK deps
});                                                #   out of the service binary

# 2. the built artifact — for Nix consumers to depend on directly.
#    Build() validates, so a bad artifact fails here instead of shipping.
grafanaDashboards = pkgs.runCommand "myapp-grafana-dashboards" { } ''
  mkdir -p $out
  ${dashboard}/bin/dashboard > $out/myapp.json
'';

packages = { inherit dashboard grafanaDashboards; default = app; };
```

- **Generator lives beside what it describes.** Source and artifact move together — one bump updates both, no hand-edited output, no drift. (tsnixcache: the Grafana dashboard is generated next to the metrics it charts.)
- **Consumers pick their level.** Run the CLI (no Nix), or reference `${x.packages.<sys>.grafanaDashboards}/…` from a `runCommand`/module. A downstream flake gets the artifact through its existing input — no extra fetch.
- **Validation is the build.** The emit path is pure and deterministic (stdout or a file arg) and exits non-zero on a bad artifact, so the derivation fails rather than ships. (tsnixcache: `cmd/dashboard` → `grafanaDashboards`.)

## vendorHash churn → flakehashes.json

Hashes that change often live in a root `flakehashes.json`, read with
`builtins.fromJSON (builtins.readFile ./flakehashes.json)` (e.g. `.vendor.sri`). A small
`cmd/vendorhash` Go tool (`check` / `update`) keeps it in sync with `go.mod`/`go.sum`; prek
runs `go run ./cmd/vendorhash check`. Decouples noisy hashes from `flake.nix`. (tsnixcache, headscale, sfiber)

`common` extras seen alongside the required keys: `subPackages`, `env = { CGO_ENABLED = "0"; }`,
and `.overrideAttrs` to attach `meta` (description/homepage/license/mainProgram). (tsnixcache)

## NixOS module

- Options: `services.<name>.{enable,package,user,group,dataDir,environmentFile,environment}`.
- Listeners: one `listenAddr` string, `host:port`, same as the Go flag. Never split host and port.
- `config = lib.mkIf cfg.enable { … }`; systemd hardening (DynamicUser, Restart, WorkingDirectory).
- Generate config files with `pkgs.formats.{yaml,toml}`. Secrets via `environmentFile` / `LoadCredential` (→ [secrets.md](secrets.md)).
- Split server/client concerns into separate modules; export each + a `default`. (tsnixcache: `module-server.nix` + `module-client.nix`)
- **Test modules in CI**: a `nix eval` smoke test (z2m-homekit) or full NixOS VM tests in `nix/tests/*.nix` wired as `checks` (tsnixcache).

## Graceful shutdown (always prefer over forced)

Design services to stop **gracefully**; never rely on SIGKILL. The app gets
SIGTERM (systemd `KillSignal=SIGTERM`, launchd's default unload) plus a generous
`TimeoutStopSec` to flush state. For `claude remote-control` this is load-bearing:
a clean SIGTERM lets it _preserve_ its environment, so a restart resumes the same
builder instead of orphaning a fresh one (forced kills filled the claude.ai picker
with dead duplicates and lost in-flight sessions).

- `KillMode=mixed` over `control-group`: SIGTERM hits the main pid so it
  orchestrates its own teardown; SIGKILL only mops up stragglers at timeout.
- Watchdog / restart paths restart gracefully first (`systemctl restart`,
  `launchctl kill SIGTERM` + `KeepAlive`), escalating to a forced kill
  (`kickstart -k`, SIGKILL) only after a grace window so a wedged process still
  recovers. Never reach for `kickstart -k` as the default. (claude-code module)

## devShell

`kn.goDevTools common` (go, gopls, golangci-lint, gofumpt; see go.md), `prek`, `gnumake`. `shellHook` may set `CGO_ENABLED=0` for static builds.

## Formatter

`treefmt` orchestrates **every** formatter — one entrypoint, never standalone per-tool prek hooks. Backends, fleet-wide and non-negotiable: **nixfmt-rfc-style** (Nix, RFC 166 — not alejandra/nixpkgs-fmt), gofumpt + `goimports -local`, prettier (markdown/web), shfmt (`-i 2 -ci`). Exposed as `formatter`; prek runs `treefmt --fail-on-change`.

Wire it in-flake via `treefmt-nix` (`treefmt-nix.lib.evalModule pkgs { … }`, `formatter = eval.config.build.wrapper`) or through `kn.formatter` (kranix' `treefmt.toml`). Either way the nix backend is nixfmt-rfc-style — no per-repo formatter drift. (dotfiles, tsnixcache)

## Containers (when needed)

Prefer nix-built images (`dockerTools.buildLayeredImage`); fall back to a multi-stage `Dockerfile` only when nix can't. Prefer shipping a NixOS module over a container for your own services.

## Copy from

- `tsnixcache` `flake.nix` + `nix/module-{server,client}.nix` + `nix/tests/*.nix` — freshest full example; `cmd/dashboard` + `grafanaDashboards` — the ship-tool-and-output pattern
- `z2m-homekit/flake.nix` + `z2m-homekit/nix/module.nix` — modern flake + module + CI
- `kra/flake.nix` — minimal kranix wiring
- `headscale/flake.nix` — full (overlay, module, flakehashes, docker)

## Stay current

Before building, verify against upstream — don't assume this guide is current:

- nixpkgs manual + recent nixpkgs commits/PRs for changed packaging & module conventions (`buildGoModule`, formatters, `lib`).
- Search `lib` with **noogle** (`noogle.dev`) before writing a helper.
- Check `kranix` for new check helpers; cross-check the freshest repo (`tsnixcache`, `wc3ts`).
- Mirror current NixOS option conventions from `nixos/modules` in nixpkgs for the service category you're building.
