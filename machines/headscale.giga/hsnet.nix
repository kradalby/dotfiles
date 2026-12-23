{
  config,
  pkgs,
  ...
}:
{
  age.secrets.headscale-hsnet-gigahost-dns-api-key = {
    file = ../../secrets/headscale-hsnet-gigahost-dns-api-key.age;
    owner = "headscale";
  };

  services.headscales.hsnet = {
    id = 3;
    serverUrl = "https://vpn.headscale.net";
    baseDomain = "hsnet.headscale.no";
    dnsApiKeyFile = config.age.secrets.headscale-hsnet-gigahost-dns-api-key.path;
    settings = {
      # Deny all until it has a real policy; a policy without grants or acls allows all.
      policy.path = pkgs.writeText "acl.hujson" (builtins.toJSON { grants = [ ]; });
    };
  };
}
