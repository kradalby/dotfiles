# Adopted from machines/core.oracldn/headscale.nix ahead of the migration
# (README.md). Differences: the new base domain, no embedded DERP, DNS certs.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  dnsKey = ../../secrets/headscale-kradalby-gigahost-dns-api-key.age;
  # The live server's identity, added at migration (README.md).
  noiseKey = ../../secrets/headscale-kradalby-noise-private-key.age;
  policy = {
    tagOwners = {
      # Usernames in headscale policy carry an @ suffix; the bare form fails
      # policy parsing ("invalid owner format") and crash-loops the server.
      "tag:server" = [ "kradalby@" ];
      "tag:isolated" = [ "kradalby@" ];
    };
    acls = [
      # Trusted nodes (my user's devices + tagged servers) reach everything,
      # including tag:isolated nodes. tag:isolated is deliberately never a src,
      # so an isolated node can reach nothing — safe to bake its authkey into
      # VM images. (Tailscale ACLs are default-deny; omission = no access.)
      {
        action = "accept";
        src = [
          "autogroup:member"
          "tag:server"
        ];
        dst = [ "*:*" ];
      }
    ];

    ssh = [
      {
        action = "accept";
        src = [ "autogroup:member" ];
        dst = [ "autogroup:self" ];
        users = [
          "kradalby"
          "root"
        ];
      }
    ];
  };
in
{
  # Inert until kradalby adds the zone key; the instance runs without DNS certs.
  age.secrets =
    lib.optionalAttrs (builtins.pathExists dnsKey) {
      headscale-kradalby-gigahost-dns-api-key = {
        file = dnsKey;
        owner = "headscale";
      };
    }
    // lib.optionalAttrs (builtins.pathExists noiseKey) {
      headscale-kradalby-noise-private-key = {
        file = noiseKey;
        owner = "headscale";
      };
    };

  services.headscales.kradalby = {
    id = 2;
    serverUrl = "https://headscale.kradalby.no";
    baseDomain = "kradalby.headscale.no";
    dnsApiKeyFile =
      if builtins.pathExists dnsKey then
        config.age.secrets.headscale-kradalby-gigahost-dns-api-key.path
      else
        null;
    noiseKeyFile =
      if builtins.pathExists noiseKey then
        config.age.secrets.headscale-kradalby-noise-private-key.path
      else
        null;
    settings = {
      policy.path = pkgs.writeText "acl.hujson" (builtins.toJSON policy);
      dns.nameservers.global = [ "1.1.1.1" ];
      prefixes = {
        v6 = "fd7a:115c:a1e0::/48";
        v4 = "100.64.0.0/10";
        allocation = "random";
      };
      # trace logging drowns the journal; the metrics + /health probe carry the signal.
      log.level = "info";
    };
  };
}
