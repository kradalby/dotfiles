{ pkgs }:
let
  python = pkgs.python3.withPackages (p: [ p.tomlkit ]);
  migrate = ../../pkgs/scripts/ai-layer-migrate.py;
in
pkgs.runCommand "codex-session-env-test"
  {
    nativeBuildInputs = with pkgs; [
      bash
      coreutils
      jq
      python
      pyright
      ruff
    ];
  }
  ''
    ruff check --select ANN,UP,SIM,B,I --line-length 100 ${migrate}
    ruff format --check --line-length 100 ${migrate}
    echo '{"typeCheckingMode":"strict"}' > "$TMPDIR/pyrightconfig.json"
    pyright --pythonpath ${python}/bin/python3 --project "$TMPDIR/pyrightconfig.json" ${migrate}
    bash ${./test.sh} \
      ${../../pkgs/scripts/codex-nix-dev-env-hook.sh} \
      ${../../pkgs/scripts/codex-session-env.sh} \
      ${migrate}
    touch "$out"
  ''
