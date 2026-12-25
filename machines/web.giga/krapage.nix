# kradalby.no, proxied by gw.giga. Also the tailnet node `krapage`, whose
# identity is its only state.
{ config, ... }:
let
  cfg = config.services.krapage;
  identity = ".config/tsnet-krapage/tailscaled.state";
in
{
  my.web.stateful.krapage = [ identity ];

  age.secrets.krapage-tskey = {
    file = ../../secrets/krapage-tskey.age;
    owner = cfg.user;
  };

  age.secrets.krapage-env = {
    file = ../../secrets/krapage-env.age;
    owner = cfg.user;
  };

  users.users.krapage = {
    home = cfg.dataDir;
    inherit (cfg) group;
    isSystemUser = true;
    description = "krapage";
  };

  users.groups.krapage = { };

  services.krapage = {
    enable = true;
    # The firewall admits gw only (appPorts).
    listenAddr = "0.0.0.0:56661";
    tailscaleKeyPath = config.age.secrets.krapage-tskey.path;
    environmentFile = config.age.secrets.krapage-env.path;
  };

  systemd.services.krapage = {
    # Without its identity it would ask for a new login.
    unitConfig = {
      AssertPathIsMountPoint = cfg.dataDir;
      AssertFileNotEmpty = "${cfg.dataDir}/${identity}";
    };
    serviceConfig = {
      StateDirectory = "krapage";
      StateDirectoryMode = "0700";
    };
  };
}
