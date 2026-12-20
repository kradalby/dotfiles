{
  lib,
  pkgs,
  ...
}:
{
  options = {
    # DHCP and router advertisements must not bypass the configured bootstrap DNS.
    systemd.network.networks = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          dhcpV4Config.UseDNS = lib.mkDefault false;
          dhcpV6Config.UseDNS = lib.mkDefault false;
          ipv6AcceptRAConfig.UseDNS = lib.mkDefault false;
        }
      );
    };

    my.wan = lib.mkOption {
      type = lib.types.str;
      default = "";
    };

    my.lan = lib.mkOption {
      type = lib.types.str;
      default = "";
    };
  };

  config = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
    networking.useDHCP = false;
    networking.useNetworkd = lib.mkDefault true;
    networking.dhcpcd.enable = lib.mkDefault false;
    systemd.network.enable = lib.mkDefault true;
    systemd.network.wait-online.ignoredInterfaces = lib.mkDefault [ "tailscale0" ];
  };
}
