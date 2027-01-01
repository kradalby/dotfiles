{ config, lib, ... }:
let
  hostname = builtins.replaceStrings [ ".fap.no" "." ] [ "" "-" ] config.networking.fqdn;
in
{
  imports = [ ./sfiber.nix ];

  services.tailscale.tags = [
    "tag:backup-client"
    "tag:dev"
  ];

  # Third instance: headscale.kradalby.no. Named `headscale` so a host that
  # was on it before keeps its node from the old state directory.
  # Gated on the instance so a host can stay off this tailnet until its key
  # is minted.
  age.secrets.headscale-kradalby-preauthkey = lib.mkIf config.services.tailscales.headscale.enable {
    file = ../../secrets + "/headscale-kradalby-${hostname}-preauthkey.age";
  };
  services.tailscales.headscale = {
    enable = true;
    authKeyFile = config.age.secrets.headscale-kradalby-preauthkey.path or null;
    extraUpFlags = [
      "--login-server=https://headscale.kradalby.no"
      "--shields-up=true"
    ];
    # Logtail goes to Tailscale Inc, which does not run this tailnet.
    disableUpstreamLogging = true;
    extraSetFlags = [
      "--hostname=${hostname}"
      # Outbound only, as above.
      "--shields-up=true"
    ];
    # sfiber holds the shared default port.
    proxyListenAddress = "localhost:1057";
  };
}
