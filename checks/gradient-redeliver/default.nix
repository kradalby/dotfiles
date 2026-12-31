# Which lost webhooks Gradient gets again, and a signature GitHub would accept.
{ pkgs }:
pkgs.runCommand "gradient-redeliver-tests"
  {
    nativeBuildInputs = [
      pkgs.openssl
      pkgs.python3
      pkgs.pyright
      pkgs.ruff
    ];
  }
  ''
    cp ${../../machines/gigabuilder/gradient-redeliver.py} gradient_redeliver.py
    cp ${./main.py} main.py
    ruff check --select ANN,UP,SIM,B,I --line-length 100 --target-version py313 *.py
    ruff format --check --line-length 100 --target-version py313 *.py
    echo '{"typeCheckingMode":"strict"}' > pyrightconfig.json
    pyright --pythonpath ${pkgs.python3}/bin/python3 --project pyrightconfig.json *.py
    python3 main.py
    touch $out
  ''
