{
  lib,
  config,
  ...
}:
{
  networking.firewall = {
    enable = true;
    allowPing = true;
    pingLimit =
      if config.networking.nftables.enable then "2/second" else "--limit 2/second --limit-burst 5";
    logRefusedConnections = lib.mkDefault false;

    autoLoadConntrackHelpers = false;
    connectionTrackingModules = [
      "ftp"
      "tftp"
      "netbios_sn"
      "snmp"
    ];
  };
}
