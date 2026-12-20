{
  config,
  lib,
  pkgs,
  ...
}:
let
  isLinux = pkgs.stdenv.hostPlatform.isLinux;

  quad9 = [
    "9.9.9.9#dns.quad9.net"
    "149.112.112.112#dns.quad9.net"
    "2620:fe::fe#dns.quad9.net"
    "2620:fe::9#dns.quad9.net"
  ];
  gateway =
    if
      builtins.elem config.networking.domain [
        "ldn.fap.no"
        "tjoda.fap.no"
      ]
    then
      config.networking.defaultGateway.address or null
    else
      null;
in
lib.mkIf isLinux {
  networking.resolvconf.enable = lib.mkForce false;
  networking.nameservers = lib.mkDefault (if gateway != null then [ gateway ] else quad9);

  services.resolved = {
    enable = true;
    settings.Resolve = {
      DNSSEC = "true";
      # UniFi accepts plain DNS on the LAN without DoT.
      DNSOverTLS = if gateway != null then "false" else "true";
      # Leave ~. to tailscaled so bootstrap DNS stays secondary.
      FallbackDNS = config.networking.nameservers;
    };
  };
}
