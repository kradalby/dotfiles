{ pkgs, self }:
let
  cfg = self.darwinConfigurations.kristine-air.config;
in
assert cfg.homebrew.onActivation.cleanup == "none";
assert cfg.homebrew.brews == [ ];
assert
  cfg.services.openssh.allowUsers == [
    "kristine"
    "nixdeploy"
  ];
assert cfg.system.primaryUser == "kristine";
assert cfg.launchd.user.agents.timemachine-report.serviceConfig.StartInterval == 1800;
pkgs.runCommand "kristine-air-check"
  {
    nativeBuildInputs = with pkgs; [
      python3
      ruff
      pyright
      sudo
      jq
    ];
  }
  ''
    policy=${pkgs.writeText "mac-sudoers" cfg.security.sudo.extraConfig}
    ${pkgs.sudo}/sbin/visudo -cf "$policy"
    pattern=$(cvtsudoers -f json "$policy" | jq -er '
      .User_Specs[] | select(.User_List[0].username == "nixdeploy")
      | .Cmnd_Specs[0].Commands[0].command | ltrimstr("/usr/bin/env ")')
    request='USER=nixdeploy HOME=/var/root NH_PRESERVE_ENV=0 /run/current-system/sw/bin/nh __privileged {"log_level":"info","op":{"DarwinActivate":{"system":"/Users/nixdeploy/result","activate":true,"nix_args":[]}}}'
    grep -Eq "$pattern" <<< "$request"
    if grep -Eq "$pattern" <<< "''${request/result/other}"; then exit 1; fi

    cp ${./report.py} report.py
    cp ${./test_report.py} test_report.py
    ruff check --select ANN,UP,SIM,B,I --line-length 100 *.py
    ruff format --check --line-length 100 *.py
    echo '{"typeCheckingMode":"strict"}' > pyrightconfig.json
    pyright --pythonpath ${pkgs.python3}/bin/python3 --project pyrightconfig.json *.py
    python3 test_report.py
    touch "$out"
  ''
