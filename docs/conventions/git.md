# Git, prek, CI, testing

## Commits

- `package: imperative summary` — lowercase, no period, no `feat:`/`chore:`. e.g. `db: scope DestroyUser to target user`.
- Scopes seen: `ci:`, `nix:`, `deps:`, `test:`, `build:`, or the package/domain.
- Body only when _why_ isn't obvious. Footer `Updates/Fixes #N`. Generated code committed separately from hand-written changes.
- Prefer new commits over history rewrites.

## prek (pre-commit, Rust reimpl)

- `prek run --all-files` before commit; CI enforces formatting via `checks.<sys>.formatting` (treefmt in check mode). Config is `.pre-commit-config.yaml` (consumed by prek or pre-commit).
- Builtins: trailing-whitespace, end-of-file-fixer, check-{json,yaml,toml,merge-conflict}, check-added-large-files, detect-private-key, mixed-line-ending.
- Local hooks (from the devShell), per tsnixcache:
  - `treefmt --fail-on-change`
  - `golangci-lint run --new-from-rev=HEAD~1 --fix`
  - `go test -short -timeout=5m ./...`
  - `nix build .#checks.<sys>.{build,golangci-lint,formatting}` gated on `flake.nix`/`go.{mod,sum}` changes
  - `go run ./cmd/vendorhash check` gated on `go.{mod,sum}`/`flakehashes.json`
- Exclude `^gen/`, `^testdata/`, `result/`, `.direnv/`.

## GitHub Actions

- Call kranix's `flake.yml`; its README has the caller. It finds and builds every
  flake output no cache holds, so never list checks by hand. Handwritten workflows
  only for what a flake output cannot do.
- Moving a repo to it deletes the workflows it replaces, in the same PR.
- Require `nix / result` in branch rules; the other job names change.
- Actions by version tag, with SHAs in `.github/workflows/actions.lock`
  (`gh actions-lock`), not in the workflow.
- Exception: kranix's `flake.yml` at `@main`, never locked, so a fix there reaches
  every repo at once.
- Tools come from nix, never from the runner image, which changes without notice.
  Before nix is installed: plain bash only.
- Macs are scarce: five at once per account. Leave `aarch64-darwin` out of
  `systems` when nothing runs on a Mac.
- Public repos use kranix's workflow. Private repos use garnix, with GitHub workflows
  disabled, not deleted. Exception: what garnix cannot build, such as Mac.
- Only pushes to `main` upload to tsnixcache. No secrets: Tailscale checks the
  workflow's identity.
- Deps: dependabot (gomod + github-actions, grouped) and/or scheduled flake-lock
  update PRs.

## Testing workflow

- Unit tests mandatory for features; run via flake checks / apps.
- `go test` flags through kranix: `-race` (opt-in `goRace`), `-skip` (`goSkip`), `-short` in hooks.
- Golden / `testdata/` for complex output. Heavy integration matrix (SQLite + PostgreSQL, Docker) only where warranted — see headscale.

## Copy from

- `kranix` — `.github/workflows/flake.yml` and its README
- `tsnixcache` — `.pre-commit-config.yaml`, `treefmt.toml`
- `git log --author=kradalby` (e.g. in headscale) — commit voice, your commits only
