let
  cfg = import ../../metadata/syncthing.nix;
in
{
  imports = [ ../../common/syncthing-vip.nix ];

  services.syncthings = {
    cooklang = {
      enable = true;
      user = "cook-server";
      group = "cook-server";
      guiAddress = "127.0.0.1:8385";
      overrideDevices = true;
      overrideFolders = true;
      settings = {
        devices = {
          "dev.ldn" = cfg.devices."dev.ldn";
          "krair" = cfg.devices."krair";
          "kratail2" = cfg.devices."kratail2";
        };
        # The one port the tailnet policy opens to the recipe peers. They find
        # it via discovery.
        options.listenAddresses = [ "tcp://:22001" ];
        gui = {
          insecureSkipHostcheck = true;
          insecureAdminAccess = true;
        };
        folders = {
          "cooklang-recipes" = {
            id = "cooklang-recipes";
            path = "/var/lib/cook-server";
            devices = [
              "dev.ldn"
              "krair"
              "kratail2"
            ];
            type = "sendreceive";
          };
        };
      };
    };
  };

  # Peers are all tailnet devices; open the transfer port on tailscale0
  # explicitly (services.md tier-3) instead of riding the implicit accept.
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 22001 ];

  my.syncthingVips.syncthing-cooklang = {
    gui = 8385;
    metrics = 8395;
  };
}
