# hvor.kradalby.no, proxied by gw.giga. Also the tailnet node `hvor`, whose
# identity is its only state.
{ config, ... }:
let
  cfg = config.services.hvor;
  identity = ".config/tsnet-hvor/tailscaled.state";
in
{
  my.web.stateful.hvor = [ identity ];

  age.secrets.hvor-tskey = {
    file = ../../secrets/hvor-tskey.age;
    owner = cfg.user;
  };

  age.secrets.hvor-env = {
    file = ../../secrets/hvor-env.age;
    owner = cfg.user;
  };

  users.users.hvor = {
    home = cfg.dataDir;
    inherit (cfg) group;
    isSystemUser = true;
    description = "hvor";
  };

  users.groups.hvor = { };

  services.hvor = {
    enable = true;
    # The firewall admits gw only (appPorts).
    listenAddr = "0.0.0.0:56664";
    tailscaleKeyPath = config.age.secrets.hvor-tskey.path;
    environmentFile = config.age.secrets.hvor-env.path;
  };

  systemd.services.hvor = {
    # Without its identity it would ask for a new login.
    unitConfig = {
      AssertPathIsMountPoint = cfg.dataDir;
      AssertFileNotEmpty = "${cfg.dataDir}/${identity}";
    };
    serviceConfig = {
      StateDirectory = "hvor";
      StateDirectoryMode = "0700";
    };
  };
}
