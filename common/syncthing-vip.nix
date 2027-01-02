# Serves a Syncthing instance on its own Tailscale service. The GUI has no login
# and can add a folder anywhere, so port 80, which Prometheus scrapes, answers
# /metrics alone. The GUI is on port 443, plain HTTP.
{ config, lib, ... }:
let
  cfg = config.my.syncthingVips;
in
{
  options.my.syncthingVips = lib.mkOption {
    default = { };
    description = "Tailscale services for Syncthing instances, by service name.";
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          gui = lib.mkOption {
            type = lib.types.port;
            default = 8384;
            description = "Loopback port of the instance's GUI.";
          };
          metrics = lib.mkOption {
            type = lib.types.port;
            default = 8394;
            description = "Free loopback port for the metrics listener.";
          };
        };
      }
    );
  };

  config = lib.mkIf (cfg != { }) {
    services.nginx = {
      enable = true;
      virtualHosts = lib.mapAttrs (_: vip: {
        listen = [
          {
            addr = "127.0.0.1";
            port = vip.metrics;
          }
        ];
        locations."= /metrics".proxyPass = "http://127.0.0.1:${toString vip.gui}";
        locations."/".return = "404";
      }) cfg;
    };

    services.tailscale.services = lib.mapAttrs (_: vip: {
      endpoints = {
        "tcp:80" = "http://127.0.0.1:${toString vip.metrics}";
        # No TLS termination: a Tailscale VIP bug (tailscale/tailscale#19724,
        # #18381). Must be served: a VIP that leaves a port declared in
        # services.tf unserved never reaches the tailnet.
        "tcp:443" = "http://127.0.0.1:${toString vip.gui}";
      };
    }) cfg;
  };
}
