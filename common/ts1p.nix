# A ts1p instance: setec's API backed by 1Password. It joins the tailnet as its
# own tsnet node, beside the host's tailscaled. How the hosts share the name
# setec: machines/ts1p.giga/README.md. The host sets
# services.ts1p.hostname and .environmentFile, which holds
# OP_SERVICE_ACCOUNT_TOKEN and, for the first join, TS_AUTHKEY.
{ pkgs, ... }:
{
  services.ts1p = {
    enable = true;
    vault = "ts1p";
    # Cache reads ~24h (jittered ±20%): secrets rarely rotate, and a long TTL
    # keeps cold reads — which serialize behind the op WASM mutex — rare. Each
    # host has its own cache: after rotating a secret, flush both
    # (machines/ts1p.giga/README.md).
    cacheExpiry = "24h";
    # No pprof: a heap dump holds every secret. The tailnet still serves /metrics.
    debugAddr = "";
  };

  # op CLI for the 1Password service account (token provisioned separately).
  environment.systemPackages = [ pkgs._1password-cli ];
}
