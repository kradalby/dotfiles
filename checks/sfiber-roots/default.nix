# Drives the deployed sfiber-roots script, reached through gigabuilder's unit,
# with stubs for garnix's database, production and the Nix store. What matters:
# a source that does not answer must never cost a root.
{ pkgs, self }:
let
  execStart =
    self.nixosConfigurations.gigabuilder.config.systemd.services.sfiber-roots.serviceConfig.ExecStart;
in
pkgs.runCommand "sfiber-roots-test" { } ''
  export SR_ROOT=$TMPDIR/roots SR_RELEASES=$TMPDIR/state/releases
  export SR_INCUS=$TMPDIR/incus SR_CURL=$TMPDIR/curl SR_NIX_STORE=$TMPDIR/nix-store
  store=$TMPDIR/store
  mkdir -p "$store"

  stub() { printf '#!${pkgs.runtimeShell}\n%s\n' "$2" >"$1"; chmod +x "$1"; }
  echo RUNNING >"$TMPDIR/vm"
  incus() { stub "$SR_INCUS" "if [ \$1 = list ]; then cat $TMPDIR/vm; else $1; fi"; }
  incus "cat $TMPDIR/rows"
  export SR_PINS=
  stub "$SR_CURL" "cat $TMPDIR/version"
  # --check-validity PATH, or --option substitute false --realise PATH --add-root LINK
  stub "$SR_NIX_STORE" 'if [ "$1" = --check-validity ]; then [ -e "$2" ]; else ln -sfn "$5" "$7"; fi'

  sha() { printf '%040d' "$1"; }
  row() { touch "$store/$1-main"; echo "$(sha "$1") main $store/$1-main"; }
  prod() { echo "{\"commit\":\"$(sha "$1")\"}" >"$TMPDIR/version"; }
  run() { ${execStart} 2>>"$TMPDIR/log"; }
  fail() { echo "FAIL: $1"; ls -R "$SR_ROOT"; cat "$TMPDIR/log"; exit 1; }
  kept() { [ -e "$SR_ROOT/$(sha "$1")/main" ] || fail "$1 lost its root: $2"; }
  gone() { [ ! -e "$SR_ROOT/$(sha "$1")" ] || fail "$1 kept its root: $2"; }

  prod 1
  { row 2; row 1; } >"$TMPDIR/rows"
  run || fail "first run"
  kept 1 "first run"
  kept 2 "first run"

  # Commit 2 leaves the window. 1 stays: production ran it before 3.
  prod 3
  { row 3; row 1; } >"$TMPDIR/rows"
  run || fail "new release"
  kept 1 "previous release"
  kept 3 "current release"
  gone 2 "left the window"

  # Production down, or answering nonsense: the known releases stay.
  : >"$TMPDIR/version"
  row 3 >"$TMPDIR/rows"
  run || fail "production down"
  kept 1 "production down"
  echo "{\"commit\":\"' or true --\"}" >"$TMPDIR/version"
  run || fail "production nonsense"
  kept 1 "production nonsense"
  [ "$(cat "$SR_RELEASES")" = "$(sha 1; echo; sha 3)" ] || fail "releases changed"

  # garnix unreachable, or empty: fail, touch nothing.
  : >"$TMPDIR/rows"
  if run; then fail "empty answer passed"; fi
  kept 1 "empty answer"
  incus "exit 1"
  if run; then fail "dead database passed"; fi
  kept 3 "dead database"
  incus "cat $TMPDIR/rows"

  # The VM stopped on purpose: no failure, nothing touched.
  echo STOPPED >"$TMPDIR/vm"
  run || fail "stopped VM failed the unit"
  kept 1 "stopped VM"
  echo RUNNING >"$TMPDIR/vm"

  # A build that is gone must not stop the others, unless it is a release or pin.
  prod 3
  { echo "$(sha 5) main $store/5-main"; row 4; row 3; row 1; } >"$TMPDIR/rows"
  run || fail "missing build"
  kept 4 "next to a missing build"
  gone 5 "missing build"
  SR_PINS=$(sha 4) run || fail "pin"
  if SR_PINS=$(sha 5) run; then fail "missing pin passed"; fi
  if SR_PINS=$(sha 9) run; then fail "unknown pin passed"; fi
  # One system of two gone.
  { echo "$(sha 3) beta $store/3-beta"; row 3; row 1; } >"$TMPDIR/rows"
  if run; then fail "incomplete release passed"; fi
  kept 3 "incomplete release"
  prod 5
  if run; then fail "missing production release passed"; fi

  touch $out
''
