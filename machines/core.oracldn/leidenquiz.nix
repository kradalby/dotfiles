{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  domain = "leidenquiz.kradalby.no";
  listen = "127.0.0.1:56670";
  state = "/var/lib/leidenquiz";
  pin = inputs._meta.leidenquiz;
  # fetchTarball substitutes the private source by hash before contacting GitHub.
  src = builtins.fetchTarball {
    url = "https://github.com/${pin.owner}/${pin.repo}/archive/${pin.rev}.tar.gz";
    sha256 = pin.narHash;
  };
  package =
    inputs.kranix.lib.callGoApp
      inputs.nixpkgs-unstable.legacyPackages.${pkgs.stdenv.hostPlatform.system}
      inputs.go
      (src + "/package.nix")
      { };
in
{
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
    serviceConfig = {
      ExecStart = lib.escapeShellArgs [
        (lib.getExe package)
        "serve"
        "--hostname=leidenquiz-beta"
        "--base-url=https://${domain}"
        "--listen-addr=${listen}"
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

  services.vhost.${domain}.proxyPass = "http://${listen}";
  services.nginx.virtualHosts.${domain}.locations."/".extraConfig = lib.mkAfter ''
    add_header X-Robots-Tag "noindex, nofollow" always;
  '';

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
  systemd.services."sqlite-backup-leidenquiz.db".after = [ "leidenquiz.service" ];
}
