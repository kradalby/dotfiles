{
  config,
  ...
}:
let
  domain = "kradalby.no";
in
{
  age.secrets.krapage-env = {
    file = ../../secrets/krapage-env.age;
    owner = config.services.krapage.user;
  };

  age.secrets.krapage-tskey = {
    file = ../../secrets/krapage-tskey.age;
    owner = config.services.krapage.user;
  };

  users.users.krapage = {
    home = config.services.krapage.dataDir;
    createHome = true;
    inherit (config.services.krapage) group;
    isSystemUser = true;
    isNormalUser = false;
    description = "krapage";
  };

  users.groups.krapage = { };

  services.krapage = {
    enable = true;
    listenAddr = "127.0.0.1:56661";
    verbose = false;
    tailscaleKeyPath = config.age.secrets.krapage-tskey.path;
    environmentFile = config.age.secrets.krapage-env.path;
  };

  services.vhost."${domain}" = {
    proxyPass = "http://${config.services.krapage.listenAddr}";
  };
}
