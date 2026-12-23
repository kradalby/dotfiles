{ pkgs, lib, ... }:
let
  port = 9080;
  mcpPort = 63474;
in
{
  services.tailscale.services.cook = {
    endpoints = {
      "tcp:80" = "http://localhost:${toString port}";
      # tcp:443 has no TLS termination — Tailscale VIP bug (tailscale/tailscale#19724, #18381); consumers use http. TODO(kradalby): revert when fixed.
      "tcp:443" = "http://localhost:${toString port}";
    };
  };

  services.cook-server = {
    enable = true;
    listenAddr = "[::]:${toString port}";
  };

  # The VIP proxy keeps the tailnet Host; cook answers 403 to any host it was not told about.
  systemd.services.cook-server.environment.COOK_CORS_ORIGIN = "http://cook.dalby.ts.net,http://cook";

  # cook-mcp speaks stdio only; mcp-proxy serves it at /mcp for MCPHub on
  # core.oracldn. It runs as cook-server so it edits the one synced collection.
  # A Tailscale Service, not a tailnet port: dev nodes reach each other on all
  # ports, and only the hub may reach these unauthenticated write tools.
  services.tailscale.services.cook-mcp.endpoints."tcp:443" =
    "tls-terminated-tcp://127.0.0.1:${toString mcpPort}";

  systemd.services.cook-mcp = {
    description = "Cook MCP server";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      ExecStart = lib.escapeShellArgs [
        (lib.getExe pkgs.mcp-proxy)
        "--port=${toString mcpPort}"
        "-e"
        "COOK_RECIPES_DIR"
        "/var/lib/cook-server"
        # Default is ~/.config, which for cook-server is inside the synced recipes.
        "-e"
        "COOK_MCP_AUTH_PATH"
        "/var/lib/cook-mcp/auth.json"
        "--"
        (lib.getExe pkgs.cook-mcp)
      ];
      User = "cook-server";
      Group = "cook-server";
      StateDirectory = "cook-mcp";
      Restart = "always";
      RestartSec = "15s";
    };
  };
}
