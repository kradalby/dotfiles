{
  config,
  lib,
  pkgs,
  ...
}:
let
  dnsKey = ../../secrets/headscale-hsnet-gigahost-dns-api-key.age;
in
{
  # Inert until kradalby adds the zone key; the instance runs without DNS certs.
  age.secrets = lib.optionalAttrs (builtins.pathExists dnsKey) {
    headscale-hsnet-gigahost-dns-api-key = {
      file = dnsKey;
      owner = "headscale";
    };
  };

  services.headscales.hsnet = {
    id = 3;
    serverUrl = "https://vpn.headscale.net";
    baseDomain = "hsnet.headscale.no";
    dnsApiKeyFile =
      if builtins.pathExists dnsKey then
        config.age.secrets.headscale-hsnet-gigahost-dns-api-key.path
      else
        null;
    settings = {
      # Deny all until it has a real policy; a policy without grants or acls allows all.
      policy.path = pkgs.writeText "acl.hujson" (builtins.toJSON { grants = [ ]; });
      dns.nameservers.global = [ "1.1.1.1" ];
      prefixes = {
        v6 = "fd7a:115c:a1e0::/48";
        v4 = "100.64.0.0/10";
        allocation = "random";
      };
      log.level = "info";
    };
  };
}
