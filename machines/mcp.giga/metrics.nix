# The hub and the gate serve metrics on loopback, next to routes that nobody may
# reach directly. This front opens only the paths that monitoring needs.
{ config, ... }:
let
  port = 63485;
in
{
  services.nginx.virtualHosts.metrics = {
    listen = [
      {
        addr = "0.0.0.0";
        inherit port;
      }
    ];
    locations = {
      "= /mcphub/metrics".proxyPass = "http://${config.services.mcphub.listenAddr}/metrics";
      # 503 while the database is unreachable.
      "= /mcphub/readyz".proxyPass = "http://${config.services.mcphub.proxyAddr}/readyz";
      "= /mcp-gate/metrics".proxyPass = "http://${config.services.mcp-gate.localAddr}/metrics";
      "= /picnic/health".proxyPass =
        "http://127.0.0.1:${config.systemd.services.picnic-mcp.environment.HTTP_PORT}/health";
      "/".return = "404";
    };
  };

  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ port ];
}
