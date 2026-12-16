{ config, ... }:
let
  hostname = builtins.replaceStrings [ ".fap.no" "." ] [ "" "-" ] config.networking.fqdn;
in
{
  # Forwarding for the gateway role comes with useRoutingFeatures in
  # common/tailscale.nix; the routes themselves are per host.
  services.tailscale.tags = [
    "tag:backup-client"
    "tag:dev"
    "tag:gateway"
  ];

  # Secondary Tailscale instance: headscale.sandefjordfiber.no.
  # The key file is shared and single-use: a new host needs a fresh key in it
  # and itself as a recipient.
  # Userspace networking (no TUN conflicts with the primary instance).
  age.secrets.headscale-sfiber-client-preauthkey = {
    file = ../../secrets/headscale-sfiber-client-preauthkey.age;
  };
  services.tailscales.sfiber = {
    enable = true;
    authKeyFile = config.age.secrets.headscale-sfiber-client-preauthkey.path;
    extraUpFlags = [ "--login-server=https://headscale.sandefjordfiber.no" ];
    extraSetFlags = [
      "--hostname=${hostname}"
      # Routes advertised on the sfiber tailnet are unreachable without this.
      "--accept-routes=true"
    ];
  };
}
