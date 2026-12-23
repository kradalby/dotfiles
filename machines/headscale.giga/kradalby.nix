# machines/core.oracldn/headscale.nix is still the live server. Differences: base
# domain, DNS certs, no embedded DERP.
{
  config,
  pkgs,
  ...
}:
let
  policy = {
    tagOwners = {
      # Usernames in headscale policy carry an @ suffix; the bare form fails
      # policy parsing ("invalid owner format") and crash-loops the server.
      "tag:server" = [ "kradalby@" ];
      "tag:isolated" = [ "kradalby@" ];
    };
    acls = [
      # tag:isolated is never a src: its authkey is baked into VM images.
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
  age.secrets = {
    headscale-kradalby-gigahost-dns-api-key = {
      file = ../../secrets/headscale-kradalby-gigahost-dns-api-key.age;
      owner = "headscale";
    };
    # The live server's identity.
    headscale-kradalby-noise-private-key = {
      file = ../../secrets/headscale-kradalby-noise-private-key.age;
      owner = "headscale";
    };
  };

  services.headscales.kradalby = {
    id = 2;
    serverUrl = "https://headscale.kradalby.no";
    baseDomain = "kradalby.headscale.no";
    dnsApiKeyFile = config.age.secrets.headscale-kradalby-gigahost-dns-api-key.path;
    noiseKeyFile = config.age.secrets.headscale-kradalby-noise-private-key.path;
    settings = {
      policy.path = pkgs.writeText "acl.hujson" (builtins.toJSON policy);
    };
  };
}
