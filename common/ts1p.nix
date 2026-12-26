# A ts1p instance: setec's API backed by 1Password. It joins the tailnet as its
# own tsnet node, beside the host's tailscaled. The host sets
# services.ts1p.hostname and .environmentFile, which holds
# OP_SERVICE_ACCOUNT_TOKEN and, for the first join, TS_AUTHKEY.
{ pkgs, ... }:
{
  services.ts1p = {
    enable = true;
    vault = "ts1p";
    # Cache reads ~24h (jittered ±20%): secrets rarely rotate, and a long TTL
    # keeps cold reads — which serialize behind the op WASM mutex — rare. Each
    # host has its own cache: after rotating a secret, flush them one at a time
    # (ts1p README, "High availability").
    cacheExpiry = "24h";
    # Recycle the 1Password WASM core on its first call after 6h, to stay ahead of
    # its corruption-under-uptime (kradalby/ts1p#2); exits 0, systemd restarts it.
    opMaxAge = "6h";
  };

  # op CLI for the 1Password service account (token provisioned separately).
  environment.systemPackages = [ pkgs._1password-cli ];
}
