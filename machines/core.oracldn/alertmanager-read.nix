{ config, ... }:
# Read-only Alertmanager for Grafana. Any viewer can send Infinity queries with
# any method, and Alertmanager's API takes silences and alerts by POST, so
# Grafana gets this listener instead: GET of the alert list, nothing else.
# checks/monitoring-pipeline.nix imports it to prove writes are refused.
{
  services.nginx = {
    enable = true;
    virtualHosts.alertmanager-read = {
      listen = [
        {
          addr = "127.0.0.1";
          port = 63485;
        }
      ];
      extraConfig = "access_log /var/log/nginx/alertmanager-read.access.log;";
      locations."/".return = "404";
      locations."= /api/v2/alerts" = {
        # A URI here sends the normalised path, so no "..", encoding or
        # trailing segment reaches Alertmanager as anything but the alert list.
        proxyPass = "http://127.0.0.1:${toString config.services.prometheus.alertmanager.port}/api/v2/alerts";
        # GET admits HEAD; everything else is 403.
        extraConfig = ''
          limit_except GET { deny all; }
        '';
      };
    };
  };
}
