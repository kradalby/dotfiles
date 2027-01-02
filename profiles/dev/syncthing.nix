{ config, lib, ... }:
let
  cfg = import ../../metadata/syncthing.nix;
  hostname = builtins.replaceStrings [ ".fap.no" "." ] [ "" "-" ] config.networking.fqdn;
in
{
  imports = [ ../../common/syncthing-vip.nix ];

  services.syncthings = {
    personal = {
      enable = true;
      user = "kradalby";
      group = "users";
      dataDir = "/home/kradalby";
      overrideDevices = true;
      overrideFolders = true;
      settings = {
        inherit (cfg) devices;
        gui = {
          insecureSkipHostcheck = true;
          insecureAdminAccess = true;
        };
        folders = {
          "kradalby - Sync" = {
            id = "xTDuT-kZeuK";
            path = "/home/kradalby/Sync";
            # storage.bassan only gets this folder encrypted, from
            # core.tjoda/storage.ldn (common/syncthing-storage.nix); keep it
            # out of this plain device list.
            # dev.oracfurt-cooklang only takes cooklang-recipes.
            devices = lib.filter (d: d != "storage.bassan" && d != "dev.oracfurt-cooklang") (
              builtins.attrNames config.services.syncthings.personal.settings.devices
            );
            type = "sendreceive";
          };
        };
      };
    };
  };

  my.syncthingVips = lib.mkIf config.services.syncthings.personal.enable {
    "syncthing-${hostname}" = { };
  };
}
