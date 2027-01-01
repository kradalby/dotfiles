{ config, lib, ... }:
let
  hostname = builtins.replaceStrings [ ".fap.no" "." ] [ "" "-" ] config.networking.fqdn;
in
{
  # Secondary Tailscale instance: headscale.sandefjordfiber.no.
  # The key file is shared and single-use: a new host needs a fresh key in it
  # and itself as a recipient. Gated so a host can stay off until then.
  # Userspace networking (no TUN conflicts with the primary instance).
  age.secrets.headscale-sfiber-client-preauthkey = lib.mkIf config.services.tailscales.sfiber.enable {
    file = ../../secrets/headscale-sfiber-client-preauthkey.age;
  };
  services.tailscales.sfiber = {
    enable = true;
    # `or null`: the secret is gone while the instance is off.
    authKeyFile = config.age.secrets.headscale-sfiber-client-preauthkey.path or null;
    extraUpFlags = [
      "--login-server=https://headscale.sandefjordfiber.no"
      # up runs before the set unit, so without it a join or reauth is open
      # until set applies.
      "--shields-up=true"
    ];
    # Logtail goes to Tailscale Inc, which does not run this tailnet.
    disableUpstreamLogging = true;
    extraSetFlags = [
      "--hostname=${hostname}"
      # Routes advertised on the sfiber tailnet are unreachable without this.
      "--accept-routes=true"
      # Userspace mode hands inbound connections to host loopback, where the
      # primary instance's proxy speaks with this host's tags. Outbound only.
      "--shields-up=true"
    ];
  };
}
