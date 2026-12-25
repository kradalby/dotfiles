# leidenquiz.kradalby.no, proxied by gw.giga. Also the tailnet node
# `leidenquiz-beta`.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  state = "/var/lib/leidenquiz";
in
{
  imports = [ ../../common/litestream.nix ];

  my.web.stateful.leidenquiz = [
    "leidenquiz.db"
    "tailscale/tailscaled.state"
  ];

  age.secrets.leidenquiz-tskey.file = ../../secrets/leidenquiz-tskey.age;
  users.groups.leidenquiz = { };
  users.users.leidenquiz = {
    isSystemUser = true;
    group = "leidenquiz";
  };

  systemd.services.leidenquiz = {
    description = "Leiden Pub Quiz";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    # Without its data it would begin empty, and ask for a new login.
    unitConfig = {
      AssertPathIsMountPoint = state;
      AssertFileNotEmpty = [
        "${state}/leidenquiz.db"
        "${state}/tailscale/tailscaled.state"
      ];
    };
    serviceConfig = {
      ExecStart = lib.escapeShellArgs [
        (lib.getExe inputs.leidenquiz.packages.${pkgs.stdenv.hostPlatform.system}.default)
        "serve"
        "--hostname=leidenquiz-beta"
        "--base-url=https://leidenquiz.kradalby.no"
        # The firewall admits gw only (appPorts).
        "--listen-addr=0.0.0.0:56670"
        "--data-dir=${state}"
        "--ts-key-path=%d/tskey"
      ];
      LoadCredential = "tskey:${config.age.secrets.leidenquiz-tskey.path}";
      User = "leidenquiz";
      Group = "leidenquiz";
      StateDirectory = "leidenquiz";
      # Litestream must be able to write the database and its WAL.
      StateDirectoryMode = "2770";
      UMask = "0007";
      Restart = "on-failure";
      RestartSec = "5s";
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      NoNewPrivileges = true;
    };
  };

  my.litestream.databases = [
    {
      name = "leidenquiz.db";
      path = "${state}/leidenquiz.db";
    }
  ];
  users.users.litestream.extraGroups = [ "leidenquiz" ];
  systemd.services.litestream = {
    after = [ "leidenquiz.service" ];
    wants = [ "leidenquiz.service" ];
  };
}
