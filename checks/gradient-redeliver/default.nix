# Which lost webhooks Gradient gets again, and a signature GitHub would accept.
{ pkgs }:
pkgs.runCommand "gradient-redeliver-tests"
  {
    nativeBuildInputs = [
      pkgs.openssl
      pkgs.python3
    ];
  }
  ''
    cp ${../../machines/gigabuilder/gradient-redeliver.py} gradient_redeliver.py
    cp ${./main.py} main.py
    python3 main.py
    touch $out
  ''
