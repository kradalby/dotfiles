{ pkgs, self }:
let
  cfg = self.darwinConfigurations.kristine-air.config;
in
assert cfg.homebrew.onActivation.cleanup == "none";
assert cfg.homebrew.brews == [ ];
assert cfg.system.primaryUser == "kristine";
assert cfg.launchd.user.agents.timemachine-report.serviceConfig.StartInterval == 1800;
pkgs.runCommand "kristine-air-check"
  {
    nativeBuildInputs = with pkgs; [
      python3
      ruff
      pyright
    ];
  }
  ''
    cp ${./report.py} report.py
    cp ${./test_report.py} test_report.py
    ruff check --select ANN,UP,SIM,B,I --line-length 100 *.py
    ruff format --check --line-length 100 *.py
    echo '{"typeCheckingMode":"strict"}' > pyrightconfig.json
    pyright --pythonpath ${pkgs.python3}/bin/python3 --project pyrightconfig.json *.py
    python3 test_report.py
    touch "$out"
  ''
