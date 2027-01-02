{
  config,
  pkgs,
  lib,
  ...
}:
let
  port = 63471;
in
{
  # Viewer service-account token for the local Grafana API; clients need no token.
  age.secrets.grafana-mcp-env.file = ../../secrets/grafana-mcp-env.age;

  systemd.services.grafana-mcp = {
    description = "Grafana MCP server";
    wantedBy = [ "multi-user.target" ];
    after = [ "grafana.service" ];
    wants = [ "grafana.service" ];
    restartTriggers = [ config.age.secrets.grafana-mcp-env.file ];
    environment.GRAFANA_URL = "http://127.0.0.1:${toString config.services.grafana.settings.server.http_port}";
    serviceConfig = {
      # Host validation defaults to loopback only; Prometheus scrapes localhost and clients arrive via the Tailscale Service name.
      ExecStart = "${lib.getExe pkgs.mcp-grafana} -t streamable-http --address 127.0.0.1:${toString port} --endpoint-path /mcp --enabled-tools search,datasource,prometheus,loki,dashboard,folder,annotations,navigation,alerting --disable-write --metrics --usage-stats=disabled --allowed-hosts 127.0.0.1:${toString port},localhost:${toString port},grafana-mcp,grafana-mcp.dalby.ts.net";
      DynamicUser = true;
      EnvironmentFile = config.age.secrets.grafana-mcp-env.path;
      Restart = "always";
      RestartSec = "15s";
      KillMode = "mixed";
      TimeoutStopSec = "30s";
    };
  };

  services.tailscale.services.grafana-mcp.endpoints = {
    "tcp:80" = "http://127.0.0.1:${toString port}";
    # tcp:443 has no TLS termination — Tailscale VIP bug (tailscale/tailscale#19724, #18381); consumers use http.
    "tcp:443" = "http://127.0.0.1:${toString port}";
  };
}
